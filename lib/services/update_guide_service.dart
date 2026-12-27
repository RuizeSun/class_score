import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;

import 'update_log.dart';
import 'update_service.dart';

/// 一次待展示的更新导览内容。
class UpdateGuideInfo {
  const UpdateGuideInfo({
    required this.currentVersion,
    this.fromVersion,
    required this.entries,
  });

  /// 当前运行的版本号（已归一化）。
  final String currentVersion;

  /// 用户从哪个版本更新而来。
  ///
  /// `null` 表示不知道来源版本（例如首次引入导览功能时从旧版升级而来），
  /// 这时标题不显示「从 X 更新」，只展示当前版本的更新内容。
  final String? fromVersion;

  /// 本次要展示的更新日志，按版本号从新到旧排列。
  final List<UpdateLogEntry> entries;
}

/// 更新导览的触发逻辑与状态。
///
/// 数据来源：
/// - 仓库根 `CHANGELOG.md`（打包进应用 assets）：所有版本的更新日志；
/// - 更新脚本成功安装后写入的 `data/update_from.txt`：本次更新前的版本号；
/// - `app_settings.last_run_version`：上一次正常运行时记录的版本号（手动覆盖
///   安装包、没有更新脚本标记时靠它识别版本变化）。
///
/// 判定规则见 [resolveGuide]。导览只在版本升级后展示一次：展示完成由调用方
/// 调用 [markGuideShown] 记录当前版本；无需展示时 [loadPendingGuide] 自己记录。
class UpdateGuideService {
  UpdateGuideService._();

  static final UpdateGuideService instance = UpdateGuideService._();

  /// `app_settings` 中记录「上次运行的版本号」的键。
  static const String lastRunVersionKey = 'last_run_version';

  /// 更新脚本成功安装新版本后写入 `data/update_from.txt`（内容为旧版本号）。
  static const String updateFromFileName = 'update_from.txt';

  /// 打包进应用的更新日志路径（见 pubspec.yaml 的 assets）。
  static const String changelogAsset = 'CHANGELOG.md';

  @visibleForTesting
  Future<String?> Function(String key)? settingReader;
  @visibleForTesting
  Future<void> Function(String key, String value)? settingWriter;
  @visibleForTesting
  Future<String?> Function()? updateFromReader;
  @visibleForTesting
  Future<String> Function()? changelogLoader;

  /// 接线到 app_settings（启动时调用一次；不接线则无法记录已展示状态）。
  void bindSettings({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
  }) {
    settingReader = read;
    settingWriter = write;
  }

  /// 读取并删除更新脚本留下的来源版本标记（`data/update_from.txt`）。
  ///
  /// 返回 `null` 表示没有这个文件（不是通过自动更新安装的）；返回空字符串
  /// 表示文件存在但没读出旧版本号（来源未知）。
  static Future<String?> consumeUpdateFrom() async {
    try {
      final file = File(
        p.join(
          p.dirname(Platform.resolvedExecutable),
          'data',
          updateFromFileName,
        ),
      );
      if (!await file.exists()) return null;
      var text = await file.readAsString();
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      try {
        await file.delete();
      } catch (_) {}
      return text.trim();
    } catch (error) {
      debugPrint('读取更新来源版本失败：$error');
      return null;
    }
  }

  /// 加载本次升级待展示的更新导览；返回 `null` 表示无需展示。
  ///
  /// [currentVersion] 为当前运行版本号（来自 pubspec / PackageInfo）；
  /// [hadExistingInstall] 表示本次启动前本机已经有数据库（即老用户）。
  Future<UpdateGuideInfo?> loadPendingGuide({
    required String currentVersion,
    required bool hadExistingInstall,
  }) async {
    final current = UpdateService.normalizeTagName(currentVersion);
    if (current.isEmpty) return null;

    final lastRun = (await _readSetting(lastRunVersionKey))?.trim();
    // 先读内置日志再消费 update_from.txt：日志读取失败时不丢来源标记，
    // 留给下次启动重试。
    final changelog = await _loadChangelog();
    if (changelog == null) {
      // 读不到内置日志时不要记录版本号，留给下次启动重试。
      return null;
    }
    final updateFrom = await _readUpdateFrom();

    final info = resolveGuide(
      currentVersion: current,
      lastRunVersion: lastRun == null || lastRun.isEmpty ? null : lastRun,
      updateFrom: updateFrom,
      hadExistingInstall: hadExistingInstall,
      changelogMarkdown: changelog,
    );
    if (info == null) {
      // 无需展示（全新安装 / 同版本 / 回滚 / 没有日志）：记录本次运行版本。
      if (lastRun != current) {
        await _writeSetting(lastRunVersionKey, current);
      }
      return null;
    }
    return info;
  }

  /// 展示完成后记录「已经看过当前版本的导览」。
  Future<void> markGuideShown(String currentVersion) async {
    final current = UpdateService.normalizeTagName(currentVersion);
    if (current.isEmpty) return;
    await _writeSetting(lastRunVersionKey, current);
  }

  /// 读取全部更新日志（按版本从新到旧），用于设置页「查看更新日志」入口。
  ///
  /// 读取或解析失败时返回空列表，由界面显示空状态，不抛给调用方。
  Future<List<UpdateLogEntry>> loadAllLogs() async {
    final markdown = await _loadChangelog();
    if (markdown == null) return const [];
    try {
      return parseUpdateLog(markdown);
    } catch (error) {
      debugPrint('解析内置更新日志失败：$error');
      return const [];
    }
  }

  /// 更新导览的纯逻辑判定（便于单测，不触碰文件、设置与 assets）。
  ///
  /// 规则：
  /// 1. 来源版本优先取 [updateFrom]（更新脚本标记），其次取 [lastRunVersion]
  ///    （上次运行记录）；两者都没有时，若 [hadExistingInstall] 或
  ///    [updateFrom] 非空（标记存在但内容为空），视为「来源未知的升级」，
  ///    只展示当前版本；
  /// 2. 来源版本等于当前版本、或高于当前版本（回滚/降级）时不展示；
  /// 3. 展示区间为 `(from, current]` 内所有带内容的版本，从新到旧；
  ///    区间内没有日志时不展示。
  @visibleForTesting
  static UpdateGuideInfo? resolveGuide({
    required String currentVersion,
    required String? lastRunVersion,
    required String? updateFrom,
    required bool hadExistingInstall,
    required String changelogMarkdown,
  }) {
    final current = UpdateService.normalizeTagName(currentVersion);
    if (current.isEmpty) return null;

    final markedFrom = updateFrom?.trim() ?? '';
    final recordedFrom = lastRunVersion?.trim() ?? '';
    final rawFrom = markedFrom.isNotEmpty ? markedFrom : recordedFrom;
    final from = rawFrom.isEmpty ? null : UpdateService.normalizeTagName(rawFrom);

    if (from != null) {
      // 同版本或降级（回滚）都不展示导览。
      if (from == current) return null;
      if (!UpdateService.isNewerVersion(current, from)) return null;
    } else {
      // 不知道来源：只有存在旧安装痕迹（数据库 / 更新标记）才当作升级展示。
      final unknownSourceUpgrade =
          hadExistingInstall || updateFrom != null;
      if (!unknownSourceUpgrade) return null;
    }

    final all = parseUpdateLog(changelogMarkdown);
    final entries = selectUpdateLogs(
      all,
      fromVersion: from,
      toVersion: current,
    );
    if (entries.isEmpty) return null;

    return UpdateGuideInfo(
      currentVersion: current,
      fromVersion: from,
      entries: entries,
    );
  }

  Future<String?> _readUpdateFrom() async {
    final reader = updateFromReader ?? consumeUpdateFrom;
    try {
      return await reader();
    } catch (error) {
      debugPrint('读取更新来源失败：$error');
      return null;
    }
  }

  Future<String?> _loadChangelog() async {
    final loader = changelogLoader;
    try {
      if (loader != null) return await loader();
      return await rootBundle.loadString(changelogAsset);
    } catch (error) {
      debugPrint('读取内置更新日志失败：$error');
      return null;
    }
  }

  Future<String?> _readSetting(String key) async {
    final reader = settingReader;
    if (reader == null) return null;
    try {
      return await reader(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeSetting(String key, String value) async {
    final writer = settingWriter;
    if (writer == null) return;
    try {
      await writer(key, value);
    } catch (_) {}
  }
}

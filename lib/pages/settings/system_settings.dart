import 'dart:io';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../providers/auth_provider.dart';
import '../../providers/group_provider.dart';
import '../../providers/student_provider.dart';
import '../../providers/score_item_provider.dart';
import '../../providers/score_provider.dart';
import '../../providers/personalization_provider.dart';
import '../../providers/desktop_schedule_provider.dart';
import '../../services/backup_service.dart';
import '../../services/sync/sync_service.dart';
import '../../services/update_service.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/loading_state.dart';
import 'pin_dialogs.dart';
import 'update_dialog.dart';
import 'update_log_dialog.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// System settings view for use in SettingsHubPage.
class SystemSettingsView extends StatefulWidget {
  const SystemSettingsView({super.key});

  @override
  State<SystemSettingsView> createState() => _SystemSettingsViewState();
}

class _SystemSettingsViewState extends State<SystemSettingsView> {
  String _version = '加载中...';
  String _buildNumber = '';
  bool _checkingUpdate = false;
  UpdateSourcePreference _sourcePreference = UpdateSourcePreference.auto;

  /// 自动回锁间隔的候选值（分钟，0 = 永不自动回锁）。
  static const List<int> _autoLockOptions = [1, 3, 5, 10, 15, 30, 60, 0];

  @override
  void initState() {
    super.initState();
    _loadVersion();
    _loadSourcePreference();
  }

  Future<void> _loadSourcePreference() async {
    final preference = await UpdateService.instance.readSourcePreference();
    if (!mounted) return;
    setState(() => _sourcePreference = preference);
  }

  String _sourcePreferenceLabel(UpdateSourcePreference preference) {
    switch (preference) {
      case UpdateSourcePreference.auto:
        return '自动（优先上次可用的源，另一个兜底）';
      case UpdateSourcePreference.giteeFirst:
        return '优先 Gitee，失败再用 GitHub';
      case UpdateSourcePreference.githubFirst:
        return '优先 GitHub，失败再用 Gitee';
    }
  }

  Future<void> _selectSourcePreference(UpdateSourcePreference selected) async {
    await UpdateService.instance.saveSourcePreference(selected);
    if (!mounted) return;
    setState(() => _sourcePreference = selected);
  }

  Future<void> _loadVersion() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      setState(() {
        _version = packageInfo.version;
        _buildNumber = packageInfo.buildNumber;
      });
    } catch (e) {
      setState(() {
        _version = '获取失败';
        _buildNumber = '';
      });
    }
  }

  /// 将自动回锁间隔（分钟）转换为展示文案，0 表示永不自动回锁。
  String _autoLockLabel(int minutes) {
    if (minutes <= 0) return '永不自动回锁';
    if (minutes < 60) return '解锁后 $minutes 分钟自动上锁';
    final hours = minutes ~/ 60;
    final remaining = minutes % 60;
    if (remaining == 0) return '解锁后 $hours 小时自动上锁';
    return '解锁后 $hours 小时 $remaining 分钟自动上锁';
  }

  String _autoLockOptionLabel(int minutes) =>
      minutes <= 0 ? '永不自动回锁' : '$minutes 分钟';

  /// 手动检查更新：有新版弹更新弹窗；已是最新 / 失败用玻璃消息提示。
  ///
  /// 失败时把 [UpdateCheckException] 里的逐条原因原样展示（哪个域名失败、为什么），
  /// 否则在「网页能打开 GitHub 但程序报错」的环境里完全没法定位。
  Future<void> _checkForUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final update = await UpdateService.instance.checkForUpdate();
      if (!mounted) return;
      if (!update.updateAvailable) {
        showSettingsMessage(
          context,
          message: '当前已是最新版本 v${update.latestVersion}',
        );
      } else {
        await showUpdateAvailableDialog(context, update);
      }
    } on UpdateCheckException catch (error) {
      if (!mounted) return;
      await _showUpdateFailure(error.message);
    } catch (error) {
      if (!mounted) return;
      await _showUpdateFailure('检查更新失败：$error');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// 失败原因可能很长（两个数据源各一条），玻璃消息放不下就改成可复制弹窗。
  Future<void> _showUpdateFailure(String message) async {
    if (message.length <= 80) {
      showSettingsMessage(
        context,
        message: message,
        type: GlassToastType.error,
      );
      return;
    }
    await GlassDialog.show<void>(
      context: context,
      title: '检查更新失败',
      // GlassAlertPlatter 已经把 content 包在 Flexible + SingleChildScrollView
      // 里，这里只要给出宽度即可，不需要自己再套一层滚动。
      content: SizedBox(
        width: 460,
        child: SelectableText(message, style: const TextStyle(fontSize: 13)),
      ),
      actions: [
        GlassDialogAction(
          label: '知道了',
          isPrimary: true,
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- 解锁与安全 ----
        const SettingsSectionTitle(title: '解锁与安全'),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.password),
              title: const Text('启用长密码解锁'),
              value: auth.useLongPin,
              onChanged: (value) => auth.setUseLongPin(value),
            ),
            GlassListTile(
              leading: const Icon(Icons.key),
              title: const Text('修改解锁 PIN'),
              trailing: GlassListTile.chevron,
              onTap: () => showChangePinDialog(context),
            ),
            SettingsChoiceRow<int>(
              icon: Icons.lock_clock,
              title: '自动回锁间隔',
              subtitle: _autoLockLabel(auth.autoLockMinutes),
              value: auth.autoLockMinutes,
              options: _autoLockOptions,
              labelOf: _autoLockOptionLabel,
              menuWidth: 200,
              onChanged: (minutes) => auth.setAutoLockMinutes(minutes),
            ),
          ],
        ),

        const SizedBox(height: SettingsLayout.sectionSpacing),

        // ---- 数据与重置 ----
        const SettingsSectionTitle(title: '数据与重置'),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassListTile(
              leading: const Icon(Icons.download),
              title: const Text('导出数据库'),
              onTap: () => exportDatabase(context),
            ),
            GlassListTile(
              leading: const Icon(Icons.upload),
              title: const Text('导入数据库（覆盖）'),
              onTap: () => importDatabase(context),
            ),
            GlassListTile(
              leading: const Icon(Icons.table_chart),
              title: const Text('导出积分为表格'),
              onTap: () => exportScores(context),
            ),
            GlassListTile(
              leading: const Icon(Icons.clear_all),
              title: const Text('清除全部评分记录'),
              onTap: () => clearAllScores(context),
            ),
            GlassListTile(
              leading: const Icon(Icons.refresh),
              title: const Text('重置数据库'),
              onTap: () => resetDatabase(context),
            ),
            GlassListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('重置全部设置（数据库和设置）'),
              onTap: () => resetAllSettings(context),
            ),
          ],
        ),

        const SizedBox(height: SettingsLayout.sectionSpacing),

        // ---- 关于与更新 ----
        const SettingsSectionTitle(title: '关于与更新'),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassListTile(
              leading: const Icon(Icons.system_update),
              title: const Text('检查更新'),
              // 确定性进度的玻璃控件在库里只有 linear；圆形的不定态会
              // `repeat()` 挂死 pumpAndSettle，所以这一格保留 Material 的小转圈
              // ——它是「动画状态」，不是 Material 表面。
              trailing: _checkingUpdate
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : GlassListTile.chevron,
              onTap: _checkForUpdate,
            ),
            GlassListTile(
              leading: const Icon(Icons.history),
              title: const Text('查看更新日志'),
              trailing: GlassListTile.chevron,
              onTap: () => showUpdateLogDialog(context),
            ),
            SettingsChoiceRow<UpdateSourcePreference>(
              icon: Icons.swap_vert,
              title: '更新源顺序',
              subtitle: _sourcePreferenceLabel(_sourcePreference),
              value: _sourcePreference,
              options: UpdateSourcePreference.values,
              labelOf: _sourcePreferenceLabel,
              menuWidth: 300,
              onChanged: _selectSourcePreference,
            ),
          ],
        ),

        // 详细说明默认折叠：页面主体只留标题与控件（用户要求简洁）。
        const SettingsHelpCard(
          title: '说明',
          entries: [
            SettingsHelpEntry(
              label: '启用长密码解锁',
              text: '开启后解锁时可输入最多 100 位密码，只要包含原始 6 位 PIN 码即可成功解锁；'
                  '原始 PIN 仍可通过「修改解锁 PIN」更换。',
            ),
            SettingsHelpEntry(
              label: '检查更新',
              text: '从 Gitee / GitHub Releases 检查并安装新版本；「更新源顺序」决定优先尝试哪个源，失败时自动用另一个兜底。',
            ),
            SettingsHelpEntry(
              label: '查看更新日志',
              text: '按版本查看历次更新的新功能与修复内容；与「更新导览」和 GitHub / Gitee Release 说明同源（内置 CHANGELOG.md）。',
            ),
          ],
        ),

        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Row(
            children: [
              Icon(
                Icons.info_outline,
                size: 20,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
              const SizedBox(width: 12),
              Text(
                '版本号：$_version',
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurface.withValues(alpha: 0.55),
                ),
              ),
              if (_buildNumber.isNotEmpty) ...[
                Text(
                  '  |  ',
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
                Text(
                  'build $_buildNumber',
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

Future<void> exportDatabase(BuildContext context) async {
  final auth = context.read<AuthProvider>();
  if (!auth.isUnlocked) {
    showSettingsMessage(
      context,
      message: '请先解锁后再导出数据库',
      type: GlassToastType.warning,
    );
    return;
  }
  // 让用户自己选保存位置：以前只是往程序内部的 backups 目录丢一个文件，
  // 界面只闪一条带路径的 toast，用户既找不到也没法存到 U 盘 / 网盘。
  String? target;
  try {
    target = await FilePicker.platform.saveFile(
      dialogTitle: '导出数据库',
      fileName: _suggestedFileName('class_score', 'db'),
      type: FileType.custom,
      allowedExtensions: const ['db'],
      lockParentWindow: true,
    );
  } catch (error) {
    if (!context.mounted) return;
    showSettingsMessage(
      context,
      message: '打开保存对话框失败：$error',
      type: GlassToastType.error,
    );
    return;
  }
  if (target == null || target.isEmpty) return;
  // Windows 的保存对话框不会自动补扩展名（allowedExtensions 只是过滤器）。
  if (!target.toLowerCase().endsWith('.db')) target = '$target.db';
  if (!context.mounted) return;
  try {
    final path = await runBusy(
      context,
      () => BackupService.instance.exportDatabaseToFile(target!),
      message: '正在导出数据库…',
    );
    if (!context.mounted) return;
    await _showSavedPathDialog(context, title: '数据库已导出', path: path);
  } catch (e) {
    if (!context.mounted) return;
    showSettingsMessage(
      context,
      message: '导出失败：$e',
      type: GlassToastType.error,
    );
  }
}

/// 建议文件名：class_score_YYYYMMDD_HHmmss.db（时间戳到秒，避免连续导出重名）。
String _suggestedFileName(String prefix, String extension) {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '$prefix${now.year}${two(now.month)}${two(now.day)}_'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}.$extension';
}

/// 导出类操作的完成提示：路径通常很长，toast 会被截断——弹一个可复制的玻璃
/// 对话框，把最终保存位置完整给用户。
Future<void> _showSavedPathDialog(
  BuildContext context, {
  required String title,
  required String path,
}) {
  return GlassDialog.show<void>(
    context: context,
    title: title,
    content: SizedBox(
      width: 460,
      child: SelectableText(path, style: const TextStyle(fontSize: 13)),
    ),
    actions: [
      GlassDialogAction(
        label: '知道了',
        isPrimary: true,
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
    ],
  );
}

/// 导入数据库（覆盖）。
///
/// 现在主路径是导入「导出数据库」生成的 `.db` 整库快照（走 restoreBackup：
/// 先校验 integrity_check、把当前库留档成 discarded-*.db、失败自动回滚）；
/// 仍兼容旧版导出的 `.json` 业务数据。旧实现只收 .json，而「导出数据库」
/// 导出的是 .db——用户根本没法把刚导出的文件再导回来。
Future<void> importDatabase(BuildContext context) async {
  String? path;
  try {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要导入的数据库文件',
      type: FileType.custom,
      allowedExtensions: const ['db', 'json'],
    );
    path = result?.files.single.path;
  } catch (error) {
    if (!context.mounted) return;
    showSettingsMessage(
      context,
      message: '打开选择对话框失败：$error',
      type: GlassToastType.error,
    );
    return;
  }
  if (path == null || path.isEmpty) return;
  if (!context.mounted) return;

  final isJson = path.toLowerCase().endsWith('.json');
  final confirmed = await confirmSettings(
    context,
    title: '导入数据库（覆盖）',
    message:
        '当前的全部数据会被这份文件替换（.db 快照会整库替换，.json 只替换业务数据）。\n\n'
        '导入前会自动为当前数据留一份快照，可在备份目录的 discarded-*.db 找回。\n'
        '若正在使用多端同步，导入后同步会被关闭，需要手动重新开启。',
    confirmLabel: '覆盖导入',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;

  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      if (context.mounted) {
        showSettingsMessage(
          context,
          message: 'PIN 验证失败',
          type: GlassToastType.error,
        );
      }
      return;
    }
    if (!context.mounted) return;
    try {
      final ok = await runBusy(
        context,
        () async {
          // 整库替换 / 业务数据整批重写：旧的同步水位与身份都已对不上，
          // 先关同步（同时关掉变更捕获），避免把导入过程当成本机改动上传。
          await SyncService.instance.disable();
          if (isJson) {
            final jsonStr = await File(path!).readAsString();
            return await BackupService.instance.importFromJson(jsonStr);
          }
          final restored = await BackupService.instance.restoreBackup(
            path!,
            archivePrevious: true,
          );
          // .db 快照里带着导出那一刻的同步设置：恢复后同样关掉同步，
          // 需要时由用户在「多端同步」里重新开启。
          if (restored) await SyncService.instance.disable();
          return restored;
        },
        message: isJson ? '正在导入数据库…' : '正在校验并导入数据库…',
      );
      if (!context.mounted) return;
      if (!ok) {
        showSettingsMessage(
          context,
          message: '导入失败：文件不是有效的 class_score 数据，已保持原数据不变',
          type: GlassToastType.error,
        );
        return;
      }
      SyncService.instance.invalidateConfig();
      await SyncService.instance.primeStatus();
      // 整库被替换：PIN 也可能来自另一份数据，必须连同解锁状态一起重读，
      // 否则内存里还在用旧 PIN 校验。
      await _reloadAllData(context, reloadAuthState: true);
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: isJson ? '导入成功（同步已关闭，需要时请重新开启）' : '数据库已导入，原数据已留档（同步已关闭）',
      );
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '导入失败：$e',
        type: GlassToastType.error,
      );
    }
  });
}

Future<void> exportScores(BuildContext context) async {
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      if (context.mounted) {
        showSettingsMessage(
          context,
          message: 'PIN 验证失败',
          type: GlassToastType.error,
        );
      }
      return;
    }
    if (!context.mounted) return;

    String? target;
    try {
      target = await FilePicker.platform.saveFile(
        dialogTitle: '导出积分为表格',
        fileName: _suggestedFileName('scores', 'csv'),
        type: FileType.custom,
        allowedExtensions: const ['csv'],
        lockParentWindow: true,
      );
    } catch (error) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '打开保存对话框失败：$error',
        type: GlassToastType.error,
      );
      return;
    }
    if (target == null || target.isEmpty) return;
    if (!target.toLowerCase().endsWith('.csv')) target = '$target.csv';
    if (!context.mounted) return;

    try {
      final written = await runBusy(
        context,
        () => BackupService.instance.exportScoresCsv(target!),
        message: '正在导出积分表格…',
      );
      if (!context.mounted) return;
      if (!written) {
        showSettingsMessage(
          context,
          message: '暂无评分记录可导出',
          type: GlassToastType.warning,
        );
        return;
      }
      await _showSavedPathDialog(context, title: '积分表格已导出', path: target);
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '导出积分失败：$e',
        type: GlassToastType.error,
      );
    }
  });
}

/// 清除全部评分记录（需要二次确认 + PIN）。
Future<void> clearAllScores(BuildContext context) async {
  final confirmed = await confirmSettings(
    context,
    title: '确认清除',
    message: '确定要清除所有评分记录吗？回收站与修改历史也会一并清空。\n\n清除前会自动创建一份备份快照。',
    confirmLabel: '清除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;

  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      if (context.mounted) {
        showSettingsMessage(
          context,
          message: 'PIN 验证失败',
          type: GlassToastType.error,
        );
      }
      return;
    }
    if (!context.mounted) return;
    try {
      await runBusy(
        context,
        () => BackupService.instance.resetScoreRecords(),
        message: '正在清除评分记录…',
      );
      if (!context.mounted) return;
      // 记录、统计、榜单、回收站全变了：所有相关 Provider 一起重读
      // （旧实现只调了 ScoreItemProvider.loadItems——刷错了对象，界面纹丝不动）。
      await _reloadAllData(context);
      if (!context.mounted) return;
      showSettingsMessage(context, message: '全部评分记录已清除');
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '清除失败：$e',
        type: GlassToastType.error,
      );
    }
  });
}

/// 重置数据库：清空全部班级业务数据，保留设置与解锁凭据。
Future<void> resetDatabase(BuildContext context) async {
  final confirmed = await confirmSettings(
    context,
    title: '重置数据库',
    message:
        '将清空分组、学生、预设评分项、全部评分记录（含回收站与修改历史）、课程表与调休。\n\n'
        '设置、解锁 PIN 与已登记的 USB 密钥不受影响；重置前会自动创建一份备份快照。\n\n'
        '若已开启多端同步，清空会同步到云端和其他设备。',
    confirmLabel: '重置',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;

  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      if (context.mounted) {
        showSettingsMessage(
          context,
          message: 'PIN 验证失败',
          type: GlassToastType.error,
        );
      }
      return;
    }
    if (!context.mounted) return;
    try {
      await runBusy(
        context,
        () => BackupService.instance.resetAll(),
        message: '正在重置数据库…',
      );
      if (!context.mounted) return;
      await _reloadAllData(context);
      if (!context.mounted) return;
      showSettingsMessage(context, message: '数据库已重置');
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '重置失败：$e',
        type: GlassToastType.error,
      );
    }
  });
}

/// 重置全部设置（恢复出厂）：数据、设置、PIN、USB 密钥与同步配置全部重置。
Future<void> resetAllSettings(BuildContext context) async {
  final confirmed = await confirmSettings(
    context,
    title: '重置全部设置',
    message:
        '将清空全部数据，并把所有设置恢复为默认值：主题色、计分规则、解锁 PIN、USB 密钥、AI 服务商与多端同步配置都会被重置，应用会回到首次设置 PIN 的页面。\n\n'
        '重置前会自动创建一份备份快照，备份文件会保留（不会被删除）。',
    confirmLabel: '重置全部',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;

  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      if (context.mounted) {
        showSettingsMessage(
          context,
          message: 'PIN 验证失败',
          type: GlassToastType.error,
        );
      }
      return;
    }
    if (!context.mounted) return;
    try {
      await runBusy(
        context,
        () async {
          await SyncService.instance.disable();
          await BackupService.instance.resetAllSettings();
        },
        message: '正在重置全部设置…',
      );
      if (!context.mounted) return;
      SyncService.instance.invalidateConfig();
      await _reloadAllData(context, settingsReset: true);
      if (!context.mounted) return;
      showSettingsMessage(context, message: '已恢复出厂设置，请重新设置解锁 PIN');
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '重置失败：$e',
        type: GlassToastType.error,
      );
    }
  });
}

/// 数据类操作完成后的统一刷新：把各 Provider 的缓存全部从数据库重读。
///
/// 旧实现只刷新 Group / Student / ScoreItem 中的两三个，且清空评分后还刷错了
/// ScoreItemProvider——仪表盘、查询页、课表仍然显示旧数据，直到重启。
Future<void> _reloadAllData(
  BuildContext context, {
  bool settingsReset = false,
  bool reloadAuthState = false,
}) async {
  final group = context.read<GroupProvider>();
  final student = context.read<StudentProvider>();
  final item = context.read<ScoreItemProvider>();
  final score = context.read<ScoreProvider>();
  final auth = context.read<AuthProvider>();
  final personalization = context.read<PersonalizationProvider>();
  final desktop = context.read<DesktopScheduleProvider>();

  await Future.wait([
    group.loadGroups(),
    student.loadStudents(),
    item.loadItems(),
  ]);
  await score.reloadFromDatabase();
  if (settingsReset) {
    await desktop.reloadFromDatabase();
    await personalization.reloadFromDatabase();
    // Auth 最后重读：清空 pin_hash 后应用会立刻回到 PIN 设置页。
    await auth.reloadFromDatabase();
    await SyncService.instance.primeStatus();
  } else if (reloadAuthState) {
    // 导入整库后：PIN / 课程表 / USB 密钥都可能换了，全部重读。
    await auth.reloadFromDatabase();
  } else {
    await auth.loadCourseSchedules();
    await auth.loadUsbKeys();
  }
}

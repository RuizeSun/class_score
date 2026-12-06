import 'dart:io';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import 'package:path/path.dart' as p;
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../providers/auth_provider.dart';
import '../../providers/group_provider.dart';
import '../../providers/student_provider.dart';
import '../../providers/score_item_provider.dart';
import '../../services/backup_service.dart';
import '../../services/heavy_compute.dart';
import '../../services/update_service.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/loading_state.dart';
import 'pin_dialogs.dart';
import 'update_dialog.dart';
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
              subtitle: const Text('开启后解锁时可输入最多100位密码，只要包含原始6位PIN码即可成功解锁'),
              value: auth.useLongPin,
              onChanged: (value) => auth.setUseLongPin(value),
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
              subtitle: const Text('从 Gitee / GitHub Releases 检查并安装新版本'),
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
  try {
    // 用户在设置页显式点「导出数据库」：不受节流限制，必定产生一份新备份。
    // 整库快照期间显示忙碌遮罩，否则窗口会静默冻结、容易被当成卡死。
    final path = await runBusy(
      context,
      () => BackupService.instance.createBackup(force: true),
      message: '正在导出数据库…',
    );
    if (!context.mounted) return;
    showSettingsMessage(context, message: '备份已创建: $path');
  } catch (e) {
    if (!context.mounted) return;
    showSettingsMessage(
      context,
      message: '导出失败: $e',
      type: GlassToastType.error,
    );
  }
}

Future<void> importDatabase(BuildContext context) async {
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      showSettingsMessage(
        context,
        message: 'PIN 验证失败',
        type: GlassToastType.error,
      );
      return;
    }
    // 使用文件选择器让用户挑选本地 JSON 文件
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (result == null || result.files.isEmpty) {
      // 用户取消选择
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '未选择文件',
        type: GlassToastType.warning,
      );
      return;
    }
    final path = result.files.single.path;
    if (path == null) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '文件路径无效',
        type: GlassToastType.error,
      );
      return;
    }
    // 读取 + 解码 + 清库 + 写回整库：耗时且会阻塞，期间给出明确反馈。
    // 上面 await 过文件选择器，用 context 前先确认页面还在。
    if (!context.mounted) return;
    final success = await runBusy(
      context,
      () async {
        final jsonStr = await File(path).readAsString();
        return BackupService.instance.importFromJson(jsonStr);
      },
      message: '正在导入数据库…',
    );
    if (!context.mounted) return;
    showSettingsMessage(
      context,
      message: success ? '导入成功' : '导入失败',
      type: success ? GlassToastType.success : GlassToastType.error,
    );
  });
}

Future<void> exportScores(BuildContext context) async {
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      showSettingsMessage(
        context,
        message: 'PIN 验证失败',
        type: GlassToastType.error,
      );
      return;
    }
    try {
      // 获取 JSON 数据并转换为 CSV 表格。
      // 拼接可能涉及上万条记录，交给后台 isolate，导出期间窗口不再冻结。
      final csvContent = await runBusy(
        context,
        () async {
          final jsonStr = await BackupService.instance.exportToJson();
          final Map<String, dynamic> data =
              await HeavyCompute.decodeJson(jsonStr) as Map<String, dynamic>;
          final rows = <Map<String, Object?>>[
            for (final rec in (data['score_records'] as List<dynamic>? ??
                const []))
              if (rec is Map) Map<String, Object?>.from(rec),
          ];
          return HeavyCompute.buildScoresCsv(rows);
        },
        message: '正在导出积分表格…',
      );
      // 将 CSV 保存为文件，文件名包含时间戳
      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final fileName = 'scores_$timestamp.csv';
      await BackupService.instance.ensureBackupDir();
      final filePath = p.join(BackupService.instance.backupDir, fileName);
      final file = File(filePath);
      await file.writeAsString(csvContent);
      if (!context.mounted) return;
      showSettingsMessage(context, message: '积分已导出为表格至 $filePath');
    } catch (e) {
      if (!context.mounted) return;
      showSettingsMessage(
        context,
        message: '导出积分失败: $e',
        type: GlassToastType.error,
      );
    }
  });
}

/// 清除全部评分记录（需要验证PIN）
Future<void> clearAllScores(BuildContext context) async {
  // 先让用户确认操作
  final confirmed = await confirmSettings(
    context,
    title: '确认清除',
    message: '确定要清除所有评分记录吗？此操作不可恢复。',
    confirmLabel: '清除',
    destructive: true,
  );
  if (!confirmed) return;

  if (!context.mounted) return;
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      showSettingsMessage(
        context,
        message: 'PIN 验证失败',
        type: GlassToastType.error,
      );
      return;
    }
    await runBusy(
      context,
      () => BackupService.instance.resetScoreRecords(),
      message: '正在清除评分记录…',
    );
    // 清除评分记录后需要刷新 ScoreProvider 的缓存数据
    await context.read<ScoreItemProvider>().loadItems();
    if (!context.mounted) return;
    showSettingsMessage(context, message: '全部评分记录已清除');
  });
}

Future<void> resetDatabase(BuildContext context) async {
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      showSettingsMessage(
        context,
        message: 'PIN 验证失败',
        type: GlassToastType.error,
      );
      return;
    }
    await runBusy(
      context,
      () => BackupService.instance.resetAll(),
      message: '正在重置数据库…',
    );
    // 重置数据库后需要刷新所有 Provider 的缓存数据
    await Future.wait([
      context.read<GroupProvider>().loadGroups(),
      context.read<StudentProvider>().loadStudents(),
      context.read<ScoreItemProvider>().loadItems(),
    ]);
    if (!context.mounted) return;
    showSettingsMessage(context, message: '数据库已重置');
  });
}

Future<void> resetAllSettings(BuildContext context) async {
  await showPinDialog(context, (pin) async {
    final auth = context.read<AuthProvider>();
    if (!auth.verifyPin(pin)) {
      showSettingsMessage(
        context,
        message: 'PIN 验证失败',
        type: GlassToastType.error,
      );
      return;
    }
    await runBusy(
      context,
      () async {
        await BackupService.instance.resetAll();
        await BackupService.instance.clearAllBackups();
      },
      message: '正在重置全部设置…',
    );
    // 重置全部设置后需要刷新所有 Provider 的缓存数据
    await Future.wait([
      context.read<GroupProvider>().loadGroups(),
      context.read<StudentProvider>().loadStudents(),
      context.read<ScoreItemProvider>().loadItems(),
    ]);
    if (!context.mounted) return;
    showSettingsMessage(context, message: '全部设置已重置');
  });
}

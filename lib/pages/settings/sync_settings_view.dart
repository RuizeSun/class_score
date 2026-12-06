import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path/path.dart' as p;

import '../../database/database_helper.dart';
import '../../services/backup_service.dart';
import '../../services/sync/s3_client.dart';
import '../../services/sync/sync_config_file.dart';
import '../../services/sync/sync_config_store.dart';
import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_paths.dart';
import '../../services/sync/sync_repository.dart';
import '../../services/sync/sync_service.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/glass_inputs.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/sync_progress.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// 设置 → 多端同步。
///
/// 刻意做成「一页一开关 + 四个框」：
/// - 日常状态下这一页只有一行状态 + 一个「立即同步」，不用每天操作；
/// - 配置只在第一次填，之后收进折叠区；
/// - 危险动作（用云端数据覆盖本机）单独隔开，并要求二次确认。
class SyncSettingsView extends StatefulWidget {
  const SyncSettingsView({super.key});

  /// 由设置页 Hub 接上：跳到「同步冲突」分项。
  ///
  /// 冲突的逐条处理单独做成一个分项（而不是塞在这一页里），是因为它可能
  /// 有几十条、每条都要展开看差异；挤在配置页里会把日常只需要看一眼的
  /// 状态与开关埋掉。
  static void Function()? openConflicts;

  @override
  State<SyncSettingsView> createState() => _SyncSettingsViewState();
}

class _SyncSettingsViewState extends State<SyncSettingsView> {
  final _endpoint = TextEditingController();
  final _bucket = TextEditingController();
  final _accessKey = TextEditingController();
  final _secretKey = TextEditingController();
  final _region = TextEditingController(text: 'auto');
  final _prefix = TextEditingController();

  bool _loading = true;
  bool _enabled = false;
  bool _configured = false;
  bool _busy = false;
  bool _pathStyle = true;
  bool _obscureSecret = true;
  bool _showAdvanced = false;
  String? _testResult;
  bool _testOk = false;
  int _conflictCount = 0;
  List<File> _discarded = const [];
  SyncPhase? _lastPhase;

  @override
  void initState() {
    super.initState();
    _load();
    SyncService.instance.addListener(_onServiceChanged);
  }

  @override
  void dispose() {
    SyncService.instance.removeListener(_onServiceChanged);
    _endpoint.dispose();
    _bucket.dispose();
    _accessKey.dispose();
    _secretKey.dispose();
    _region.dispose();
    _prefix.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    // 同步期间每上报一次进度都会 notify（首同步几十次）。冲突数只跟
    // 「有没有应用远端事件」有关，不必每次都去查一遍库；只在阶段切换时补查。
    // 开关的真实状态以服务为准：keepRemote / 换回旧库都会在别处关掉同步，
    // 只信本地 _enabled 的话，界面会一直显示「已开启」而实际早就停了。
    if (_enabled != SyncService.instance.enabled) {
      _enabled = SyncService.instance.enabled;
    }
    final phase = SyncService.instance.state.phase;
    final phaseChanged = phase != _lastPhase;
    _lastPhase = phase;
    setState(() {});
    if (phaseChanged) _refreshConflictCount();
  }

  Future<void> _refreshConflictCount() async {
    try {
      final count = await SyncRepository.instance.conflictCount();
      if (!mounted || count == _conflictCount) return;
      setState(() => _conflictCount = count);
    } catch (_) {}
  }

  Future<void> _load() async {
    try {
      final config = await SyncConfigStore.instance.load();
      final enabled = await SyncConfigStore.instance.isEnabled();
      if (!mounted) return;
      setState(() {
        _configured = config != null && config.isComplete;
        _enabled = enabled;
        if (config != null) {
          _endpoint.text = config.endpoint;
          _bucket.text = config.bucket;
          _accessKey.text = config.accessKey;
          _secretKey.text = config.secretKey;
          _region.text = config.region;
          _prefix.text = config.prefix;
          _pathStyle = config.pathStyle;
        }
        _loading = false;
      });
      await _refreshConflictCount();
      await _refreshDiscarded();
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  SyncConfig _draftConfig() => SyncConfig(
    endpoint: _endpoint.text.trim(),
    bucket: _bucket.text.trim(),
    region: _region.text.trim().isEmpty ? 'auto' : _region.text.trim(),
    prefix: _prefix.text.trim(),
    pathStyle: _pathStyle,
    accessKey: _accessKey.text.trim(),
    secretKey: _secretKey.text,
    spaceId: SyncConfig.defaultSpaceId,
  );

  /// 开启同步前：给既有数据补身份 + 打开变更捕获。
  ///
  /// 补身份是**纯新增**（只往旁挂表写），不动任何业务行，所以这一步本身
  /// 不可能损坏数据；失败也只会让同步不可用，业务照常。
  Future<void> _prepareForSync() async {
    await DatabaseHelper.instance.backfillEntityUids();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  }

  /// 关闭同步：连变更捕获一起关掉，业务写回到零额外开销。
  Future<void> _pauseSync() async {
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
  }

  Future<void> _test() async {
    final config = _draftConfig();
    if (!config.isComplete) {
      setState(() {
        _testOk = false;
        _testResult = '请先填写端点、桶名和两个密钥';
      });
      return;
    }
    setState(() {
      _busy = true;
      _testResult = null;
    });
    try {
      final client = S3Client(config);
      final paths = SyncPaths(config);
      // 只列一个对象：够判断「能不能读这个桶」，不会误删任何东西。
      await client.checkAccess(paths.journalPrefix);
      if (!mounted) return;
      setState(() {
        _testOk = true;
        _testResult = '连接成功，可以开始同步';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testResult = '$error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool enable = false}) async {
    final config = _draftConfig();
    if (!config.isComplete) {
      showSettingsMessage(
        context,
        message: '请把端点、桶名、Access Key、Secret Key 填全',
        type: GlassToastType.warning,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await SyncConfigStore.instance.save(config);
      if (enable) {
        await SyncConfigStore.instance.setEnabled(true);
        // 打开同步：先给现有数据补身份，再让引擎跑一次。
        await _prepareForSync();
        SyncService.instance.invalidateConfig();
        // **不要 await 整次首同步**：几万条历史要几十秒到一分多钟，
        // 等在这里等于让「保存并开启」这个按钮僵住那么久，而进度条
        // 恰好在这段 await 里画不出来（界面根本没机会重建）。
        // 这里只负责把引擎启动起来并排上第一次同步，进度由 SyncService
        // 的状态推给界面。
        unawaited(SyncService.instance.init(runInitialSync: false));
        unawaited(SyncService.instance.syncNow());
      }
      if (!mounted) return;
      setState(() {
        _configured = true;
        _enabled = enable || _enabled;
      });
      showSettingsMessage(context, message: enable ? '已开启同步' : '已保存');
    } catch (error) {
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: '保存失败：$error',
        type: GlassToastType.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---- 凭据文件：导出 / 导入 ----

  /// 导出当前存储配置到文件。
  ///
  /// 默认加密：这份文件里装的是 Access Key 与 Secret Key，明文落在桌面、
  /// 网盘或微信里就等于把桶交出去。只有用户显式勾掉「加密保存」才写明文，
  /// 且文件里会标 `encrypted: false`，导入端据此决定要不要口令。
  Future<void> _exportConfigFile() async {
    final config = _draftConfig();
    if (!config.isComplete) {
      showSettingsMessage(
        context,
        message: '请先把端点、桶名和两个密钥填全再导出',
        type: GlassToastType.warning,
      );
      return;
    }
    final choice = await _askExportPassword();
    if (choice == null || !mounted) return;
    final password = choice.password;
    if (password != null &&
        password.length < SyncConfigFile.minPasswordLength) {
      showSettingsMessage(
        context,
        message: '口令太短：至少 6 位，否则加密形同虚设',
        type: GlassToastType.warning,
      );
      return;
    }
    // 保存对话框：给一个带日期的默认文件名，用户直接回车即可。
    String? target;
    try {
      target = await FilePicker.platform.saveFile(
        dialogTitle: '保存同步配置',
        fileName: SyncConfigFile.suggestedFileName(),
        type: FileType.custom,
        allowedExtensions: const ['json'],
        lockParentWindow: true,
      );
    } catch (error) {
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: '打开保存对话框失败：$error',
        type: GlassToastType.error,
      );
      return;
    }
    if (target == null || target.isEmpty) return;
    // Windows 的保存对话框不会自动补扩展名（allowedExtensions 只是过滤器），
    // 用户直接点「保存」时拿到的可能是无后缀路径，导入端按 .json 筛就看不见了。
    if (!target.toLowerCase().endsWith('.json')) target = '$target.json';
    if (!mounted) return;
    try {
      final path = await runBusy(
        context,
        () => SyncConfigFile.exportToFile(
          config,
          path: target!,
          password: password,
        ),
        // 加密导出要在后台跑 12 万次 PBKDF2，约一秒；期间必须有遮罩，
        // 否则看起来像「点了没反应」。
        message: password == null ? '正在导出配置…' : '正在加密并导出配置…',
      );
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: password == null ? '已导出到 $path（未加密，注意保管）' : '已加密导出到 $path',
      );
    } catch (error) {
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: '导出失败：$error',
        type: GlassToastType.error,
      );
    }
  }

  /// 从文件导入配置，直接填入表单并保存到本机（不自动开启同步）。
  ///
  /// 不自动开启是刻意的：用户可能只是想先看看那台机器用的哪个桶。
  /// 导入成功后提示去哪开启，比替他做一个联网动作更稳妥。
  Future<void> _importConfigFile() async {
    String? source;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择同步配置文件',
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      source = result?.files.single.path;
    } catch (error) {
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: '打开选择对话框失败：$error',
        type: GlassToastType.error,
      );
      return;
    }
    if (source == null || source.isEmpty) return;
    if (!mounted) return;

    // 先只读文件头判断要不要口令，避免让用户对明文文件也输一遍口令。
    bool encrypted;
    String content;
    try {
      content = await File(source).readAsString();
      encrypted = _needsPassword(content);
    } catch (error) {
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: '读取文件失败：$error',
        type: GlassToastType.error,
      );
      return;
    }
    if (!mounted) return;

    String? password;
    if (encrypted) {
      password = await _askImportPassword();
      if (password == null) return;
      if (!mounted) return;
    }

    try {
      final config = await runBusy(
        context,
        () => SyncConfigFile.decode(content, password: password),
        message: encrypted ? '正在解密并校验配置…' : '正在读取配置…',
      );
      if (!mounted) return;
      await SyncConfigStore.instance.save(config);
      // 配置换了，引擎里的缓存必须作废，否则还会拿旧端点去同步。
      SyncService.instance.invalidateConfig();
      await _load();
      if (!mounted) return;
      showSettingsMessage(context, message: '配置已导入。需要的话在上面打开「开启多端同步」。');
    } catch (error) {
      if (!mounted) return;
      final message = error is SyncConfigFileException
          ? error.message
          : '$error';
      showSettingsMessage(
        context,
        message: '导入失败：$message',
        type: GlassToastType.error,
      );
    }
  }

  /// 文件头里是否有 `"encrypted": true`。
  ///
  /// 用轻量判断而不是完整解析：这一步只是为了决定「要不要弹口令框」，
  /// 真正的合法性校验交给 [SyncConfigFile.decode]。
  bool _needsPassword(String content) {
    try {
      final data = jsonDecode(content);
      return data is Map && data['encrypted'] == true;
    } catch (_) {
      return false;
    }
  }

  /// 导出前问一次：是否加密、口令是什么。返回 null 表示取消。
  Future<({String? password})?> _askExportPassword() async {
    final controller = TextEditingController();
    var encrypt = true;
    var obscure = true;
    try {
      return await GlassDialog.show<({String? password})>(
        context: context,
        title: '导出同步配置',
        barrierDismissible: true,
        // 表单状态（是否加密、口令是否明文）交给 StatefulBuilder 管；
        // GlassAlertPlatter 已经把内容包在可滚动区里，这里只要 Column(min)。
        content: StatefulBuilder(
          builder: (dialogContext, setLocal) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '文件里包含访问密钥。加密后需要口令才能导入，'
                '换机时请把口令一起带好——口令丢了文件就打不开了。',
                style: TextStyle(
                  fontSize: SettingsLayout.hintFontSize,
                  color: Theme.of(
                    dialogContext,
                  ).colorScheme.onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 12),
              GlassSwitchTile(
                value: encrypt,
                onChanged: (value) => setLocal(() => encrypt = value),
                title: const Text('加密保存'),
                dense: true,
              ),
              if (encrypt) ...[
                const SizedBox(height: 8),
                GlassInput(
                  controller: controller,
                  label: '口令（至少 6 位）',
                  obscureText: obscure,
                  suffixIcon: Icon(
                    obscure ? Icons.visibility_off : Icons.visibility,
                    size: 18,
                  ),
                  onSuffixTap: () => setLocal(() => obscure = !obscure),
                ),
              ],
            ],
          ),
        ),
        actions: [
          GlassDialogAction(
            label: '取消',
            onPressed: () =>
                Navigator.of(context, rootNavigator: true).pop(null),
          ),
          GlassDialogAction(
            label: '导出',
            isPrimary: true,
            onPressed: () => Navigator.of(
              context,
              rootNavigator: true,
            ).pop((password: encrypt ? controller.text : null)),
          ),
        ],
      );
    } finally {
      controller.dispose();
    }
  }

  /// 导入加密文件时问口令。返回 null 表示取消。
  Future<String?> _askImportPassword() async {
    final controller = TextEditingController();
    var obscure = true;
    try {
      return await GlassDialog.show<String>(
        context: context,
        title: '这个配置已加密',
        barrierDismissible: true,
        content: StatefulBuilder(
          builder: (dialogContext, setLocal) => GlassInput(
            controller: controller,
            label: '口令',
            obscureText: obscure,
            autofocus: true,
            suffixIcon: Icon(
              obscure ? Icons.visibility_off : Icons.visibility,
              size: 18,
            ),
            onSuffixTap: () => setLocal(() => obscure = !obscure),
          ),
        ),
        actions: [
          GlassDialogAction(
            label: '取消',
            onPressed: () =>
                Navigator.of(context, rootNavigator: true).pop(null),
          ),
          GlassDialogAction(
            label: '导入',
            isPrimary: true,
            onPressed: () =>
                Navigator.of(context, rootNavigator: true).pop(controller.text),
          ),
        ],
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _toggleEnabled(bool value) async {
    if (value && !_configured) {
      await _save(enable: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await SyncConfigStore.instance.setEnabled(value);
      if (value) {
        await _prepareForSync();
        SyncService.instance.invalidateConfig();
        // 同 _save：不 await 首同步，否则开关会在原地转很久。
        unawaited(SyncService.instance.init(runInitialSync: false));
        unawaited(SyncService.instance.syncNow());
      } else {
        await _pauseSync();
      }
      if (!mounted) return;
      setState(() => _enabled = value);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _keepLocal() async {
    final confirmed = await _confirm(
      title: '用本机数据覆盖云端？',
      body:
          '云端现在那一份会被替换成本机的数据，其他设备下次同步时会看到'
          '「云端被换过」并需要重新选择。\n\n'
          '本机的数据不会被动到，且替换前会自动在本地留一份快照。',
      confirmLabel: '确定用本机',
    );
    if (!confirmed) return;
    await _runDecision(() => SyncService.instance.keepLocal(), '已用本机数据重建云端');
  }

  Future<void> _keepRemote() async {
    final confirmed = await _confirm(
      title: '用云端数据覆盖本机？',
      body:
          '本机现在的学生、分组与评分记录会被云端那份替换掉，同步会随即关闭。\n\n'
          '被替换的本机数据会存成「曾舍弃的数据库」，之后可以一键换回来。',
      confirmLabel: '确定用云端',
    );
    if (!confirmed) return;
    await _runDecision(
      () => SyncService.instance.keepRemote(),
      '已用云端数据替换本机，同步已关闭',
    );
    await _refreshDiscarded();
  }

  Future<void> _merge() async {
    final confirmed = await _confirm(
      title: '把两端数据合并？',
      body:
          '云端的和本机的数据会同时出现在这份库里。\n\n'
          '学生的身份按内部 uid 区分，不会串人；学号撞车时会自动给后来的一条'
          '换一个新学号；同一天有不同调休安排这类改不了号的冲突会留痕，'
          '在下面的「同步冲突」里能看到。',
      confirmLabel: '确定合并',
    );
    if (!confirmed) return;
    await _runDecision(() => SyncService.instance.mergeRemote(), '已合并两端数据');
  }

  Future<void> _runDecision(
    Future<String?> Function() action,
    String successText,
  ) async {
    setState(() => _busy = true);
    try {
      final error = await action();
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: error ?? successText,
        type: error == null ? GlassToastType.success : GlassToastType.error,
      );
      await _refreshConflictCount();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
  }) async {
    final confirmed = await confirmSettings(
      context,
      title: title,
      message: body,
      confirmLabel: confirmLabel,
    );
    return confirmed && mounted;
  }

  Future<void> _refreshDiscarded() async {
    try {
      final files = await BackupService.instance.listDiscardedBackups();
      if (!mounted) return;
      setState(() => _discarded = files);
    } catch (_) {}
  }

  Future<void> _restoreDiscarded(File file) async {
    final confirmed = await _confirm(
      title: '换回这份数据？',
      body:
          '当前库会被这份文件整库替换，同步会随即关闭——'
          '因为这份数据与云端已经对应不上，需要你之后再手动开启并重新选择。\n\n'
          '当前库同样会先存档，不会丢。',
      confirmLabel: '确定换回',
    );
    if (!confirmed) return;
    setState(() => _busy = true);
    try {
      final restored = await BackupService.instance.restoreBackup(
        file.path,
        archivePrevious: true,
      );
      // 换回旧库后必须关同步：本机水位与云端已经对不上，带着旧水位继续同步
      // 等于把刚找回来的数据又推错地方。
      await SyncService.instance.disable();
      await DatabaseHelper.instance.reloadAll();
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: restored ? '已换回该份数据，同步已关闭' : '这份文件无法使用，已保持原数据',
        type: restored ? GlassToastType.success : GlassToastType.error,
      );
      await _refreshDiscarded();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 跳到「同步冲突」分项（逐条处理在那一页，这里只是一个入口）。
  void _openConflicts() => SyncSettingsView.openConflicts?.call();

  Future<void> _restoreFromCloud() async {
    final confirmed = await confirmSettings(
      context,
      title: '用云端数据覆盖本机？',
      message:
          '当前机器上的学生、分组与评分记录会被云端版本替换。\n\n'
          '执行前会自动在本机留一份完整快照，万一选错了可以再切回来。',
      confirmLabel: '确定覆盖',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      final error = await SyncService.instance.restoreFromCloud();
      if (!mounted) return;
      showSettingsMessage(
        context,
        message: error ?? '已用云端数据恢复',
        type: error == null ? GlassToastType.success : GlassToastType.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const PageLoadingView(label: '正在读取同步设置…');
    }
    final state = SyncService.instance.state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- 第一块：日常只需要看这一行 ----
        const SettingsSectionTitle(
          title: '同步',
          subtitle: '把本机的班级数据同步到自己的对象存储，多台机器共用同一份。',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.sync),
              value: _enabled,
              onChanged: _busy ? null : _toggleEnabled,
              title: const Text('开启多端同步'),
              subtitle: Text(state.summary),
            ),
          ],
        ),
        if (_enabled) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              GlassActionButton.icon(
                onPressed: _busy || state.phase == SyncPhase.syncing
                    ? null
                    : () => SyncService.instance.syncNow(),
                icon: const Icon(Icons.sync, size: 16),
                label: Text(state.phase == SyncPhase.syncing ? '同步中…' : '立即同步'),
              ),
              const SizedBox(width: 12),
              if (_configured)
                GlassActionButton.icon(
                  onPressed: _busy ? null : _restoreFromCloud,
                  icon: const Icon(Icons.cloud_download, size: 16),
                  label: const Text('从云端恢复'),
                ),
            ],
          ),
          // 同步进行中：把「第几批 / 共几批」摆出来。
          // 首次开启同步就在这一页等（几万条要一分多钟），没有进度条时
          // 用户分不清是在上传还是已经卡死。
          if (state.showsProgress) ...[
            const SizedBox(height: 10),
            Text(
              state.progress!.label,
              style: const TextStyle(fontSize: SettingsLayout.hintFontSize),
            ),
            const SizedBox(height: 6),
            SyncProgressBar(progress: state.progress!, height: 5),
            const SizedBox(height: 4),
            Text(
              state.progress!.fraction == null
                  ? '这一步无法预估剩余量，稍等就好'
                  : '${state.progress!.percentLabel} · '
                        '${state.progress!.done}/${state.progress!.total}',
              style: TextStyle(
                fontSize: SettingsLayout.hintFontSize,
                color: Theme.of(context).hintColor,
              ),
            ),
          ],
          if (state.lastError != null) ...[
            const SizedBox(height: 8),
            Text(
              state.lastError!,
              style: TextStyle(
                fontSize: SettingsLayout.hintFontSize,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          // 需要用户拿主意的时候，直接把**每一个**出口都摆出来。
          //
          // 这里曾经只渲染「用云端数据开始」一个按钮，而提示文案却写着
          // 「或保留本机数据并同步」——用户点「立即同步」只会撞回同一提示，
          // 变成死循环。文案里提到的每个选择都必须有对应的按钮。
          if (state.phase == SyncPhase.needsAttention) ...[
            const SizedBox(height: 8),
            Text(
              state.message,
              style: const TextStyle(fontSize: SettingsLayout.hintFontSize),
            ),
            if (state.remoteSummary.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                state.remoteSummary,
                style: TextStyle(
                  fontSize: SettingsLayout.hintFontSize,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ],
            const SizedBox(height: 10),
            _DecisionButtons(
              decision: state.decision,
              busy: _busy,
              onKeepLocal: _keepLocal,
              onKeepRemote: _keepRemote,
              onMerge: _merge,
            ),
          ],
          if (state.pendingCount > 0) ...[
            const SizedBox(height: 8),
            Text(
              '本机还有 ${state.pendingCount} 条改动待上传',
              style: TextStyle(
                fontSize: SettingsLayout.hintFontSize,
                color: Theme.of(context).hintColor,
              ),
            ),
          ],
        ],

        const SizedBox(height: SettingsLayout.sectionSpacing),

        // ---- 第二块：配置（配好之后默认折叠，平时不占视线）----
        Row(
          children: [
            const SettingsSectionTitle(title: '存储配置'),
            const Spacer(),
            GlassOnSolid(
              child: GlassActionButton(
                onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
                variant: GlassActionVariant.transparent,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                fontSize: 13,
                child: Text(_configured && !_showAdvanced ? '修改' : '收起'),
              ),
            ),
          ],
        ),
        if (!_configured || _showAdvanced) ...[
          const SizedBox(height: 8),
          SettingsPanelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GlassInput(
                  controller: _endpoint,
                  label: '服务端点',
                  hint: 'https://你的存储域名',
                ),
                const SizedBox(height: 12),
                GlassInput(
                  controller: _bucket,
                  label: '存储桶',
                  hint: 'bucket 名称',
                ),
                const SizedBox(height: 12),
                GlassInput(
                  controller: _accessKey,
                  label: 'Access Key',
                  hint: '访问密钥 ID',
                ),
                const SizedBox(height: 12),
                GlassInput(
                  controller: _secretKey,
                  label: 'Secret Key',
                  hint: '访问密钥',
                  obscureText: _obscureSecret,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureSecret ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () =>
                        setState(() => _obscureSecret = !_obscureSecret),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: GlassInput(
                        controller: _region,
                        label: '区域',
                        hint: 'auto / us-east-1',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: GlassInput(
                        controller: _prefix,
                        label: '路径前缀（可空）',
                        hint: '留空即可',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                GlassSwitchTile(
                  dense: true,
                  value: _pathStyle,
                  onChanged: (value) => setState(() => _pathStyle = value),
                  title: const Text('使用路径风格'),
                  subtitle: const Text('自建 / MinIO 一般要开；云厂商一般要关'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    GlassActionButton.icon(
                      onPressed: _busy ? null : _test,
                      icon: const Icon(Icons.wifi_tethering, size: 16),
                      label: const Text('测试连接'),
                    ),
                    const SizedBox(width: 12),
                    GlassActionButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _save(enable: !_configured),
                      icon: const Icon(Icons.save, size: 16),
                      label: Text(_configured ? '保存' : '保存并开启'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // 凭据文件：换机 / 重装 / 给同事配同一台存储时不用手抄四个字段。
                // 两个按钮并排放在配置区底部——它们是「配置的搬运」，不是日常操作。
                Row(
                  children: [
                    GlassActionButton.icon(
                      onPressed: _busy ? null : _exportConfigFile,
                      icon: const Icon(Icons.ios_share, size: 16),
                      label: const Text('导出配置'),
                      tooltip: '把当前存储配置保存为文件（可加密）',
                    ),
                    const SizedBox(width: 12),
                    GlassActionButton.icon(
                      onPressed: _busy ? null : _importConfigFile,
                      icon: const Icon(Icons.file_download_outlined, size: 16),
                      label: const Text('导入配置'),
                      tooltip: '从配置文件一键填好并保存',
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '配置文件里包含访问密钥：加密导出需要口令，口令丢了文件就打不开。',
                  style: TextStyle(
                    fontSize: SettingsLayout.hintFontSize,
                    color: Theme.of(context).hintColor,
                  ),
                ),
                if (_testResult != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _testResult!,
                    style: TextStyle(
                      fontSize: SettingsLayout.hintFontSize,
                      color: _testOk
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '密钥在这台机器上用 Windows 账户加密保存，换账户登录读不出来，也不会同步到其他机器。',
                  style: TextStyle(
                    fontSize: SettingsLayout.hintFontSize,
                    color: Theme.of(context).hintColor,
                  ),
                ),
              ],
            ),
          ),
        ],

        // ---- 曾舍弃的数据库：选了「仅保留云端」之后的那份本机数据 ----
        if (_discarded.isNotEmpty) ...[
          const SizedBox(height: SettingsLayout.sectionSpacing),
          const SettingsSectionTitle(
            title: '曾舍弃的数据库',
            subtitle:
                '在多端同步里选择「仅保留云端」时，原来的本机数据被存成了下面这些文件。'
                '点一下即可整库换回，换回后同步会自动关闭。',
          ),
          const SizedBox(height: 8),
          for (final file in _discarded)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    Icons.archive_outlined,
                    size: 16,
                    color: Theme.of(context).hintColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      p.basename(file.path).replaceFirst('discarded-', ''),
                      style: const TextStyle(
                        fontSize: SettingsLayout.hintFontSize,
                      ),
                    ),
                  ),
                  GlassOnSolid(
                    child: GlassActionButton(
                      onPressed: _busy ? null : () => _restoreDiscarded(file),
                      variant: GlassActionVariant.transparent,
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      fontSize: 13,
                      child: const Text('换回这一份'),
                    ),
                  ),
                ],
              ),
            ),
        ],

        // ---- 第三块：冲突（只有真出现时才占位置）----
        //
        // 这里曾经只有一行「N 条记录保留了本机内容」。那是个只会涨的数字：
        // 用户既看不到是哪几条，也没法确认自己到底失去了什么，更没法把它
        // 处理掉。现在给一个真的入口——逐条看差在哪、逐条选保留哪一端。
        if (_conflictCount > 0) ...[
          const SizedBox(height: SettingsLayout.sectionSpacing),
          SettingsSectionTitle(
            title: '同步冲突',
            subtitle:
                '两端都改过同一条内容时，机器不能替你判断哪份是对的，'
                '所以先保留本机并留在这里等你处理。',
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('$_conflictCount 条待处理'),
              const SizedBox(width: 16),
              GlassActionButton.icon(
                onPressed: _busy ? null : _openConflicts,
                icon: const Icon(Icons.rule, size: 16),
                label: const Text('逐条查看并处理'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 需要用户拿主意时摆出来的三个出口。
///
/// 为什么三个都摆：这四个字（仅保留云端 / 仅保留本机 / 合并）各自对应
/// 完全不同的数据后果，藏起任何一个，用户就只能点唯一可见的那个按钮——
/// 而那个按钮恰好是破坏性最强的一个。
class _DecisionButtons extends StatelessWidget {
  const _DecisionButtons({
    required this.decision,
    required this.busy,
    required this.onKeepLocal,
    required this.onKeepRemote,
    required this.onMerge,
  });

  final SyncDecision decision;
  final bool busy;
  final VoidCallback onKeepLocal;
  final VoidCallback onKeepRemote;
  final VoidCallback onMerge;

  @override
  Widget build(BuildContext context) {
    final hint = TextStyle(
      fontSize: SettingsLayout.hintFontSize,
      color: Theme.of(context).hintColor,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            GlassActionButton.icon(
              onPressed: busy ? null : onKeepRemote,
              icon: const Icon(Icons.cloud_download, size: 16),
              label: const Text('仅保留云端'),
            ),
            GlassActionButton.icon(
              onPressed: busy ? null : onKeepLocal,
              icon: const Icon(Icons.cloud_upload, size: 16),
              label: const Text('仅保留本机'),
            ),
            GlassActionButton.icon(
              onPressed: busy ? null : onMerge,
              icon: const Icon(Icons.merge_type, size: 16),
              label: const Text('合并两端'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          decision == SyncDecision.epochChanged
              ? '云端那一份已经被别的设备换掉了。选哪一端，另一端都会被替换，'
                    '但被替换的本机数据会存档可换回。'
              : '「仅保留云端」会替换本机数据（会存档可换回）；'
                    '「仅保留本机」会重建云端（其他设备下次要重新选择）；'
                    '「合并」会把两边数据都留下。',
          style: hint,
        ),
      ],
    );
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../database/database_helper.dart';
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

/// 设置 → 多端同步。
///
/// 刻意做成「一页一开关 + 四个框」：
/// - 日常状态下这一页只有一行状态 + 一个「立即同步」，不用每天操作；
/// - 配置只在第一次填，之后收进折叠区；
/// - 危险动作（用云端数据覆盖本机）单独隔开，并要求二次确认。
class SyncSettingsView extends StatefulWidget {
  const SyncSettingsView({super.key});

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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请把端点、桶名、Access Key、Secret Key 填全')),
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
        await SyncService.instance.init();
      }
      if (!mounted) return;
      setState(() {
        _configured = true;
        _enabled = enable || _enabled;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(enable ? '已开启同步' : '已保存')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存失败：$error')));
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先把端点、桶名和两个密钥填全再导出')),
      );
      return;
    }
    final choice = await _askExportPassword();
    if (choice == null || !mounted) return;
    final password = choice.password;
    if (password != null &&
        password.length < SyncConfigFile.minPasswordLength) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('口令太短：至少 6 位，否则加密形同虚设')),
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
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('打开保存对话框失败：$error')));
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            password == null
                ? '已导出到 $path（未加密，注意保管）'
                : '已加密导出到 $path',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('导出失败：$error')));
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
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('打开选择对话框失败：$error')));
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
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('读取文件失败：$error')));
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('配置已导入。需要的话在上面打开「开启多端同步」。'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      final message = error is SyncConfigFileException ? error.message : '$error';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('导入失败：$message')));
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
      final result = await showDialog<({String? password})>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setLocal) => AlertDialog(
            title: const Text('导出同步配置'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '文件里包含访问密钥。加密后需要口令才能导入，'
                  '换机时请把口令一起带好——口令丢了文件就打不开了。',
                  style: TextStyle(fontSize: SettingsLayout.hintFontSize),
                ),
                const SizedBox(height: 12),
                GlassSwitchTile(
                  contentPadding: EdgeInsets.zero,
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
            actions: [
              GlassActionButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              GlassActionButton(
                onPressed: () => Navigator.of(dialogContext).pop(
                  (password: encrypt ? controller.text : null),
                ),
                variant: GlassActionVariant.prominent,
                child: const Text('导出'),
              ),
            ],
          ),
        ),
      );
      return result;
    } finally {
      controller.dispose();
    }
  }

  /// 导入加密文件时问口令。返回 null 表示取消。
  Future<String?> _askImportPassword() async {
    final controller = TextEditingController();
    var obscure = true;
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setLocal) => AlertDialog(
            title: const Text('这个配置已加密'),
            content: GlassInput(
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
            actions: [
              GlassActionButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              GlassActionButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(controller.text),
                variant: GlassActionVariant.prominent,
                child: const Text('导入'),
              ),
            ],
          ),
        ),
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
        await SyncService.instance.init();
      } else {
        await _pauseSync();
      }
      if (!mounted) return;
      setState(() => _enabled = value);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 首次接入：用户明确选择「用云端数据开始」。
  Future<void> _adoptRemote() async {
    setState(() => _busy = true);
    try {
      final error = await SyncService.instance.adoptRemote();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error ?? '已用云端数据开始同步')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFromCloud() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('用云端数据覆盖本机？'),
        content: const Text(
          '当前机器上的学生、分组与评分记录会被云端版本替换。\n\n'
          '执行前会自动在本机留一份完整快照，万一选错了可以再切回来。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定覆盖'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final error = await SyncService.instance.restoreFromCloud();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error ?? '已用云端数据恢复')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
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
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _enabled,
          onChanged: _busy ? null : _toggleEnabled,
          title: const Text('开启多端同步'),
          subtitle: Text(state.summary),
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
                label: Text(
                  state.phase == SyncPhase.syncing ? '同步中…' : '立即同步',
                ),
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
          // 需要用户拿主意的时候（云端已有别的设备的数据 / 落后太多），
          // 直接把决定摆在按钮上，别让用户去猜「那我该怎么同步」。
          if (state.phase == SyncPhase.needsAttention) ...[
            const SizedBox(height: 8),
            Text(
              state.message,
              style: const TextStyle(fontSize: SettingsLayout.hintFontSize),
            ),
            const SizedBox(height: 8),
            GlassActionButton.icon(
              onPressed: _busy ? null : _adoptRemote,
              icon: const Icon(Icons.cloud_sync, size: 16),
              label: const Text('用云端数据开始'),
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

        const Divider(height: 32),

        // ---- 第二块：配置（配好之后默认折叠，平时不占视线）----
        Row(
          children: [
            const SettingsSectionTitle(title: '存储配置'),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
              child: Text(
                _configured && !_showAdvanced ? '修改' : '收起',
              ),
            ),
          ],
        ),
        if (!_configured || _showAdvanced) ...[
          const SizedBox(height: 8),
          GlassInput(
            controller: _endpoint,
            label: '服务端点',
            hint: 'https://你的存储域名',
          ),
          const SizedBox(height: 12),
          GlassInput(controller: _bucket, label: '存储桶', hint: 'bucket 名称'),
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
              onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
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
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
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
                onPressed: _busy ? null : () => _save(enable: !_configured),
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

        // ---- 第三块：冲突（只有真出现时才占位置）----
        if (_conflictCount > 0) ...[
          const Divider(height: 32),
          const SettingsSectionTitle(
            title: '同步冲突',
            subtitle: '两边都改过同一行。默认保留本机内容，云端的也留了底。',
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('$_conflictCount 条记录保留了本机内容'),
          ),
        ],
      ],
    );
  }
}
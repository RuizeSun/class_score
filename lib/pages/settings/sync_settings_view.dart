import 'package:flutter/material.dart';

import '../../database/database_helper.dart';
import '../../services/sync/s3_client.dart';
import '../../services/sync/sync_config_store.dart';
import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_paths.dart';
import '../../services/sync/sync_repository.dart';
import '../../services/sync/sync_service.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_inputs.dart';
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
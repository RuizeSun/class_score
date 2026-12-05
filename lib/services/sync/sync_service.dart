import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import '../../database/database_helper.dart';
import '../backup_service.dart';
import '../heavy_compute.dart';
import 's3_client.dart';
import 'sync_config_store.dart';
import 'sync_models.dart';
import 'sync_paths.dart';
import 'sync_repository.dart';

/// 单批最多带多少事件。
///
/// 教师一节课的记分量远小于这个量级；限制的意义是把「首同步几万条历史」
/// 拆成很多小批，长时间上传也不会把一体机的内存和网络打满。
const int kMaxEventsPerBatch = 400;
const int kMaxBytesPerBatch = 512 * 1024;

/// 保留最近多少段 journal。
///
/// 留冗余是为了「离线很久的设备」：它下次上线若发现自己缺的那段已经清了，
/// 会被明确告知「需要从云端恢复」，而恢复前必先在本地留快照——不会丢数据，
/// 只是需要用户点一下。留 2000 段大概相当于几个月的日常使用量。
const int kKeepJournals = 2000;

/// 抢占 seq 撞车时的最大重试次数。
///
/// 两台设备在同一次同步里高频互相抢号才可能连续撞，正常最多一两次；
/// 没有上限会变成活锁，所以撞满就放弃这一轮（数据仍在本地变更日志里，
/// 两分钟后的定时同步会再来）。
const int kMaxSeqAttempts = 8;

/// 同步引擎。
///
/// 设计目标（按优先级）：
/// 1. **不丢数据**：云端内容落库前，本地必定已有一份在线快照；整批应用在
///    一个事务里，失败即整体回滚。
/// 2. **简单**：只有两个动作——把本机变更推上去（push）、把远端变更拉下来（pull）。
///    没有常驻连接、没有端口、没有服务端。
/// 3. **不打扰**：写路径只多一条 INSERT，网络全在后台；失败只记状态，不弹窗。
class SyncService extends ChangeNotifier {
  SyncService._();

  static final SyncService instance = SyncService._();

  SyncState _state = const SyncState();
  SyncState get state => _state;

  /// 当前正在跑的流程（同步 / 仅保留本机 / 合并 / 从云端恢复）占用的锁。
  ///
  /// 用一个**带名字**的锁而不是布尔量：这几件事互相排斥，但「仅保留云端」
  /// 本身就要调用「从云端恢复」——后者不能把自己挡在门外。拿不到锁时界面
  /// 要给出「正在同步中」的明确提示，而不是静默什么都不做。
  ///
  /// 之前的布尔量还有个洞：连点两次「合并」能同时开出两个 S3Client，
  /// 两条流程交错写指针与水位，epoch 与 seq 都可能被写成两边都不认的样子。
  String? _lockOwner;
  int _lockSeq = 0;

  String? _acquire([String? owner]) {
    if (_lockOwner != null) return null;
    final token = owner ?? "op-${_lockSeq++}";
    _lockOwner = token;
    return token;
  }

  void _release(String token) {
    if (_lockOwner == token) _lockOwner = null;
  }

  /// 是否有流程正在占用同步（界面据此禁用动作按钮）。
  bool get busy => _lockOwner != null;

  Timer? _debounce;
  Timer? _periodic;
  SyncConfig? _cachedConfig;

  /// 写后多久开始同步：让「记分 → 重载列表 → 重载统计」先跑完。
  static const Duration debounceDelay = Duration(seconds: 8);

  /// 定时同步间隔。
  static const Duration pollInterval = Duration(minutes: 2);

  void _emit(SyncState next) {
    _state = next;
    notifyListeners();
  }

  /// 测试专用：直接摆放一个状态（真机上没有任何调用点）。
  @visibleForTesting
  void debugSetState(SyncState next) => _emit(next);

  /// 报告一步的细分进度（只更新 message + progress，不动 phase）。
  ///
  /// 粒度刻意定在「一批 = 一次 HTTP 往返」，而不是每个事件：一批几百条、
  /// 上传本身要几百毫秒，按事件通知只会让状态栏每秒重建几十次，收益为零。
  ///
  /// [total] <= 0 表示这一步的规模事先不知道（例如生成快照），界面画不确定
  /// 进度条。**不要**为了「看起来有进度」而编一个假总量：那会在真实耗时不
  /// 均匀时让进度条走走停停，比没有进度更让人以为卡死。
  void _report(String label, int done, {int total = 0}) {
    _emit(
      _state.copyWith(
        phase: SyncPhase.syncing,
        message: label,
        progress: SyncProgress(label: label, done: done, total: total),
      ),
    );
  }

  // ---- 生命周期 ----

  /// 启动时调用一次（首帧之后，**不进启动关键路径**）。
  ///
  /// [runInitialSync] 为 false 时不在这里立刻等一次同步：设置页「保存并开启」
  /// 用它——那里要等的是「已经排上队」而不是「首同步的几万条传完」，
  /// 否则点完按钮界面会僵住一分多钟（进度条还画不出来，因为 await 堵在同一帧）。
  Future<void> init({bool runInitialSync = true}) async {
    _cachedConfig = await SyncConfigStore.instance.load();
    final enabled = await SyncConfigStore.instance.isEnabled();
    _setEnabled(enabled);
    _configured = _cachedConfig != null && _cachedConfig!.isComplete;
    notifyListeners();
    if (!enabled || _cachedConfig == null) {
      _emit(const SyncState());
      return;
    }
    // 自愈：同步开着但捕获关着（见 syncNow 里的同类说明）。这里更早一步，
    // 因为启动时这一次最容易被用户当成「同步正常」而长期无人发现。
    if (!await DatabaseHelper.instance.isSyncCaptureEnabled()) {
      debugPrint('同步：启动时发现变更捕获被关着，自动恢复');
      await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    }
    _emit(
      _state.copyWith(
        phase: SyncPhase.idle,
        message: '等待同步',
        lastAppliedSeq: await SyncRepository.instance.readInt(
          SyncRepository.kPulledSeq,
        ),
        lastPublishedSeq: await SyncRepository.instance.readInt(
          SyncRepository.kPushedSeq,
        ),
        pendingCount: await SyncRepository.instance.pendingCount(),
      ),
    );
    _periodic?.cancel();
    _periodic = Timer.periodic(pollInterval, (_) => unawaited(syncNow()));
    if (!runInitialSync) return;
    // 首帧之后等一下再跑：别和启动时的数据库初始化抢同一段时间。
    await Future<void>.delayed(const Duration(seconds: 5));
    await syncNow();
  }

  /// 远端数据合进本地后，通知界面把列表重读一遍。
  ///
  /// 用回调而不是直接依赖 Provider：sync 是服务层，不该反向依赖 UI 层；
  /// 由 main.dart 在启动时接一次，测试里不接也不会出问题。
  static void Function()? onRemoteDataApplied;

  /// 业务侧写完数据后调用：纯内存打点，不读库、不联网。
  void onLocalMutation() {
    if (_state.phase == SyncPhase.disabled) return;
    if (_cachedConfig == null) return;
    _debounce?.cancel();
    _debounce = Timer(debounceDelay, () => unawaited(syncNow()));
  }

  /// 退出前补一次（有上限，绝不拖住退出）。
  Future<void> flushForExit(Duration budget) async {
    _debounce?.cancel();
    _periodic?.cancel();
    if (_cachedConfig == null) return;
    try {
      await syncNow().timeout(budget);
    } catch (_) {
      // 退出路径上的失败一律忽略：数据还在本地，下次启动继续。
    }
  }

  Future<SyncConfig?> _config() async {
    return _cachedConfig ??= await SyncConfigStore.instance.load();
  }

  void invalidateConfig() => _cachedConfig = null;

  /// 状态栏上的同步图标用：同步**是否已开启**。
  ///
  /// 与 [state] 分开记录，是因为未开启时 state 是 disabled 且不带任何信息，
  /// 而图标需要区分「没开同步」（灰）和「开了在等」（正常色）。
  bool _enabled = false;
  bool get enabled => _enabled;

  void _setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();
  }

  /// 是否**已经配置过**（端点 / 桶 / 密钥齐全）。
  ///
  /// 状态栏的同步按钮只在配置好之后才出现——没配置时那里不该有一个点了也
  /// 没反应的按钮。配置好了但被关掉，图标才变成「可开启」的灰色态。
  bool _configured = false;
  bool get configured => _configured;

  /// 读一次「有没有配置 / 开没开」。极轻量（一次 settings 查询），
  /// 供状态栏在启动早期判断要不要显示图标；失败一律当作未配置。
  Future<void> primeStatus() async {
    try {
      final config = await SyncConfigStore.instance.load();
      _configured = config != null && config.isComplete;
      _enabled = await SyncConfigStore.instance.isEnabled();
      _cachedConfig = config;
    } catch (_) {
      _configured = false;
      _enabled = false;
    }
    notifyListeners();
  }

  /// 开启同步（状态栏面板里的「开启」）。
  ///
  /// 与设置页走同一条准备流程：先给既有数据补身份、再打开变更捕获，
  /// 最后才真正开始推送。补身份是纯新增操作，不动任何业务行。
  Future<void> enable() async {
    await DatabaseHelper.instance.backfillEntityUids();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    await SyncConfigStore.instance.setEnabled(true);
    _cachedConfig = null;
    _configured = true;
    _enabled = true;
    _periodic?.cancel();
    _periodic = Timer.periodic(pollInterval, (_) => unawaited(syncNow()));
    _emit(
      _state.copyWith(
        phase: SyncPhase.idle,
        message: '等待首次同步…',
        clearError: true,
        clearProgress: true,
      ),
    );
    unawaited(syncNow());
  }

  /// 关闭同步：连变更捕获一起关掉，业务写回到零额外开销。
  Future<void> disable() async {
    _debounce?.cancel();
    _periodic?.cancel();
    await SyncConfigStore.instance.setEnabled(false);
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    _enabled = false;
    _emit(const SyncState());
  }

  // ---- 主流程 ----

  /// 立即同步一次（界面按钮 / 定时器 / 写后防抖都走这里）。
  Future<void> syncNow() async {
    final config = await _config();
    final enabled = await SyncConfigStore.instance.isEnabled();
    _setEnabled(enabled);
    if (!enabled || config == null || !config.isComplete) {
      // 已经是 disabled 就不必再 notify：syncNow 会被定时器每 2 分钟叫一次，
      // 每次都发一遍通知会让监听者无谓重建。
      if (_state.phase != SyncPhase.disabled || _state.progress != null) {
        _emit(const SyncState());
      }
      return;
    }
    // 有别的流程（用户点了「合并」/「从云端恢复」）正在跑：绝不并发推进。
    // 但也不能静默返回——用户点了「立即同步」却什么都没发生是更难理解的。
    final token = _acquire();
    if (token == null) {
      debugPrint('同步：已有流程在进行，本次跳过');
      return;
    }
    // 自愈：同步是开的、变更捕获却是关的。
    //
    // 正常情况下这两者总是一起变（enable / disable），但进程在「回放远端
    // 事件前关掉捕获」那一刻被强杀，就会留下这个组合：界面显示同步正常，
    // 实际以后每一次记分都不再被记账、永远传不出去，**没有任何报错**。
    // 这是那种半年后才发现「另一台机器少了一学期的记录」的问题，
    // 所以每次同步前顺手校正一次（一次 settings 读 + 必要时一次写，代价可忽略）。
    if (!await DatabaseHelper.instance.isSyncCaptureEnabled()) {
      debugPrint('同步：变更捕获被关着但同步是开的，自动恢复');
      await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    }
    // 第一拍就给出一条「在做什么」：用户点完按钮立刻看到进度条动起来，
    // 而不是先愣几秒（读配置 / 取指针也是一次网络往返）。
    _emit(
      _state.copyWith(
        phase: SyncPhase.syncing,
        message: '正在连接云端…',
        progress: const SyncProgress(label: '正在连接云端…', done: 0, total: 0),
        clearError: true,
      ),
    );
    try {
      final client = S3Client(config);
      final paths = SyncPaths(config);
      try {
        await _pullAndPush(client, paths);
      } finally {
        // 一次同步用完就把连接池放掉，别在后台挂着空闲连接。
        client.close();
      }
      final pending = await SyncRepository.instance.pendingCount();
      await SyncRepository.instance.writeInt(
        SyncRepository.kLastSyncAt,
        DateTime.now().millisecondsSinceEpoch,
      );
      // **拉取可能停在 needsAttention**（首次接入三选一 / 云端被换过 /
      // 落后太多需要恢复）。这时候绝不能把状态改回 idle：
      // 以前这里无条件发 idle + decision.none，等于把「需要你选择」这件事
      // 整个抹掉——界面不再出现那三个按钮，用户看到「刚刚同步」，
      // 而数据实际上一条都没动，且永远不会再动。这是最糟的一类失败：
      // 不报错、不提示，只是"看着成功了"。
      if (_state.phase == SyncPhase.needsAttention) {
        _emit(_state.copyWith(clearProgress: true));
        return;
      }
      _emit(
        _state.copyWith(
          phase: SyncPhase.idle,
          message: '已同步',
          // 「有 N 条没能落库」必须说出口：不说的话用户只会发现名单里少了人，
          // 然后怀疑是同步把数据弄丢了。
          skippedCount: SyncRepository.instance.lastSkippedEvents,
          decision: SyncDecision.none,
          lastSyncAt: DateTime.now(),
          pendingCount: pending,
          clearError: true,
          clearProgress: true,
          lastAppliedSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPulledSeq,
          ),
          lastPublishedSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
          remoteSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
        ),
      );
    } catch (error) {
      _emit(
        _state.copyWith(
          phase: SyncPhase.error,
          lastError: _describe(error),
          clearProgress: true,
        ),
      );
      debugPrint('同步失败：$error');
    } finally {
      _release(token);
    }
  }

  /// 拉取 + 发布。抽出来是因为「立即同步」与「首次接入」都要用。
  Future<void> _pullAndPush(
    S3Client client,
    SyncPaths paths, {
    bool allowNewDevice = true,
    bool ignoreEpoch = false,
  }) async {
    await _pull(
      client,
      paths,
      allowNewDevice: allowNewDevice,
      ignoreEpoch: ignoreEpoch,
    );
    // 需要用户确认时不要继续往上写：先让用户决定用哪边的数据。
    if (_state.phase != SyncPhase.needsAttention) {
      await _push(client, paths);
    }
  }

  static String _describe(Object error) {
    if (error is S3Exception) return error.toString();
    if (error is SocketException) return '网络不可用（${error.message}）';
    return '$error';
  }

  // ---- 拉取 ----

  /// 拉取远端变更。
  ///
  /// [allowNewDevice] 为 false 时，即使本机「从没同步过 + 本地已有数据」也
  /// 照常拉取。首次接入向导里用户已经明确选了「用云端数据开始」，此时再拦
  /// 一次就等于永远同步不了。
  Future<void> _pull(
    S3Client client,
    SyncPaths paths, {
    bool ignoreEpoch = false,
    bool allowNewDevice = true,
  }) async {
    final pointer = await _readPointer(client, paths);
    // 云端还是空的：本机成为第一个发布者，push 会建快照。
    if (pointer == null) return;

    // ---- 世代判据：先于一切其它判断 ----
    //
    // 这一条**不能**放在水位判断之后。「云端内容被换掉了」和「我还落后」
    // 在 seq 上长得一模一样（seq 只增不减），只有 epoch 能区分。而两者的
    // 正确处置完全相反：落后要追，被换掉要停。判反了就是拿本机数据去覆盖
    // 别人刚整理好的库，或者反过来被别人覆盖，且不会报任何错。
    final localEpoch = await SyncRepository.instance.readString(
      SyncRepository.kBoundEpoch,
    );
    final remoteEpoch = pointer.epoch;
    // 只有「两边都非空且不相等」才算世代变化：老版本写出的指针没有这个
    // 字段（空串），本机也还什么都没记过，此时应当照常同步，并在下面把
    // 云端世代认下来。
    if (!ignoreEpoch &&
        localEpoch.isNotEmpty &&
        remoteEpoch.isNotEmpty &&
        localEpoch != remoteEpoch) {
      _emit(
        _state.copyWith(
          phase: SyncPhase.needsAttention,
          decision: SyncDecision.epochChanged,
          message: '云端的数据已经被换过（可能来自另一台设备的重新选择），'
              '本机与它不再对应同一份数据。请选择保留哪一端。',
          remoteSummary: await _describeRemote(client, paths, pointer),
          remoteSeq: pointer.seq,
          clearProgress: true,
        ),
      );
      return;
    }
    // 本机还没记过世代、云端有：认下来。老用户升级上来时走这条，
    // 不会被无端拦一次。
    if ((localEpoch.isEmpty || ignoreEpoch) && remoteEpoch.isNotEmpty) {
      await SyncRepository.instance.writeString(
        SyncRepository.kBoundEpoch,
        remoteEpoch,
      );
    }

    final applied = await SyncRepository.instance.readInt(
      SyncRepository.kPulledSeq,
    );

    // 「本机从没同步过」的判据要同时看两端水位：只要本机**发布**过东西，
    // 它就是这台空间的老成员，拉取是常规动作，不该每次都跳确认。
    // 只有「既没发过、也没收过、但本地已有数据」才是真的新设备首接入。
    final published = await SyncRepository.instance.readInt(
      SyncRepository.kPushedSeq,
    );
    if (allowNewDevice && applied == 0 && published == 0) {
      final localRows = await _localBusinessRowCount();
      if (localRows > 0) {
        _emit(
          _state.copyWith(
            phase: SyncPhase.needsAttention,
            decision: SyncDecision.firstJoin,
            message: '云端已有其他设备的数据，本机也有数据。请选择保留哪一端，'
                '或把两边合并。',
            remoteSummary: await _describeRemote(client, paths, pointer),
            remoteSeq: pointer.seq,
            clearProgress: true,
          ),
        );
        return;
      }
    }
    if (pointer.seq <= applied) return;

    // 落后太多（旧日志已被清理）时，逐段补齐不如直接从快照起步：
    // 既快，也不用担心缺失的那几段里有什么。
    // 只有「已经同步过、但落在快照之前」才算真落后。applied == 0 是全新设备，
    // 它从第 1 段开始补就行（日志还在），没必要逼用户做恢复。
    if (pointer.snapshotKey != null &&
        applied > 0 &&
        applied < pointer.snapshotSeq) {
      _emit(
        _state.copyWith(
          phase: SyncPhase.needsAttention,
          message: '本机落后较多，建议在「多端同步」里从云端恢复'
              '（恢复前会自动在本地留一份快照）。',
          remoteSeq: pointer.seq,
          clearProgress: true,
        ),
      );
      return;
    }

    // 按 seq 顺序取，遇到空洞立刻停：跳过空洞会让后面的外键全部悬空。
    final totalBatches = pointer.seq - applied;
    // 已处理段数由这里自己数，不拿 seq 反推——下面循环体里还有同名局部变量。
    var handled = 0;
    for (var seq = applied + 1; seq <= pointer.seq; seq++) {
      // 进度按「段」报：每段是一次 GET + 一个事务，正是用户等待的粒度。
      _report(
        '正在下载第 ${handled + 1}/$totalBatches 段…',
        handled,
        total: totalBatches,
      );
      final batch = await _readBatch(client, paths, seq);
      if (batch == null) {
        _emit(
          _state.copyWith(
            phase: SyncPhase.needsAttention,
            message: '云端缺少第 $seq 段数据（较旧的同步记录已被清理）。'
                '可在「多端同步」里从云端恢复。',
            clearProgress: true,
          ),
        );
        return;
      }
      final applied = await SyncRepository.instance.applyBatch(batch);
      await SyncRepository.instance.writeInt(SyncRepository.kPulledSeq, seq);
      if (applied > 0) {
        // 让界面把列表重读一遍，否则用户要切页才能看到别的机器记的分数。
        //
        // 但**不能每段都重载一次**：落后 50 段就是 50 次「全班列表 + 统计 +
        // 评分项」全量重载，每段之间只隔一次 HTTP，等于把刚重载完的结果立刻
        // 丢掉再重载一遍。这里改成节流：最后一段必定重载一次，中间最多每
        // [kReloadThrottle] 补一次，用户仍然能看见数据在长。
        _scheduleRemoteReload();
      }
      handled++;
      // 应用完一段就推一格：让用户看到「入库也在动」，而不是只有下载在动。
      _report(
        '已接收 $handled/$totalBatches 段（新数据 $applied 条）',
        handled,
        total: totalBatches,
      );
    }
    // 节流挂着的最后一次重载在这里补上：不然最后一段的数据要等用户切页。
    _flushRemoteReload();
  }

  static const Duration kRemoteReloadThrottle = Duration(seconds: 2);

  DateTime? _lastRemoteReloadAt;
  bool _remoteReloadPending = false;

  /// 拉取落库后的界面重载（节流 + 尾调用）。
  ///
  /// 节流期间的请求会被记下来，由定时器在节流窗口结束时补一次；同步结束
  /// 时 [_flushRemoteReload] 再兜一次，保证最后落库的那一批一定让界面看到。
  void _scheduleRemoteReload() {
    final callback = onRemoteDataApplied;
    if (callback == null) return;
    final now = DateTime.now();
    final last = _lastRemoteReloadAt;
    if (last == null || now.difference(last) >= kRemoteReloadThrottle) {
      _lastRemoteReloadAt = now;
      _remoteReloadPending = false;
      callback();
      return;
    }
    if (_remoteReloadPending) return;
    _remoteReloadPending = true;
    Timer(kRemoteReloadThrottle, () {
      if (!_remoteReloadPending) return;
      _remoteReloadPending = false;
      _lastRemoteReloadAt = DateTime.now();
      onRemoteDataApplied?.call();
    });
  }

  /// 同步收尾：把节流里挂着的最后一次重载补上。
  void _flushRemoteReload() {
    if (!_remoteReloadPending) return;
    _remoteReloadPending = false;
    _lastRemoteReloadAt = DateTime.now();
    onRemoteDataApplied?.call();
  }

  /// 云端现状摘要：摆在决策按钮旁边，让用户不是「闭眼选一个」。
  ///
  /// 只读几个对象就够（指针 + 快照清单），不下载整库：这一步发生在需要用户
  /// 停下来的时候，让他等半分钟再看到选项没有意义。
  Future<String> _describeRemote(
    S3Client client,
    SyncPaths paths,
    SyncPointer pointer,
  ) async {
    final parts = <String>[];
    try {
      final manifestBytes = pointer.snapshotKey == null
          ? null
          : await client.getObject(
              pointer.snapshotKey!.endsWith('.json')
                  ? pointer.snapshotKey!
                  : '${pointer.snapshotKey}.json',
            );
      if (manifestBytes != null) {
        final manifest = SnapshotManifest.fromJson(
          jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>,
        );
        if (manifest != null) {
          if (manifest.createdAt > 0) {
            parts.add('云端快照生成于 ${_formatTime(manifest.createdAt)}');
          }
          if (manifest.deviceId.isNotEmpty) {
            parts.add('来自设备 ${manifest.deviceId}');
          }
          if (manifest.appVersion.isNotEmpty) {
            parts.add('版本 ${manifest.appVersion}');
          }
        }
      }
      if (pointer.updatedAt > 0) {
        parts.add('最后更新 ${_formatTime(pointer.updatedAt)}');
      }
      if (pointer.epoch.isNotEmpty) {
        parts.add('数据世代 ${pointer.epoch.substring(0, pointer.epoch.length > 6 ? 6 : pointer.epoch.length)}');
      }
      parts.add('已发布 ${pointer.seq} 段变更');
    } catch (error) {
      debugPrint('读取云端摘要失败（不影响选择）：$error');
    }
    return parts.join(' · ');
  }

  static String _formatTime(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }

  /// 生成一个新的云端世代标识（换掉云端内容时用）。
  static String newEpoch() => _ulid();

  /// 本地有多少条业务数据（判断「新装 vs 已有数据」）。
  Future<int> _localBusinessRowCount() async {
    final db = await DatabaseHelper.instance.database;
    var total = 0;
    for (final table in ['groups', 'students', 'score_records']) {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      total += (rows.first['c'] as int?) ?? 0;
    }
    return total;
  }

  Future<SyncPointer?> _readPointer(S3Client client, SyncPaths paths) async {
    final bytes = await client.getObject(paths.metaKey);
    if (bytes == null) return null;
    try {
      return SyncPointer.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
    } catch (error) {
      throw S3Exception('云端状态文件损坏', detail: '$error');
    }
  }

  Future<SyncBatch?> _readBatch(
    S3Client client,
    SyncPaths paths,
    int seq,
  ) async {
    // 先看清单（提交标记）：清单不存在说明这一段没发布完，直接算空洞。
    // 数据在另一个文件里——两个文件分开正是为了让「清单」充当原子的提交点。
    final marker = await client.getObject(paths.journalKey(seq));
    if (marker == null) return null;
    final bytes = await client.getObject(paths.journalDataKey(seq));
    if (bytes == null) return null;
    final batch = SyncBatch.fromJson(
      jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
    );
    if (batch == null) {
      throw S3Exception('云端第 $seq 段数据格式不正确');
    }
    return batch;
  }

  // ---- 发布 ----

  Future<void> _push(S3Client client, SyncPaths paths) async {
    final repo = SyncRepository.instance;
    final device = await DatabaseHelper.instance.syncDeviceId();
    final pointer = await _readPointer(client, paths);
    final neverPublished = await repo.readInt(SyncRepository.kPushedSeq) == 0;

    // 首发布：先传完整快照，再传全量种子。
    // 首同步必须发【全量】而不是增量——本地可能已有好几个学期的数据，而它们
    // 从来没产生过变更日志（那时同步还没开），只发增量会让对端拿到空库。
    if (pointer == null && neverPublished) {
      // 空空间的第一位发布者顺手立一个世代。这里若留空，云端指针就永远
      // 没有 epoch，后面「云端被换过」的判据也就永远不成立。
      final epoch = newEpoch();
      await SyncRepository.instance.writeString(
        SyncRepository.kBoundEpoch,
        epoch,
      );
      // 先记住「看到哪儿了」，再开始读。上传动辄几十秒，这期间用户还在记分；
      // 若事后才取 maxLogId 去删日志，那段时间新产生的变更会被一起抹掉，
      // 对端就永远收不到——这是那种不会报错、只会「少了几条记录」的丢数据。
      final seedCutoff = await repo.maxLogId();
      // 顺序很重要：先推完全部数据，再拍快照。
      // 快照里的「覆盖到 seq=N」必须真的包含 1..N 的全部内容，否则拿快照
      // 起步的设备会缺一块数据，而它自己毫无察觉。
      //
      // 首同步最常见的「卡住观感」就出在这一步：几万行要逐行取 uid 并编码，
      // 期间没有任何网络请求。所以这里必须报一条「正在整理」的进度，
      // 否则用户看到的只是一个不动的转圈。
      await _publishEverything(client, paths, device, seedCutoff);
      return;
    }

    // 同理：待发事件的上界必须在**开始上传之前**取好（readPending 一并返回）。
    _report('正在检查本机改动…', 0);
    final pending = await repo.readPending();
    final cutoff = pending.cutoffId;
    if (pending.events.isNotEmpty) {
      final events = <SyncEvent>[];
      _report(
        '正在整理 ${pending.events.length} 条改动…',
        0,
      );
      for (final entry in pending.events) {
        final row = await DatabaseHelper.instance.rawRow(
          entry.table,
          entry.rowId,
        );
        if (entry.op == SyncOp.delete || row == null) {
          events.add(
            SyncEvent(
              table: entry.table,
              uid: entry.uid ?? '',
              op: SyncOp.delete,
            ),
          );
        } else {
          events.add(
            SyncEvent(
              table: entry.table,
              uid: entry.uid ?? '',
              op: entry.op,
              row: await repo.encodeRow(entry.table, row),
            ),
          );
        }
      }
      events.removeWhere((e) => e.uid.isEmpty);
      if (events.isNotEmpty) {
        await _publishBatches(client, paths, device, events);
      }
      // 只删「这次确实看过」的那一段（id <= cutoff）。上传期间新写入的行
      // id 更大，会留给下一轮，绝不会被误删。
      await repo.markPublished(
        cutoff,
        await repo.readInt(SyncRepository.kPushedSeq),
      );
      await _pruneJournal(client, paths);
    }
    await _writePointer(client, paths, device);
  }

  /// 首发布：整理全量种子 → 分批上传 → 拍快照 → 写指针。
  ///
  /// 抽出来是因为「首次接入」和「选择仅保留本机」走的是同一条路：都要求
  /// 把本机现有的一切完整地推上去，而不是发增量。
  Future<void> _publishEverything(
    S3Client client,
    SyncPaths paths,
    String device,
    int seedCutoff,
  ) async {
    _report('正在整理本机数据（首次同步会久一些）…', 0);
    final seed = await SyncRepository.instance.buildSeedEvents();
    if (seed.isNotEmpty) {
      await _publishBatches(client, paths, device, seed);
    }
    await SyncRepository.instance.markPublished(
      seedCutoff,
      await SyncRepository.instance.readInt(SyncRepository.kPushedSeq),
    );
    _report('正在生成整库快照…', 0);
    await _publishSnapshot(client, paths, device);
    await _writePointer(client, paths, device);
  }


  /// 清理已经没用的 journal：只留最近 [kKeepJournals] 段。
  ///
  /// 两个前提才敢删：① 最新快照的 seq 已经覆盖更早的一切；② 所有在线设备
  /// 都已同步到快照之后。第二条无法完全确认（离线设备可能落后），所以留
  /// 一段冗余——真落后的设备会先撞上「缺第 N 段」，再被引导去做「从云端恢复」，
  /// 那一步会先给它本地留快照，不会丢数据。
  Future<void> _pruneJournal(S3Client client, SyncPaths paths) async {
    try {
      final snapshotSeq = await SyncRepository.instance.readInt(
        SyncRepository.kSnapshotSeq,
      );
      final pushed = await SyncRepository.instance.readInt(
        SyncRepository.kPushedSeq,
      );
      // 快照必须已经覆盖到「够老」的位置，否则删了就没法还原。
      if (snapshotSeq == 0 || pushed - snapshotSeq < kKeepJournals) return;
      final cutoff = pushed - kKeepJournals;
      if (cutoff <= 0) return;
      final objects = await client.listObjects(paths.journalPrefix);
      for (final object in objects) {
        final seq = SyncPaths.seqOf(object.key);
        if (seq == null || seq >= cutoff) continue;
        await client.deleteObject(object.key);
      }
    } catch (error) {
      // 清理失败绝不能影响同步本身：多留几个文件而已。
      debugPrint('清理旧日志失败（不影响同步）：$error');
    }
  }

  /// 发布若干批事件。
  ///
  /// `@visibleForTesting`：seq 抢占重试这条分支只有在「云端已被别人写了一段」
  /// 时才走到，用本地假 S3 就能完整验证——不必等到真机上两台机器同时开同步。
  @visibleForTesting
  Future<void> publishBatchesForTest(
    S3Client client,
    SyncPaths paths,
    String device,
    List<SyncEvent> events,
  ) => _publishBatches(client, paths, device, events);

  Future<void> _publishBatches(
    S3Client client,
    SyncPaths paths,
    String device,
    List<SyncEvent> events,
  ) async {
    // 先切批再上传：切批是纯内存计算（毫秒级），但只有先知道总批数，才能
    // 上报「第 3/12 批」。不先切就只能报「已传 N 条」而不知道还差多少，
    // 用户依然分不清「在传」与「卡住」。
    final chunks = chunkSyncEvents(events);
    if (chunks.isEmpty) return;
    var seq = await _nextSeq(client, paths);
    final firstSeq = seq;
    // 计分口径只在第一批带：它跟着「这一轮第一次真正发出去的那批」走，
    // 抢占重试改了 seq 也不能丢。
    var settingsSent = false;
    for (var index = 0; index < chunks.length; index++) {
      _report(
        '正在上传第 ${index + 1}/${chunks.length} 批'
        '（${chunks[index].length} 条）',
        index,
        total: chunks.length,
      );
      // seq 被别人抢了就换下一个再试。上限只是保险丝：正常最多撞一两次，
      // 无限重试会在两个设备都在高频发布时变成活锁。
      var written = false;
      for (var attempt = 0; attempt < kMaxSeqAttempts; attempt++) {
        final batch = SyncBatch(
          seq: seq,
          sourceDevice: device,
          originTime: DateTime.now().millisecondsSinceEpoch,
          events: chunks[index],
          appVersion: await _appVersion(),
          dbVersion: 12,
          // 第一批随身带上计分口径：两台机器的初始分 / 小组算法必须一致，
          // 否则同一份记录会算出不同总分（用户会以为「同步把数据搞乱了」）。
          settings: settingsSent || seq != firstSeq
              ? const {}
              : await SyncRepository.instance.readSyncedSettings(),
        );
        written = await _writeBatch(client, paths, batch);
        if (written) break;
        debugPrint('同步：第 $seq 段已被其他设备占用，改用下一段重试');
        seq = await _nextSeq(client, paths);
      }
      if (!written) {
        // 连续撞满上限：不要谎报成功。抛出去让这一轮变成 error，
        // 下一次（2 分钟后）会从当前水位重新开始，数据本来也还在本地日志里。
        throw S3Exception(
          '云端第 $seq 段连续被占用，本次上传已中止，稍后会自动重试',
        );
      }
      settingsSent = true;
      await SyncRepository.instance.writeInt(SyncRepository.kPushedSeq, seq);
      seq++;
      _report(
        '已上传 ${index + 1}/${chunks.length} 批',
        index + 1,
        total: chunks.length,
      );
    }
  }

  /// 分配下一个 seq：读云端指针 + 本地水位，取大者 +1。
  Future<int> _nextSeq(S3Client client, SyncPaths paths) async {
    final pointer = await _readPointer(client, paths);
    final local = await SyncRepository.instance.readInt(
      SyncRepository.kPushedSeq,
    );
    final base = pointer?.seq ?? 0;
    return max(base, local) + 1;
  }

  /// 写一个批次：**先数据后清单**。
  ///
  /// 这个顺序是刻意的：崩在中间只会留下一个孤儿 .db，消费端看不到清单就
  /// 不会去读，绝不会出现「清单在、数据缺」的半应用状态。
  ///
  /// **两个文件都必须用「不存在才写」**（If-None-Match: *）。以前是直接 PUT，
  /// 后果很严重而且完全静默：
  /// - 两台机器同时从同一个 seq 开始发（比如都在同一时刻开了同步），后写的
  ///   那一方会把对方的数据对象整个覆盖掉；
  /// - 云端指针还停在旧 seq，对方那一批从此再也读不到，**没有任何报错**，
  ///   用户只会发现名单上少了几个人。
  /// 现在撞车会返回 false，由 [_publishBatches] 换下一个 seq 重试，双方数据
  /// 都在，只是各自多占一段编号。
  ///
  /// 返回 false = 这个 seq 被别人占了；data 已写入但清单未写时也会返回 false
  /// （那个孤儿的 .db 没人读，下一轮用新 seq 覆盖不到它，无害）。
  Future<bool> _writeBatch(
    S3Client client,
    SyncPaths paths,
    SyncBatch batch,
  ) async {
    final payload = Uint8List.fromList(
      utf8.encode(jsonEncode(batch.toJson())),
    );
    // 先别抢：如果这个 seq 的清单已经存在，说明有人发布过，直接认输换号。
    if (await client.exists(paths.journalKey(batch.seq))) return false;
    final dataOk = await client.putObject(
      paths.journalDataKey(batch.seq),
      payload,
      ifAbsent: true,
    );
    if (!dataOk) return false;
    final manifest = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'seq': batch.seq,
          'events': batch.events.length,
          'bytes': payload.length,
          'sourceDevice': batch.sourceDevice,
          'originTime': batch.originTime,
        }),
      ),
    );
    // 清单是提交点，必须也是「不存在才写」：两个设备可能都成功写了 .db
    // （不同 seq 的竞态窗口），只有清单的成功方算真正发布。
    return client.putObject(
      paths.journalKey(batch.seq),
      manifest,
      ifAbsent: true,
    );
  }

  Future<void> _writePointer(
    S3Client client,
    SyncPaths paths,
    String device,
  ) async {
    final existing = await _readPointer(client, paths);
    final pushed = await SyncRepository.instance.readInt(
      SyncRepository.kPushedSeq,
    );
    final pulled = await SyncRepository.instance.readInt(
      SyncRepository.kPulledSeq,
    );
    final snapshotSeq = await SyncRepository.instance.readInt(
      SyncRepository.kSnapshotSeq,
    );
    final pointer = SyncPointer(
      seq: max(max(pushed, pulled), existing?.seq ?? 0),
      snapshotKey: existing?.snapshotKey,
      snapshotSeq: max(existing?.snapshotSeq ?? 0, snapshotSeq),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      appVersion: await _appVersion(),
      epoch: (existing?.epoch ?? '').isNotEmpty
          ? existing!.epoch
          : await SyncRepository.instance.readString(
              SyncRepository.kBoundEpoch,
            ),
    );
    await client.putObject(
      paths.metaKey,
      Uint8List.fromList(utf8.encode(jsonEncode(pointer.toJson()))),
    );
  }

  // ---- 快照 ----

  /// 生成并上传一份整库快照。
  ///
  /// 用 VACUUM INTO（在线快照，不关库），复用备份服务的那套做法。
  Future<void> _publishSnapshot(
    S3Client client,
    SyncPaths paths,
    String device,
  ) async {
    final db = await DatabaseHelper.instance.database;
    final dir = Directory(
      p.join(DatabaseHelper.instance.dbDir, '..', 'sync_out'),
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    final ulid = _ulid();
    final local = p.join(dir.path, 'snapshot_$ulid.db');
    try {
      await db.execute('VACUUM INTO ?', [local]);
      final bytes = await File(local).readAsBytes();
      final hash = await HeavyCompute.fileSha256(local);
      // 快照覆盖到的水位 = 当前已落库的全部变更（含刚发布的种子）。
      final seq = await SyncRepository.instance.readInt(
        SyncRepository.kPushedSeq,
      );
      await client.putObject(
        paths.snapshotKey(device, ulid, manifest: false),
        bytes,
      );
      final manifest = SnapshotManifest(
        deviceId: device,
        seq: seq,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        dbBytes: bytes.length,
        sha256: hash,
        appVersion: await _appVersion(),
        dbVersion: 12,
      );
      await client.putObject(
        paths.snapshotKey(device, ulid),
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      await SyncRepository.instance.writeInt(
        SyncRepository.kSnapshotSeq,
        seq,
      );
      // 指针里记下这份快照：别的设备据此知道「可以跳过前面的增量」。
      final current = await _readPointer(client, paths);
      await client.putObject(
        paths.metaKey,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode(
              SyncPointer(
                seq: max(current?.seq ?? 0, seq),
                snapshotKey: paths.snapshotKey(device, ulid),
                snapshotSeq: seq,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
                appVersion: await _appVersion(),
                epoch: (current?.epoch ?? '').isNotEmpty
                    ? current!.epoch
                    : await SyncRepository.instance.readString(
                        SyncRepository.kBoundEpoch,
                      ),
              ).toJson(),
            ),
          ),
        ),
      );
    } finally {
      try {
        final file = File(local);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  // ---- 需要用户决定的三种处置 ----

  /// 用户选择「仅保留本机」：把云端整份换成本机这一份。
  ///
  /// 做法上是「开一个新世代」而不是「删掉云端再传」：
  /// - 云端 journal 不删，老设备若还留着旧指针也只会看到 epoch 变了、
  ///   停在提示上，不会被静默覆盖；
  /// - 新世代从「当前 seq + 1」继续编号，不归零，也就不会和旧对象撞键；
  /// - 本机 pulled_seq 直接置为当前指针的 seq，表示「旧世的日志我不追了」，
  ///   否则下次同步会把别人那套数据又拉回来。
  ///
  /// 全程不动本机业务数据，所以不需要先备份；但云端那份会被替换，属于
  /// 破坏性操作，UI 必须二次确认（见设置页）。
  Future<String?> keepLocal() async {
    final config = await _config();
    if (config == null) return '尚未配置同步';
    final token = _acquire();
    if (token == null) return '同步正在进行，请等这一轮结束再操作';
    final client = S3Client(config);
    final paths = SyncPaths(config);
    try {
      _emit(
        _state.copyWith(
          phase: SyncPhase.syncing,
          message: '正在以本机数据建立新的云端世代…',
          progress: const SyncProgress(label: '正在连接云端…', done: 0, total: 0),
          decision: SyncDecision.none,
          clearError: true,
        ),
      );
      final device = await DatabaseHelper.instance.syncDeviceId();
      final pointer = await _readPointer(client, paths);
      final epoch = newEpoch();

      // 先记下「旧日志到哪为止」，再把自己的全量推上去。
      final base = pointer?.seq ?? 0;
      await SyncRepository.instance.writeInt(SyncRepository.kPulledSeq, base);
      await SyncRepository.instance.writeInt(SyncRepository.kPushedSeq, base);
      await SyncRepository.instance.writeString(
        SyncRepository.kBoundEpoch,
        epoch,
      );
      // 云端指针先写上（带新 epoch），后面的批次才有一个「同一世代」的家。
      await client.putObject(
        paths.metaKey,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode(
              SyncPointer(
                seq: base,
                snapshotKey: null,
                snapshotSeq: 0,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
                appVersion: await _appVersion(),
                epoch: epoch,
              ).toJson(),
            ),
          ),
        ),
      );

      // 全量重播。seedCutoff 取当前日志上界：这之前的一切都已经包含在
      // 这次的全量里，之后再产生的改动照常按增量走。
      final seedCutoff = await SyncRepository.instance.maxLogId();
      await _publishEverything(client, paths, device, seedCutoff);

      final pending = await SyncRepository.instance.pendingCount();
      _emit(
        _state.copyWith(
          phase: SyncPhase.idle,
          message: '已用本机数据重建云端，其他设备下次同步时会再问你一次',
          lastSyncAt: DateTime.now(),
          pendingCount: pending,
          decision: SyncDecision.none,
          clearError: true,
          clearProgress: true,
          lastAppliedSeq: base,
          lastPublishedSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
          remoteSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
        ),
      );
      return null;
    } catch (error) {
      _emit(
        _state.copyWith(
          phase: SyncPhase.error,
          lastError: _describe(error),
          clearProgress: true,
        ),
      );
      return '建立新世代失败：${_describe(error)}';
    } finally {
      client.close();
      _release(token);
    }
  }

  /// 用户选择「仅保留云端」：用云端整份替换本机。
  ///
  /// 与 [restoreFromCloud] 的区别是这里会把本机旧库**存档**（discarded-*），
  /// 并且替换完成后关掉同步——用户既然放弃本机数据，就该先停下来，让人
  /// 确认结果无误再手动开启，而不是立刻接着双向同步。
  Future<String?> keepRemote() async {
    final error = await restoreFromCloud(archivePrevious: true);
    if (error != null) return error;
    await disable();
    return null;
  }

  /// 用户选择「合并」：两边数据都留下，按 uid 对齐，冲突留痕。
  ///
  /// 只是跳过「新设备」拦截走正常的一拉一推。真正棘手的是唯一索引：
  /// 学号撞车由 [SyncRepository.applyBatch] 的改号补救处理，日期类的
  /// 冲突会留痕给用户看。
  Future<String?> mergeRemote() async {
    final config = await _config();
    if (config == null) return '尚未配置同步';
    final token = _acquire();
    if (token == null) return '同步正在进行，请等这一轮结束再操作';
    final client = S3Client(config);
    final paths = SyncPaths(config);
    try {
      _emit(
        _state.copyWith(
          phase: SyncPhase.syncing,
          message: '正在把两端数据合并…',
          progress: const SyncProgress(label: '正在连接云端…', done: 0, total: 0),
          decision: SyncDecision.none,
          clearError: true,
        ),
      );
      // ignoreEpoch：用户已经明确选了「合并」，世代不同不再是拦路理由，
      // 这里反而要认下云端的世代（push 时原样带回去）。
      await _pull(client, paths, allowNewDevice: false, ignoreEpoch: true);
      if (_state.phase == SyncPhase.needsAttention) {
        // 合并过程中又冒出需要用户决定的事（例如拉取途中发现云端换了世代）。
        // 保持 needsAttention，让界面继续摆按钮，别把提示盖掉。
        _emit(_state.copyWith(clearProgress: true));
        return '需要你确认后才能继续合并，请看设置页的提示';
      }
      await _push(client, paths);
      // 合并跑完后必须收尾到 idle：以前这里只 notifyListeners()，
      // 状态还停在 _push 里最后一条「已上传 N/N 批」的 syncing 上，
      // 界面会一直显示「同步中…」，按钮永远是灰的。
      _emit(
        _state.copyWith(
          phase: SyncPhase.idle,
          message: '已合并两端数据',
          lastSyncAt: DateTime.now(),
          pendingCount: await SyncRepository.instance.pendingCount(),
          skippedCount: SyncRepository.instance.lastSkippedEvents,
          decision: SyncDecision.none,
          clearError: true,
          clearProgress: true,
          lastAppliedSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPulledSeq,
          ),
          lastPublishedSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
          remoteSeq: await SyncRepository.instance.readInt(
            SyncRepository.kPushedSeq,
          ),
        ),
      );
      return null;
    } catch (error) {
      _emit(
        _state.copyWith(
          phase: SyncPhase.error,
          lastError: _describe(error),
          clearProgress: true,
        ),
      );
      return '合并失败：${_describe(error)}';
    } finally {
      client.close();
      _release(token);
    }
  }

  /// 「用云端数据开始」：用户首次接入时显式选择。
  ///
  /// 两种情况分开处理，都不会丢本地数据：
  /// - 云端有快照且本机落后很多 → 先在本机留快照，再用云端快照替换；
  /// - 云端没快照（对方也刚起步）→ 直接拉增量，本机多出来的行保持不动。
  Future<String?> adoptRemote() async {
    final config = await _config();
    if (config == null) return '尚未配置同步';
    final token = _acquire();
    if (token == null) return '同步正在进行，请等这一轮结束再操作';
    final client = S3Client(config);
    final paths = SyncPaths(config);
    try {
      final pointer = await _readPointer(client, paths);
      if (pointer == null) {
        // 云端还是空的：没有可采纳的东西，走一次普通同步即可。
        return null;
      }

      final applied = await SyncRepository.instance.readInt(
        SyncRepository.kPulledSeq,
      );
      final shouldRestore =
          pointer.snapshotKey != null && pointer.snapshotSeq > applied;
      if (shouldRestore) {
        // 把锁令牌交给 restoreFromCloud，否则它会以为自己被别的流程挡住。
        final error = await restoreFromCloud(
          snapshotKey: pointer.snapshotKey,
          heldLock: token,
        );
        if (error != null) return error;
      } else {
        // 没有可用快照：照常拉增量，但跳过「新设备」的拦截。
        await _pullAndPush(
          client,
          paths,
          allowNewDevice: false,
          ignoreEpoch: true,
        );
      }
    } catch (error) {
      return '用云端数据开始失败：${_describe(error)}';
    } finally {
      client.close();
      _release(token);
    }
    // 锁必须**先放掉**再叫 syncNow：它自己也要拿这把锁。
    await syncNow();
    return null;
  }

  /// 从云端快照恢复（**只在用户显式点击时**走到）。
  ///
  /// 顺序即安全：下载 → 完整性校验 → 本地先留快照 → 关库替换 → 重开。
  /// 任何一步失败都保持原库可用（BackupService.restoreBackup 内部已实现回滚）。
  Future<String?> restoreFromCloud({
    String? snapshotKey,
    bool archivePrevious = false,
    String? heldLock,
  }) async {
    final config = await _config();
    if (config == null) return '尚未配置同步';
    // heldLock：由 adoptRemote / keepRemote 这类「已经在锁里」的流程传入，
    // 避免自己把自己挡在门外；独立调用时才自己抢锁。
    final owned = heldLock == null;
    final token = heldLock ?? _acquire();
    if (token == null) return '同步正在进行，请等这一轮结束再操作';
    final client = S3Client(config);
    String? result;
    try {
      result = await _restoreFromCloudInner(
        client,
        SyncPaths(config),
        snapshotKey: snapshotKey,
        archivePrevious: archivePrevious,
      );
      return result;
    } finally {
      client.close();
      if (owned) _release(token);
      // 无论成败都要把进度条收掉：失败路径以前只回一个字符串，
      // 界面会永远停在「正在下载云端快照…」那一格。
      if (_state.phase == SyncPhase.syncing) {
        _emit(
          _state.copyWith(
            phase: result == null ? SyncPhase.idle : SyncPhase.error,
            message: result == null ? '已用云端数据恢复' : _state.message,
            lastError: result,
            clearProgress: true,
            lastSyncAt: result == null ? DateTime.now() : null,
          ),
        );
      }
    }
  }

  Future<String?> _restoreFromCloudInner(
    S3Client client,
    SyncPaths paths, {
    String? snapshotKey,
    bool archivePrevious = false,
  }) async {
    final pointer = await _readPointer(client, paths);
    final key = snapshotKey ?? pointer?.snapshotKey;
    if (key == null) return '云端还没有可用的快照';

    final dir = Directory(
      p.join(DatabaseHelper.instance.dbDir, '..', 'sync_out'),
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    final target = p.join(dir.path, 'restore_${_ulid()}.db');
    try {
      // 指针里存的是**清单**（.json）；库文件是同一路径的 .db。
      // 一开始把清单当库去下载，结果 sha 永远对不上——这类错位不会报错，
      // 只表现为「恢复总是失败」，所以这里显式拆成两个 key。
      final base = key.endsWith('.json')
          ? key.substring(0, key.length - '.json'.length)
          : key;
      final manifestKey = '$base.json';
      final dbKey = '$base.db';

      // 下载 + 校验这几十秒完全没有反馈的话，界面只会停在上一格上，
      // 用户分不清「在下载」和「已经死了」。这里报一条不确定进度。
      _emit(
        _state.copyWith(
          phase: SyncPhase.syncing,
          message: '正在下载云端快照…',
          progress: const SyncProgress(label: '正在下载云端快照…', done: 0, total: 0),
          clearError: true,
        ),
      );
      final ok = await client.downloadTo(dbKey, File(target));
      if (!ok) return '云端快照不存在，可能已被清理';
      _emit(
        _state.copyWith(
          message: '正在校验云端快照…',
          progress: const SyncProgress(label: '正在校验云端快照…', done: 0, total: 0),
        ),
      );

      // 按清单核对 sha256：下载被截断 / 传错对象都在这一步发现，
      // 而不是等到「恢复成一个坏库」才暴露。
      final manifestBytes = await client.getObject(manifestKey);
      if (manifestBytes == null) return '云端快照缺少校验清单，已放弃恢复';
      final manifest = SnapshotManifest.fromJson(
        jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>,
      );
      if (manifest == null || manifest.sha256.isEmpty) {
        return '云端快照清单不完整，已放弃恢复';
      }
      final actual = await HeavyCompute.fileSha256(target);
      if (actual != manifest.sha256) {
        return '云端快照校验不一致（可能下载不完整），已放弃恢复';
      }

      // restoreBackup 内部会：校验 integrity_check → 本地留档 → 关库替换 → 重开，
      // 失败自动回滚。这正是「不丢数据」要的顺序，不要在别处重写一遍。
      // 这一段是本机纯 IO（整库复制 + integrity_check），没有任何网络活动，
      // 同样是「看起来卡住」的高发点，必须单独报一条。
      _emit(
        _state.copyWith(
          message: '正在替换本机数据库（会先留一份存档）…',
          progress: const SyncProgress(
            label: '正在替换本机数据库（会先留一份存档）…',
            done: 0,
            total: 0,
          ),
        ),
      );
      final restored = await BackupService.instance.restoreBackup(
        target,
        archivePrevious: archivePrevious,
      );
      if (!restored) return '云端快照无法打开或完整性检查未通过，已回滚到原数据';
      final seq = pointer?.snapshotSeq ?? 0;
      await SyncRepository.instance.writeInt(SyncRepository.kPulledSeq, seq);
      await SyncRepository.instance.writeInt(SyncRepository.kSnapshotSeq, seq);
      // 认下云端世代：刚把本机换成了云端这份，再拿旧 epoch 去比就会误判成
      // 「世代变了」，把用户刚做完的选择又问一遍。
      if (pointer != null && pointer.epoch.isNotEmpty) {
        await SyncRepository.instance.writeString(
          SyncRepository.kBoundEpoch,
          pointer.epoch,
        );
      }
      await DatabaseHelper.instance.reloadAll();
      // 整库换了，界面上的列表还是旧库那份：不通知就等于要用户切页才刷新。
      onRemoteDataApplied?.call();
      return null;
    } catch (error) {
      return '恢复失败：$error';
    } finally {
      try {
        final file = File(target);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<String> _appVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return '';
    }
  }

  static String _ulid() {
    final rand = Random();
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final tail = List.generate(
      6,
      (_) => rand.nextInt(36).toRadixString(36),
    ).join();
    return '$stamp$tail';
  }
}

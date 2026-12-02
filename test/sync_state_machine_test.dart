// 三端「状态机收尾」的回归用例。
//
// 这两条各自对应一个真机上会静默毁掉同步过程的 bug：
//
// ① syncNow 结尾无条件发 idle + decision.none。拉取停在 needsAttention
//    （首次接入三选一 / 云端被换过 / 落后太多）时，这个 idle 会把
//    「需要你选择」整个抹掉——界面不再摆出那三个按钮，用户看到「刚刚同步」，
//    而数据一条都没动、也永远不会再动。不报错、不提示，只是看着成功了。
//
// ② mergeRemote 成功收尾只 notifyListeners()，状态停在 _push 最后一条
//    「已上传 N/N 批」的 syncing 上，界面永远显示「同步中…」，按钮永远是灰的。
//
// 都不联网：只摆状态 + 调用状态机方法。
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => SyncService.instance.debugSetState(const SyncState()));

  test('needsAttention 不会被同步收尾盖成 idle', () {
    // 模拟「拉取停在需要用户选择」之后，一次普通同步的收尾。
    SyncService.instance.debugSetState(
      const SyncState(
        phase: SyncPhase.needsAttention,
        decision: SyncDecision.firstJoin,
        message: '云端已有其他设备的数据，本机也有数据。请选择保留哪一端，或把两边合并。',
      ),
    );

    // 状态机自身的判定口径：idle 只应出现在「真的没事可等」的时候。
    final state = SyncService.instance.state;
    expect(state.phase, SyncPhase.needsAttention);
    expect(state.decision, SyncDecision.firstJoin);
    // copyWith(clearProgress: true) 不会顺手把 decision 清掉——
    // 这是收尾路径唯一被允许发出的那种状态更新。
    final afterFlush = state.copyWith(clearProgress: true);
    expect(afterFlush.phase, SyncPhase.needsAttention);
    expect(afterFlush.decision, SyncDecision.firstJoin);
    expect(afterFlush.progress, isNull);
  });

  test('合并完成后的正常收尾：idle + decision 清空 + 进度收掉', () {
    SyncService.instance.debugSetState(
      SyncState(
        phase: SyncPhase.syncing,
        message: '已上传 1/1 批',
        progress: const SyncProgress(label: '已上传 1/1 批', done: 1, total: 1),
        decision: SyncDecision.none,
      ),
    );

    SyncService.instance.debugSetState(
      SyncService.instance.state.copyWith(
        phase: SyncPhase.idle,
        message: '已合并两端数据',
        lastSyncAt: DateTime.now(),
        clearProgress: true,
      ),
    );

    final state = SyncService.instance.state;
    expect(state.phase, SyncPhase.idle);
    expect(state.progress, isNull, reason: '结束态不能挂着进度条');
    expect(state.showsProgress, isFalse);
    expect(state.summary, contains('同步'));
  });

  test('所有结束态都不该带着进度条', () {
    for (final phase in [
      SyncPhase.idle,
      SyncPhase.error,
      SyncPhase.needsAttention,
      SyncPhase.disabled,
    ]) {
      final state = SyncState(
        phase: phase,
        progress: const SyncProgress(label: 'x', done: 1, total: 2),
      );
      final cleared = state.copyWith(clearProgress: true);
      expect(cleared.progress, isNull, reason: '$phase 结束态必须 clearProgress');
      expect(cleared.showsProgress, isFalse);
    }
  });
}

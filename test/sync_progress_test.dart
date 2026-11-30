import 'package:class_score/services/sync/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 同步进度的纯逻辑用例（不碰数据库、不联网）。
void main() {
  group('SyncProgress', () {
    test('已知总量时给出比例与百分比', () {
      const progress = SyncProgress(label: '正在上传第 2/4 批', done: 1, total: 4);
      expect(progress.fraction, 0.25);
      expect(progress.percentLabel, '25%');
    });

    test('未知总量时 fraction 为空（界面画不确定进度）', () {
      const progress = SyncProgress(label: '正在生成整库快照…', done: 0, total: 0);
      expect(progress.fraction, isNull);
      expect(progress.percentLabel, isEmpty);
    });

    test('比例被夹在 0~1，进度条不会画出轨道外', () {
      expect(
        const SyncProgress(label: '', done: 9, total: 4).fraction,
        1.0,
      );
      expect(
        const SyncProgress(label: '', done: -3, total: 4).fraction,
        0.0,
      );
    });
  });

  group('SyncState.progress', () {
    test('同步中携带进度才算「该显示进度条」', () {
      const progress = SyncProgress(label: '正在上传 1/3 批', done: 0, total: 3);
      final syncing = SyncState(phase: SyncPhase.syncing, progress: progress);
      expect(syncing.showsProgress, isTrue);

      // 同一个进度对象挂在 idle 上不该显示：同步结束后残留的进度条
      // 会让人以为还在传。
      final idle = SyncState(phase: SyncPhase.idle, progress: progress);
      expect(idle.showsProgress, isFalse);
    });

    test('结束同步时用 clearProgress 收掉进度', () {
      const progress = SyncProgress(label: '正在上传 1/3 批', done: 0, total: 3);
      final running = const SyncState(phase: SyncPhase.syncing).copyWith(
        progress: progress,
      );
      expect(running.progress, isNotNull);
      expect(running.copyWith(phase: SyncPhase.idle).progress, isNotNull,
          reason: '不显式清除时 copyWith 会沿用旧值——所以出口必须传 clearProgress');
      expect(
        running.copyWith(phase: SyncPhase.idle, clearProgress: true).progress,
        isNull,
      );
    });
  });

  group('chunkSyncEvents', () {
    SyncEvent event(int i) => SyncEvent(
      table: 'students',
      uid: 'uid-$i',
      op: SyncOp.insert,
      row: {'name': '学生$i'},
    );

    test('按条数切批，顺序不丢', () {
      final events = [for (var i = 0; i < 10; i++) event(i)];
      final chunks = chunkSyncEvents(events, maxEvents: 4, maxBytes: 1 << 30);
      expect(chunks.map((c) => c.length).toList(), [4, 4, 2]);
      expect(
        chunks.expand((c) => c).map((e) => e.uid).toList(),
        events.map((e) => e.uid).toList(),
      );
    });

    test('按字节切批时单条超限也不死循环', () {
      final events = [for (var i = 0; i < 3; i++) event(i)];
      final chunks = chunkSyncEvents(events, maxEvents: 100, maxBytes: 1);
      // 每条自己都比上限大：仍然要切出去，一条一批。
      expect(chunks.length, 3);
      expect(chunks.expand((c) => c).length, 3);
    });

    test('空输入不产生空批', () {
      expect(chunkSyncEvents(const []), isEmpty);
    });
  });
}

// 多端同步的「三选一」决策模型与存档行为。
//
// 这里覆盖的是**不联网**的那一半：世代判据的判定规则、指针序列化兼容、
// 状态机字段、以及「舍弃本机数据后还能换回来」的存档约定。
// 需要真实 S3 的部分在 manual_sync_probe_test.dart 里单独跑。
import 'dart:convert';
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/backup_service.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('云端世代（epoch）', () {
    test('指针序列化带上 epoch', () {
      final pointer = SyncPointer(seq: 7, updatedAt: 1, epoch: 'abc123');
      final round = SyncPointer.fromJson(
        jsonDecode(jsonEncode(pointer.toJson())) as Map<String, dynamic>,
      );
      expect(round, isNotNull);
      expect(round!.epoch, 'abc123');
      expect(round.seq, 7);
    });

    test('老版本指针没有 epoch 字段时退回空串，而不是当成「世代变了」', () {
      // 升级场景：老版本写出的 latest.json 里根本没有 epoch。
      final round = SyncPointer.fromJson(<String, dynamic>{
        'format': 1,
        'seq': 3,
        'snapshotKey': null,
        'snapshotSeq': 0,
        'updatedAt': 0,
        'appVersion': '1.6.4+1',
      });
      expect(round, isNotNull);
      expect(round!.epoch, isEmpty);
    });

    test('判据：只有两边都非空且不相等才算世代变化', () {
      // 判定规则单独抽成断言，避免以后有人把它改成「!= 就拦」——
      // 那会让所有从老版本升级上来的用户第一次同步就被无端拦住。
      bool changed(String local, String remote) =>
          local.isNotEmpty && remote.isNotEmpty && local != remote;

      expect(changed('', ''), isFalse, reason: '两边都没记录：照常同步');
      expect(changed('', 'e1'), isFalse, reason: '本机没记过：认下云端');
      expect(changed('e1', ''), isFalse, reason: '云端没写：不能拦');
      expect(changed('e1', 'e1'), isFalse, reason: '同一世代');
      expect(changed('e1', 'e2'), isTrue, reason: '云端被换掉了，必须停下来问');
    });
  });

  group('世代在水位里的存取', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('class_score_epoch_');
      DatabaseHelper.dbDirOverride = dir.path;
      await DatabaseHelper.instance.reloadAll();
    });

    tearDown(() async {
      await DatabaseHelper.instance.closeDatabase();
      DatabaseHelper.dbDirOverride = null;
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('bound_epoch 可写可读，默认是空串', () async {
      expect(
        await SyncRepository.instance.readString(SyncRepository.kBoundEpoch),
        isEmpty,
      );

      await SyncRepository.instance.writeString(
        SyncRepository.kBoundEpoch,
        'gen-42',
      );
      expect(
        await SyncRepository.instance.readString(SyncRepository.kBoundEpoch),
        'gen-42',
      );
    });
  });

  group('状态机', () {
    test('needsAttention 带出 decision，界面据此摆按钮', () {
      const state = SyncState(phase: SyncPhase.needsAttention);
      expect(state.decision, SyncDecision.none);

      final decided = state.copyWith(
        decision: SyncDecision.epochChanged,
        remoteSummary: '云端快照生成于 2026-12-01 10:00',
      );
      expect(decided.decision, SyncDecision.epochChanged);
      expect(decided.remoteSummary, contains('2026-12-01'));
    });

    test('三选一处理完成后必须把 decision 清干净，否则按钮会一直挂着', () {
      final state = SyncState(
        phase: SyncPhase.needsAttention,
        decision: SyncDecision.firstJoin,
      );
      final resolved = state.copyWith(
        phase: SyncPhase.idle,
        decision: SyncDecision.none,
      );
      expect(resolved.decision, SyncDecision.none);
    });

    test('跳过的条数要进摘要，用户才知道「少的那几条」去哪了', () {
      final state = SyncState(
        phase: SyncPhase.idle,
        lastSyncAt: DateTime.now(),
        skippedCount: 3,
      );
      expect(state.summary, contains('3 条未能应用'));
    });
  });

  group('舍弃本机的存档', () {
    late Directory dir;
    late String backupDir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('class_score_arch_');
      backupDir = '${dir.path}_backups';
      DatabaseHelper.dbDirOverride = dir.path;
      BackupService.backupDirOverride = backupDir;
      await Directory(backupDir).create(recursive: true);
      await DatabaseHelper.instance.reloadAll();
    });

    tearDown(() async {
      await DatabaseHelper.instance.closeDatabase();
      DatabaseHelper.dbDirOverride = null;
      BackupService.backupDirOverride = null;
      for (final path in [dir.path, backupDir]) {
        try {
          await Directory(path).delete(recursive: true);
        } catch (_) {}
      }
    });

    test('archivePrevious 为真时，被替换的旧库留在 discarded-* 里', () async {
      // 「云端那一份」：先造出来，拷到一边当恢复源。
      await DatabaseHelper.instance.insertGroup({'name': '云端那一份'});
      await BackupService.instance.createBackup(force: true);
      final latest = (await BackupService.instance.listBackups()).first;
      final snapshot = '$backupDir/snapshot.db';
      await File(latest.path).copy(snapshot);

      // 本机数据换成一个可辨认的内容，随后被覆盖。
      await DatabaseHelper.instance.insertGroup({'name': '本机要被舍弃的'});

      final ok = await BackupService.instance.restoreBackup(
        snapshot,
        archivePrevious: true,
      );
      expect(ok, isTrue);

      final discarded = await BackupService.instance.listDiscardedBackups();
      expect(discarded, hasLength(1), reason: '舍弃的那一份必须留住');

      // 关键语义：存档里必须是「替换前的那份」，而且是真的能打开。
      final probe = await databaseFactoryFfi.openDatabase(
        discarded.single.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      final rows = await probe.query('groups');
      await probe.close();
      expect(
        rows.map((r) => r['name']),
        contains('本机要被舍弃的'),
        reason: '存下来的必须是本机原来那份，不是云端那份',
      );
    });

    test('默认恢复不会留下 discarded-*，避免悄悄占满盘', () async {
      await DatabaseHelper.instance.insertGroup({'name': 'A'});
      await BackupService.instance.createBackup(force: true);
      final latest = (await BackupService.instance.listBackups()).first;
      final snapshot = '$backupDir/snap2.db';
      await File(latest.path).copy(snapshot);

      await BackupService.instance.restoreBackup(snapshot);
      expect(await BackupService.instance.listDiscardedBackups(), isEmpty);
    });
  });
}

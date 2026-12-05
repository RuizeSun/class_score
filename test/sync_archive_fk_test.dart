// 回归：回收站 / 修改历史的外键必须能跨设备翻译（2026-12-04 云端实测发现）。
//
// 两个真实缺陷：
//  ① score_record_archives.target_id 没翻译成 uid 就上传（只翻了 record_id），
//     对端按本机行号去挂学生 → 轻则查无此人，重则把 A 的扣分挂到 B 名下，
//     而 restoreArchivedRecord 正是拿这个 target_id 写回 score_records。
//  ② record_uid 全为 null：归档/写日志引用的评分记录已被删除，删除触发器
//     立刻抹掉 sync_entity_index 里的映射，等发布时再按行号翻只剩 null。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('class_score_archive_fk_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  var nextNumber = 1;

  Future<int> addGroup(String name) =>
      DatabaseHelper.instance.insertGroup({'name': name});

  Future<int> addStudent(String name, int groupId) =>
      DatabaseHelper.instance.insertStudent({
        'name': name,
        'student_number': '${nextNumber++}',
        'group_id': groupId,
        'include_in_group_total': 1,
      });

  Future<int> addRecord(int studentId, {String reason = '测试'}) async {
    final ids = await DatabaseHelper.instance.insertScoreRecordsReturningIds([
      {
        'target_type': 'student',
        'target_id': studentId,
        'score': -1.0,
        'reason': reason,
        'create_time': '2026-12-04T10:00:00.000',
        'period': 1,
        'is_quick': 0,
      },
    ]);
    return ids.first;
  }

  group('归档时把 uid 留在自己这一行上', () {
    test('删除评分记录进回收站：record_uid / target_uid 都在，不再是 null', () async {
      final g = await addGroup('一班');
      final s = await addStudent('张三', g);
      final recordId = await addRecord(s, reason: '家校3');

      final recordUid = await DatabaseHelper.instance.entityUidOf(
        'score_records',
        recordId,
      );
      final studentUid = await DatabaseHelper.instance.entityUidOf(
        'students',
        s,
      );
      expect(recordUid, isNotNull);
      expect(studentUid, isNotNull);

      await DatabaseHelper.instance.archiveScoreRecords(
        [recordId],
        '2026-12-04T12:00:00.000',
      );

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('score_record_archives');
      expect(rows, hasLength(1));
      expect(rows.first['record_uid'], recordUid,
          reason: '被引用的记录已删，映射已被触发器抹掉，uid 必须事先留在行上');
      expect(rows.first['target_uid'], studentUid);
    });

    test('删学生连记录归档：回收站行同样带着 uid', () async {
      final g = await addGroup('一班');
      final s = await addStudent('李四', g);
      final recordId = await addRecord(s);
      final recordUid = await DatabaseHelper.instance.entityUidOf(
        'score_records',
        recordId,
      );

      await DatabaseHelper.instance.deleteStudent(s);

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('score_record_archives');
      expect(rows, hasLength(1));
      expect(rows.first['record_uid'], recordUid);
      expect(rows.first['target_uid'], isNotNull);
    });

    test('修改历史也带上 record_uid', () async {
      final g = await addGroup('一班');
      final s = await addStudent('王五', g);
      final recordId = await addRecord(s);
      final recordUid = await DatabaseHelper.instance.entityUidOf(
        'score_records',
        recordId,
      );

      await DatabaseHelper.instance.archiveScoreRecords(
        [recordId],
        '2026-12-04T12:00:00.000',
      );

      final db = await DatabaseHelper.instance.database;
      final logs = await db.query('score_record_logs');
      expect(logs, isNotEmpty);
      for (final log in logs) {
        expect(log['record_uid'], recordUid,
            reason: '日志引用的是已删记录，不留 uid 就永远翻不回来');
      }
    });
  });

  group('发布时外键翻译', () {
    test('回收站记录的 target_id 不再原样上传', () async {
      final g = await addGroup('一班');
      final s = await addStudent('赵六', g);
      final recordId = await addRecord(s);
      final studentUid = await DatabaseHelper.instance.entityUidOf(
        'students',
        s,
      );
      await DatabaseHelper.instance.archiveScoreRecords(
        [recordId],
        '2026-12-04T12:00:00.000',
      );

      final db = await DatabaseHelper.instance.database;
      final row = (await db.query('score_record_archives')).first;
      final encoded = await SyncRepository.instance.encodeRow(
        'score_record_archives',
        Map<String, Object?>.from(row),
      );

      expect(encoded.containsKey('target_id'), isFalse,
          reason: '本机行号不能跨设备传');
      expect(encoded['target_uid'], studentUid);
      expect(encoded.containsKey('record_id'), isFalse);
      expect(encoded['record_uid'], isNotNull);
    });

    test('行上已有 uid 时优先用它（被引用行已删也能翻出来）', () async {
      final db = await DatabaseHelper.instance.database;
      // 直接造一行：引用的记录本机根本不存在，映射也无从查起。
      await db.insert('score_record_archives', {
        'record_id': 99999,
        'record_uid': 'uid-carried-on-row',
        'target_type': 'student',
        'target_id': 99998,
        'target_uid': 'uid-student-carried',
        'score': -1.0,
        'reason': '历史孤儿',
        'create_time': '2026-12-04T10:00:00.000',
        'period': 1,
        'is_quick': 0,
        'deleted_at': '2026-12-04T12:00:00.000',
      });
      final row = (await db.query('score_record_archives')).first;
      final encoded = await SyncRepository.instance.encodeRow(
        'score_record_archives',
        Map<String, Object?>.from(row),
      );
      expect(encoded['record_uid'], 'uid-carried-on-row');
      expect(encoded['target_uid'], 'uid-student-carried');
    });
  });

  group('对端回放', () {
    test('远端回收站记录按 uid 挂到正确的学生，而不是源端行号', () async {
      final g = await addGroup('一班');
      // 对端自己的学生行号与源端不同：这里故意让源端 target_id 指向一个
      // 在本机**存在但属于别人**的行号，旧实现会挂到这个人身上。
      final other = await addStudent('别人', g);
      final real = await addStudent('本人', g);
      final realUid = (await DatabaseHelper.instance.entityUidOf(
        'students',
        real,
      ))!;
      expect(other, isNot(real));

      final applied = await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'other',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'score_record_archives',
              uid: 'archive-remote-1',
              op: SyncOp.insert,
              row: {
                'id': 500,
                'record_uid': 'rec-uid-1',
                'target_type': 'student',
                'target_uid': realUid,
                'score': -2.0,
                'reason': '远端删掉的记录',
                'create_time': '2026-12-04T10:00:00.000',
                'period': 1,
                'is_quick': 0,
                'deleted_at': '2026-12-04T12:00:00.000',
              },
            ),
          ],
        ),
      );
      expect(applied, 1);

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('score_record_archives');
      expect(rows, hasLength(1));
      expect(rows.first['target_id'], real,
          reason: '必须按 uid 翻成本机行号，绝不能用源端行号');
      expect(rows.first['target_id'], isNot(other));
      expect(rows.first['record_uid'], 'rec-uid-1',
          reason: 'uid 要留在本行上，将来恢复时才能把身份接回去');
    });
  });

  group('恢复', () {
    test('恢复回收站记录后沿用原 uid，不会另发新身份', () async {
      final g = await addGroup('一班');
      final s = await addStudent('孙七', g);
      final recordId = await addRecord(s);
      final recordUid = (await DatabaseHelper.instance.entityUidOf(
        'score_records',
        recordId,
      ))!;

      await DatabaseHelper.instance.archiveScoreRecords(
        [recordId],
        '2026-12-04T12:00:00.000',
      );
      final db = await DatabaseHelper.instance.database;
      final archiveId =
          (await db.query('score_record_archives')).first['id'] as int;

      final restored = await DatabaseHelper.instance.restoreArchivedRecord(
        archiveId,
      );
      expect(restored, 1);

      final after = await DatabaseHelper.instance.entityUidOf(
        'score_records',
        recordId,
      );
      expect(after, recordUid,
          reason: '换新 uid 会让两端把同一条记录当成两个人');
    });
  });

  group('升级路径', () {
    test('v12 加的列存在，且重复执行迁移不报错', () async {
      final db = await DatabaseHelper.instance.database;
      final logCols = (await db.rawQuery('PRAGMA table_info(score_record_logs)'))
          .map((r) => r['name'] as String)
          .toSet();
      final archiveCols =
          (await db.rawQuery('PRAGMA table_info(score_record_archives)'))
              .map((r) => r['name'] as String)
              .toSet();
      expect(logCols, contains('record_uid'));
      expect(archiveCols,
          containsAll(['record_uid', 'target_uid', 'score_item_uid']));

      // 幂等：再跑一次不能抛异常。
      await DatabaseHelper.instance.debugRunV12Migration();
      await DatabaseHelper.instance.debugRunV12Migration();
    });

    test('迁移只加列，绝不 UPDATE 既有行（否则触发器会打出伪变更）', () async {
      final db = await DatabaseHelper.instance.database;
      await db.insert('score_record_archives', {
        'record_id': 1,
        'record_uid': 'already-set',
        'target_type': 'student',
        'target_id': 1,
        'target_uid': 'already-set-target',
        'score': -1.0,
        'reason': '已有值',
        'create_time': '2026-12-04T10:00:00.000',
        'period': 1,
        'is_quick': 0,
        'deleted_at': '2026-12-04T12:00:00.000',
      });
      // 记录此刻的待发布条数：迁移一行都不该多出来。
      final before = await SyncRepository.instance.pendingCount();
      await DatabaseHelper.instance.debugRunV12Migration();
      final after = await SyncRepository.instance.pendingCount();
      expect(after, before,
          reason: '补值 UPDATE 会触发 sync_au 触发器，凭空造出上千条伪变更');

      final row = (await db.query('score_record_archives')).first;
      expect(row['record_uid'], 'already-set');
      expect(row['target_uid'], 'already-set-target');
    });
  });
}

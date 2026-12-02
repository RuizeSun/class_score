// 同步冲突的逐条处理。
//
// 这一组用例的重点不是「界面上有没有按钮」，而是**每个选择之后数据到底
// 变成了什么样**——三条路径里任何一条做反了都会静默丢数据：
//   · 保留本机 → 本地那条待发布的改动必须还能传出去；
//   · 采用云端 → 本地那条待发布的改动必须结清，否则下次又把放弃的内容推上去；
//   · 两份都留 → 新记录必须真的能被同步出去，否则只有本机看得到。
import 'dart:convert';
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_conflict.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;
  var nextNumber = 1;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cs_conflict_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    nextNumber = 1;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<int> addGroup(String name) =>
      DatabaseHelper.instance.insertGroup({'name': name});

  /// 造一条「本地改过、云端也改过」的冲突。
  Future<({int groupId, String uid})> makeConflict({
    String localName = '本地改的名字',
    String remoteName = '云端改的名字',
  }) async {
    final groupId = await addGroup('原名');
    final uid = (await DatabaseHelper.instance.entityUidOf('groups', groupId))!;
    // 本地改一次（产生一条未发布日志）
    await DatabaseHelper.instance.updateGroup(groupId, {'name': localName});
    // 云端再来一次同一行的改动 → 命中「本地有未发布改动」这条分支，留痕
    await SyncRepository.instance.applyBatch(
      SyncBatch(
        seq: 1,
        sourceDevice: 'devOther',
        originTime: 1,
        events: [
          SyncEvent(
            table: 'groups',
            uid: uid,
            op: SyncOp.update,
            row: {'id': 1, 'name': remoteName},
          ),
        ],
      ),
    );
    return (groupId: groupId, uid: uid);
  }

  Future<String?> nameOf(int id) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('groups', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.first['name'] as String?;
  }

  group('留痕本身', () {
    test('冲突能被读成「人话」：表名、字段中文名、只列出不同的字段', () async {
      final made = await makeConflict();
      final entries = await SyncRepository.instance.listConflicts();
      expect(entries, hasLength(1));

      final entry = entries.single;
      expect(entry.table, 'groups');
      expect(entry.tableLabel, '小组');
      expect(entry.localRow!['name'], '本地改的名字');
      expect(entry.remoteRow!['name'], '云端改的名字');
      expect(entry.isSkipped, isFalse);
      expect(entry.remoteIsDelete, isFalse);

      // 描述：直接用名字，而不是「记录 1」。
      expect(
        await SyncTables.describe(entry.table, entry.localRow),
        '本地改的名字',
      );

      // 差异只应有「小组名称」这一条（id 被忽略、其余字段一致）。
      final diffs = await SyncTables.diff(
        entry.table,
        local: entry.localRow,
        remote: entry.remoteRow,
      );
      expect(diffs.map((d) => d.label), ['小组名称']);
      expect(diffs.single.localText, '本地改的名字');
      expect(diffs.single.remoteText, '云端改的名字');
      expect(made.uid, entry.entityUid);
    });

    test('按表统计条数', () async {
      await makeConflict();
      final counts = await SyncRepository.instance.conflictCountByTable();
      expect(counts['groups'], 1);
      expect(await SyncRepository.instance.conflictCount(), 1);
    });

    test('云端那次是删除时，界面能识别成「跟随云端删除」而不是空白行', () async {
      final groupId = await addGroup('要删的组');
      final uid = (await DatabaseHelper.instance.entityUidOf('groups', groupId))!;
      await DatabaseHelper.instance.updateGroup(groupId, {'name': '刚改过'});
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devOther',
          originTime: 1,
          events: [SyncEvent(table: 'groups', uid: uid, op: SyncOp.delete)],
        ),
      );
      final entry = (await SyncRepository.instance.listConflicts()).single;
      expect(entry.remoteIsDelete, isTrue);
      final diffs = await SyncTables.diff(
        entry.table,
        local: entry.localRow,
        remote: entry.remoteRow,
      );
      expect(diffs.single.remoteText, '（云端已删除）');
    });
  });

  group('保留本机', () {
    test('本地内容维持不变，且那条改动仍然会被发布出去', () async {
      final made = await makeConflict();
      final entry = (await SyncRepository.instance.listConflicts()).single;

      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepLocal,
      );
      expect(error, isNull);

      expect(await nameOf(made.groupId), '本地改的名字');
      expect(await SyncRepository.instance.conflictCount(), 0, reason: '留痕应被清掉');

      // 关键：本地那次改动必须还在待发布队列里。清掉它等于用户的修改
      // 永远传不出去——那正是这个选择要达成的相反结果。
      final pending = (await SyncRepository.instance.readPending()).events;
      expect(
        pending.where((e) => e.uid == made.uid),
        isNotEmpty,
        reason: '「保留本机」之后这次改动必须还能传上去',
      );
    });
  });

  group('采用云端', () {
    test('本地内容被云端内容替换，且本地改动不再待发布', () async {
      final made = await makeConflict();
      final entry = (await SyncRepository.instance.listConflicts()).single;

      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepRemote,
      );
      expect(error, isNull);

      expect(await nameOf(made.groupId), '云端改的名字');
      expect(await SyncRepository.instance.conflictCount(), 0);
      final pending = (await SyncRepository.instance.readPending()).events;
      expect(
        pending.where((e) => e.uid == made.uid),
        isEmpty,
        reason: '已经放弃本地改动，不能再把它推上去',
      );
      // 这次写入不能反过来产生新的待发布日志（否则又会同步一次）。
      expect(await SyncRepository.instance.pendingCount(), 0);
    });

    test('云端是删除时，本地这一行会真的消失', () async {
      final groupId = await addGroup('要删的组');
      final uid = (await DatabaseHelper.instance.entityUidOf('groups', groupId))!;
      await DatabaseHelper.instance.updateGroup(groupId, {'name': '刚改过'});
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devOther',
          originTime: 1,
          events: [SyncEvent(table: 'groups', uid: uid, op: SyncOp.delete)],
        ),
      );
      final entry = (await SyncRepository.instance.listConflicts()).single;

      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepRemote,
      );
      expect(error, isNull);
      expect(await nameOf(groupId), isNull, reason: '应跟随云端删除');
    });
  });

  group('两份都留', () {
    test('多出一条新记录，且新记录会进入待发布队列', () async {
      final made = await makeConflict();
      final entry = (await SyncRepository.instance.listConflicts()).single;

      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepBoth,
      );
      expect(error, isNull);

      final db = await DatabaseHelper.instance.database;
      final groups = await db.query('groups');
      expect(groups, hasLength(2), reason: '原记录 + 新记录');
      // 原记录归云端那份，新记录是本机那份——两边都要真的在。
      expect(await nameOf(made.groupId), '云端改的名字', reason: '原记录应变成云端内容');
      expect(
        groups.map((r) => r['name']),
        contains('本地改的名字'),
        reason: '本机那份必须作为新记录存在',
      );

      final pending = (await SyncRepository.instance.readPending()).events;
      final newOne = pending
          .where((e) => (e.uid ?? '').endsWith('~copy'))
          .toList();
      expect(newOne, hasLength(1), reason: '新记录必须能被同步出去，否则只有本机看得到');
      expect(newOne.single.op, SyncOp.insert);
    });

    test('新 uid 可推导：两端各点一次只会得到同一条，不会长成四条', () async {
      await makeConflict();
      final entry = (await SyncRepository.instance.listConflicts()).single;
      await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepBoth,
      );
      final db = await DatabaseHelper.instance.database;
      final uids = await db.query(
        'sync_entity_index',
        columns: ['entity_uid'],
        where: 'table_name = ?',
        whereArgs: ['groups'],
      );
      final all = uids.map((r) => r['entity_uid'] as String).toList();
      final copies = all.where((u) => u.endsWith('~copy')).toList();
      expect(copies, hasLength(1));
      // 同一个 uid 再算一次必须完全相同（幂等的前提）。
      expect(copies.single, '${entry.entityUid}~copy');
    });

    test('学生的两份都留会自动换学号，不让唯一索引撞车', () async {
      final groupId = await addGroup('一班');
      final studentId = await DatabaseHelper.instance.insertStudent({
        'name': '张三',
        'student_number': '${nextNumber++}',
        'group_id': groupId,
        'include_in_group_total': 1,
      });
      final uid =
          (await DatabaseHelper.instance.entityUidOf('students', studentId))!;
      await DatabaseHelper.instance.updateStudent(studentId, {'name': '张三丰'});
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devOther',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'students',
              uid: uid,
              op: SyncOp.update,
              row: {
                'id': 1,
                'name': '张三（云端改的）',
                'student_number': '1',
                'group_uid': 'whatever',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );
      final entry = (await SyncRepository.instance.listConflicts()).single;
      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepBoth,
      );
      expect(error, isNull, reason: '学号撞了要自动改号，不能报错');

      final db = await DatabaseHelper.instance.database;
      final students = await db.query('students');
      expect(students, hasLength(2));
      final numbers = students.map((r) => r['student_number']).toList();
      expect(numbers.toSet().length, numbers.length, reason: '学号必须仍唯一');
    });

    test('调休日期没法并列保留：明确拒绝，而不是插出一个坏状态', () async {
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devA',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'schedule_adjustment',
              uid: 'adj-1',
              op: SyncOp.insert,
              row: {
                'id': 1,
                'date': '2026-12-01',
                'weekday': 1,
                'created_at': '2026-12-01T00:00:00',
              },
            ),
          ],
        ),
      );
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 2,
          sourceDevice: 'devA',
          originTime: 2,
          events: [
            SyncEvent(
              table: 'schedule_adjustment',
              uid: 'adj-2',
              op: SyncOp.insert,
              row: {
                'id': 2,
                'date': '2026-12-01',
                'weekday': 2,
                'created_at': '2026-12-01T00:00:00',
              },
            ),
          ],
        ),
      );
      final entry = (await SyncRepository.instance.listConflicts()).single;
      expect(entry.isSkipped, isTrue, reason: '这类撞车就是「未能自动落库」');

      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        ConflictResolution.keepBoth,
      );
      expect(error, isNotNull);
      expect(error, contains('调休'));
      // 拒绝之后留痕必须还在（用户还要接着选别的出口）。
      expect(await SyncRepository.instance.conflictCount(), 1);
    });
  });

  group('全部忽略', () {
    test('只清提醒，不动任何业务数据', () async {
      final made = await makeConflict();
      await SyncRepository.instance.clearConflicts();
      expect(await SyncRepository.instance.conflictCount(), 0);
      expect(await nameOf(made.groupId), '本地改的名字', reason: '业务数据不能被动');
      expect(
        (await SyncRepository.instance.readPending()).events,
        isNotEmpty,
        reason: '业务改动仍然待发布',
      );
    });
  });
}

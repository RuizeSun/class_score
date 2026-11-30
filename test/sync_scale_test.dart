// 规模回归：用接近真实的数据量验证「一行都不会丢」。
//
// 这条用例的由来：早期 uid 用「微秒时间戳 + hashCode」生成，在批量补身份时
// 几乎全部撞成同一个值，再配上 ConflictAlgorithm.ignore 就是**静默丢行**——
// 3 万行只同步出去 1801 行，而界面、单测、日志全都没有任何报错。
// 小数据量的用例永远发现不了这种问题，所以必须有一条「行数对得上」的规模用例。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('class_score_scale_');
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

  test('补身份：每一行都必须拿到互不相同的 uid', () async {
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    final db = await DatabaseHelper.instance.database;

    const groups = 20;
    const perGroup = 30;
    const records = 5000;

    await db.transaction((txn) async {
      for (var g = 1; g <= groups; g++) {
        await txn.insert('groups', {'id': g, 'name': '第$g组'});
      }
      var sid = 0;
      for (var g = 1; g <= groups; g++) {
        for (var i = 0; i < perGroup; i++) {
          sid++;
          await txn.insert('students', {
            'id': sid,
            'name': '学生$sid',
            'student_number': '$sid',
            'group_id': g,
            'include_in_group_total': 1,
          });
        }
      }
      for (var r = 1; r <= records; r++) {
        await txn.insert('score_records', {
          'id': r,
          'target_type': 'student',
          'target_id': (r % (groups * perGroup)) + 1,
          'score': 1,
          'reason': '历史',
          'score_item_id': null,
          'custom_name': null,
          'create_time': '2026-11-01T10:00:00.000',
          'period': 1,
          'is_quick': 0,
        });
      }
    });

    final rows = groups + groups * perGroup + records;
    final withUid = await DatabaseHelper.instance.backfillEntityUids();

    // 1) 返回值必须是真实插入数，不是「循环次数」
    expect(withUid, rows, reason: '补上身份的行数必须等于总行数');
    // 2) 表里真的存了这么多行
    final stored = (await db.rawQuery(
      'SELECT COUNT(*) c FROM sync_entity_index',
    )).first['c'];
    expect(stored, rows);
    // 3) uid 必须互不相同（撞了就等于两行共用一个身份）
    final distinct = (await db.rawQuery(
      'SELECT COUNT(DISTINCT entity_uid) c FROM sync_entity_index',
    )).first['c'];
    expect(distinct, rows, reason: 'uid 重复会让整行永远同步不出去');

    // 4) 种子事件数必须逐行对上
    final seed = await SyncRepository.instance.buildSeedEvents();
    expect(seed.length, rows);
    final byTable = <String, int>{};
    for (final event in seed) {
      byTable[event.table] = (byTable[event.table] ?? 0) + 1;
    }
    expect(byTable['groups'], groups);
    expect(byTable['students'], groups * perGroup);
    expect(byTable['score_records'], records);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('补身份是幂等的：第二次不会重复分配', () async {
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    final db = await DatabaseHelper.instance.database;
    await db.insert('groups', {'name': '一班'});
    await db.insert('groups', {'name': '二班'});

    expect(await DatabaseHelper.instance.backfillEntityUids(), 2);
    expect(await DatabaseHelper.instance.backfillEntityUids(), 0);
    final distinct = (await db.rawQuery(
      'SELECT COUNT(DISTINCT entity_uid) c FROM sync_entity_index',
    )).first['c'];
    expect(distinct, 2);
  });

  test('触发器新增的行与补身份的行 uid 规则一致（都唯一）', () async {
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    final db = await DatabaseHelper.instance.database;
    for (var i = 1; i <= 200; i++) {
      await db.insert('groups', {'name': '组$i'});
    }
    final distinct = (await db.rawQuery(
      'SELECT COUNT(DISTINCT entity_uid) c FROM sync_entity_index',
    )).first['c'];
    expect(distinct, 200);
    final total = (await db.rawQuery(
      'SELECT COUNT(*) c FROM sync_entity_index',
    )).first['c'];
    expect(total, 200);
  });
}
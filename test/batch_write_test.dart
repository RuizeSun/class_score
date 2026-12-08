// 批量写评分记录 + 修改历史的行为守卫。
//
// 起因（2026-12-08 性能实测）：批量记分（给全班 60 人一次加分）原来是
// 「60 次 insert + 60 次查 uid + 60 次插日志」≈ 180 次跨 isolate 往返，
// 实测 166ms（开发机；低配一体机上更久），用户点完按钮要干等。
// 改成 Batch 之后同一操作 15ms，写进去的行**完全一致**。
//
// 性能改动最容易悄悄改掉语义，所以这里锁住三条性质：
//   ① 条数：N 条评分记录、N 条「新增」历史，一条不多一条不少
//   ② uid：每条历史都带 record_uid，且等于该记录在 sync_entity_index 里的
//      uid（跨设备发布靠它，缺了就会在发布时翻成 null）
//   ③ 触发器：批量插入同样被逐条捕获（不能只记一条变更日志）
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;
  late Directory dataDir;
  late ScoreProvider provider;
  late List<int> studentIds;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_batch_');
    dataDir = Directory(p.join(root.path, 'data'));
    await dataDir.create(recursive: true);
    DatabaseHelper.dbDirOverride = dataDir.path;

    final db = await DatabaseHelper.instance.database;
    // 打开同步开关：只有开启时触发器才会给行分配 uid，uid 绑定才有得验。
    await db.rawQuery("UPDATE sync_meta SET v = '1' WHERE k = 'enabled'");
    await DatabaseHelper.instance.insertGroup({'name': '一组'});
    studentIds = [];
    for (var i = 0; i < 20; i++) {
      studentIds.add(
        await DatabaseHelper.instance.insertStudent({
          'name': '学生$i',
          'student_number': '00$i',
          'group_id': 1,
          'include_in_group_total': 1,
        }),
      );
    }
    provider = ScoreProvider()..setAnalysisVisible(false);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  test('批量记分：N 条记录 + N 条历史，uid 绑定正确，触发器逐条捕获', () async {
    final count = await provider.batchAddScoreRecords(
      targetIds: studentIds,
      score: 3,
      reason: '课堂表现',
    );
    expect(count, studentIds.length);

    final db = await DatabaseHelper.instance.database;
    final records = await db.query(
      'score_records',
      where: "target_id IN (${studentIds.join(',')})",
      orderBy: 'id',
    );
    expect(records.length, studentIds.length, reason: '① 记录条数');
    expect(records.first['reason'], '课堂表现');
    expect((records.first['score'] as num).toDouble(), 3.0);

    final recordIds = records.map((r) => r['id'] as int).toList();
    final logs = await db.query(
      'score_record_logs',
      where: "record_id IN (${recordIds.join(',')})",
      orderBy: 'id',
    );
    expect(logs.length, studentIds.length, reason: '① 历史条数');

    for (final log in logs) {
      expect(log['action_type'], 'create');
      expect(log['content'], contains('新增评分记录'));
      expect(
        log['record_uid'],
        isNotNull,
        reason: '② 每条历史必须带 uid（发布那一刻记录可能已删，届时就翻不到了）',
      );
      final uid = await DatabaseHelper.instance.entityUidOf(
        'score_records',
        log['record_id'] as Object,
      );
      expect(log['record_uid'], uid, reason: '② uid 必须是这条记录自己的');
    }

    final captured = await db.rawQuery(
      "SELECT COUNT(*) c FROM sync_change_log WHERE table_name = 'score_record_logs'",
    );
    expect(
      captured.first['c'],
      studentIds.length,
      reason: '③ 批量插入也要被触发器逐条捕获，不能只记一条',
    );
  });

  test('空列表：一条都不写（批量入口的边界）', () async {
    // 「中途失败整体回滚」由 Batch 的事务保证（sqflite 的 commit 内部走
    // transaction），上一组用例已经覆盖正常路径；这里只守空列表这个边界。
    expect(
      await provider.batchAddScoreRecords(targetIds: const [], score: 1),
      0,
    );
    final db = await DatabaseHelper.instance.database;
    expect((await db.query('score_records')).length, 0);
    expect((await db.query('score_record_logs')).length, 0);
  });
}

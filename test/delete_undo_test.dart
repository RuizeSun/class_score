// 回归：删除评分记录实际是「移入回收站，7 天内可恢复」，
// 删除确认文案必须如实说明，且删除成功后 toast 提供「撤销」入口。
// 这里锁住底层能力：deleteScoreRecords 返回本次新产生的归档 id，
// 按这些 id restoreRecordFromArchive 能把记录原样恢复（含原主键/uid）。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;
  late ScoreProvider provider;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('class_score_delete_undo_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    provider = ScoreProvider()..setAnalysisVisible(false);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('删除返回本批归档 id，按 id 恢复后记录原样回到列表', () async {
    final groupId = await DatabaseHelper.instance.insertGroup({'name': '一班'});
    final studentId = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '001',
      'group_id': groupId,
      'include_in_group_total': 1,
    });
    final ids = await DatabaseHelper.instance.insertScoreRecordsReturningIds([
      {
        'target_type': 'student',
        'target_id': studentId,
        'score': -1.0,
        'reason': '上课说话',
        'create_time': '2026-12-18T10:00:00.000',
        'period': 1,
        'is_quick': 0,
      },
    ]);
    final recordId = ids.first;

    final archiveIds = await provider.deleteScoreRecords([recordId]);
    expect(archiveIds, hasLength(1), reason: '必须返回本批新归档的回收站 id');

    final db = await DatabaseHelper.instance.database;
    expect(await db.query('score_records'), isEmpty);
    expect(await db.query('score_record_archives'), hasLength(1));

    final restored = await provider.restoreRecordFromArchive(archiveIds.first);
    expect(restored, 1);
    final rows = await db.query('score_records');
    expect(rows, hasLength(1));
    expect(rows.first['id'], recordId, reason: '恢复沿用原主键');
    expect(rows.first['reason'], '上课说话');
    expect(await db.query('score_record_archives'), isEmpty);
  });

  test('批量删除只撤销本批：不会误抓之前同一条记录的旧归档', () async {
    final groupId = await DatabaseHelper.instance.insertGroup({'name': '二班'});
    final studentId = await DatabaseHelper.instance.insertStudent({
      'name': '李四',
      'student_number': '002',
      'group_id': groupId,
      'include_in_group_total': 1,
    });
    final recordIds = await DatabaseHelper.instance.insertScoreRecordsReturningIds([
      for (var i = 0; i < 2; i++)
        {
          'target_type': 'student',
          'target_id': studentId,
          'score': -1.0,
          'reason': '测试$i',
          'create_time': '2026-12-18T10:00:00.000',
          'period': 1,
          'is_quick': 0,
        },
    ]);

    final first = await provider.deleteScoreRecords([recordIds[0]]);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final second = await provider.deleteScoreRecords([recordIds[1]]);
    expect(first, hasLength(1));
    expect(second, hasLength(1));
    expect(second.first, isNot(first.first), reason: '两次删除产生不同的归档条目');

    // 只撤销第二批：第一批仍留在回收站
    final restored = await provider.restoreRecordFromArchive(second.first);
    expect(restored, 1);
    final db = await DatabaseHelper.instance.database;
    final live = await db.query('score_records');
    expect(live.map((r) => r['id']), [recordIds[1]]);
    final archives = await db.query('score_record_archives');
    expect(archives.map((a) => a['record_id']), [recordIds[0]]);
  });
}

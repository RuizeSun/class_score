// 「查询」Tab 不在前台时，记分不白跑记录/榜单查询。
//
// 背景（2026-12-08 性能实测）：_reloadAfterScoreMutation 每次记分都跑
// loadRecords + loadStatistics（四次查询，其中 loadRecords 是把整期记录
// 全取出来，12 万行时 291~496ms）。但这两份数据**只被「查询」Tab 读取**，
// 用户在评分页记分时根本没人看。
//
// 改法：不可见时只置脏标记，切回「查询」Tab 再补一次。
// 这个文件锁住两条性质：
//   ① 不可见 → 不查（recordsWithName 保持旧值，analysisStale 为 true）
//   ② 切回 → 补一次，数据追平、脏标记清掉
//   ③ 可见 → 照旧立刻刷新（门禁不能挡掉正常路径）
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
  late int studentId;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_defer_');
    dataDir = Directory(p.join(root.path, 'data'));
    await dataDir.create(recursive: true);
    DatabaseHelper.dbDirOverride = dataDir.path;
    provider = ScoreProvider();

    await DatabaseHelper.instance.database;
    await DatabaseHelper.instance.insertGroup({'name': '一组'});
    studentId = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '001',
      'group_id': 1,
      'include_in_group_total': 1,
    });
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  test('查询页不可见：记分只置脏标记，不重查记录与榜单', () async {
    // 先按「可见」加载一次，得到基准。
    await provider.loadRecords();
    await provider.loadStatistics();
    expect(provider.recordsWithName, isEmpty);

    provider.setAnalysisVisible(false);
    await provider.addScoreRecord(
      targetType: 'student',
      targetId: studentId,
      score: 1,
    );

    expect(
      provider.recordsWithName,
      isEmpty,
      reason: '不可见时不该把整期记录再取一遍（这正是白跑的那次全表扫描）',
    );
    expect(
      provider.studentTotalScores.first['total_score'],
      0.0,
      reason: '不可见时不该重算榜单（总分里还没有刚才那一分）',
    );
    expect(provider.analysisStale, isTrue, reason: '必须记账，否则切回去看到的是旧数据');

    // 切回「查询」Tab：补一次刷新。
    provider.setAnalysisVisible(true);
    await provider.refreshAnalysisIfStale();

    expect(provider.analysisStale, isFalse);
    expect(provider.recordsWithName.length, 1);
    expect(provider.recordsWithName.first['target_id'], studentId);
    expect(provider.studentTotalScores.length, 1);
    expect(
      provider.studentTotalScores.first['total_score'],
      1.0,
      reason: '切回查询页补刷新后，榜单要把离开期间记的分算进去',
    );
  });

  test('查询页可见：记分照常立刻刷新（不脏、无需补）', () async {
    provider.setAnalysisVisible(true);
    await provider.addScoreRecord(
      targetType: 'student',
      targetId: studentId,
      score: 2,
    );

    expect(provider.recordsWithName.length, 1, reason: '可见时记分必须立刻反映到记录列表');
    expect(provider.studentTotalScores.length, 1);
    expect(provider.studentTotalScores.first['total_score'], 2.0);
    expect(provider.analysisStale, isFalse, reason: '已经刷新过就不该留脏标记');
  });

  test('没有脏数据时切回查询页：一次查询都不补', () async {
    provider.setAnalysisVisible(false);
    provider.setAnalysisVisible(true);
    expect(provider.analysisStale, isFalse);
    // 不脏时 recordsWithName 保持空（没有触发过加载）。
    await provider.refreshAnalysisIfStale();
    expect(provider.recordsWithName, isEmpty);
  });
}

// 仪表盘「不可见就不查库」的回归测试。
//
// 背景（2026-12-08 性能实测）：记一次分会让 ScoreProvider 发通知，仪表盘要跑
// 六条查询（含两次按周期扫整张 score_records 的聚合）。用户明明在评分页，
// 这六条纯属白跑，还要和滑动/淡入动画抢同一段帧预算——「一有动画就卡」的
// 一大来源。改法：不可见时只记一个「该刷新」的脏标记，回到本页再补一次。
//
// 这里用**可观察的结果**验证门禁真的生效，而不是去数内部调用次数：
// 不可见期间记的分，仪表盘上不该出现；切回来补一次刷新后才出现。
//
// 两个已知坑（见 test/sync_conflict_view_test.dart 同类注释）：
//   1. 页面读库是**真实异步 I/O**，testWidgets 默认跑在 FakeAsync 区域，
//      光 pump 时间不会让这些 Future 完成——必须在 runAsync 里让出真实时间。
//   2. 加载态是 CircularProgressIndicator（无限动画），pumpAndSettle 会一直
//      等下去，表现为测试进程挂死。一律用有限次 pump。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/pages/dashboard/dashboard_page.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;
  late Directory dataDir;
  late ScoreProvider scoreProvider;
  late int studentId;

  /// 写一条评分记录（调用方负责让它跑在有真实事件循环的地方）。
  Future<void> addRecord(String reason, double score) async {
    await DatabaseHelper.instance.insertScoreRecord({
      'target_type': 'student',
      'target_id': studentId,
      'score': score,
      'reason': reason,
      'create_time': DateTime.now().toIso8601String(),
      'period': 1,
      'is_quick': 0,
    });
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_dash_vis_');
    dataDir = Directory(p.join(root.path, 'data'));
    await dataDir.create(recursive: true);
    DatabaseHelper.dbDirOverride = dataDir.path;
    scoreProvider = ScoreProvider();

    await DatabaseHelper.instance.database;
    final groupId = await DatabaseHelper.instance.insertGroup({'name': '一组'});
    studentId = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '001',
      'group_id': groupId,
      'include_in_group_total': 1,
    });
    // 初始就有一条，保证首屏加载完成后最近评分卡片有内容。
    await addRecord('早读', 1.0);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> settle(WidgetTester tester, {int rounds = 20}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpDashboard(
    WidgetTester tester,
    ValueNotifier<bool> visible,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ScoreProvider>.value(value: scoreProvider),
          ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
        ],
        child: MaterialApp(home: DashboardPage(visible: visible)),
      ),
    );
    await settle(tester);
  }

  testWidgets('仪表盘不可见时记分不重查，切回来补一次刷新', (tester) async {
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);

    await pumpDashboard(tester, visible);
    expect(find.text('早读'), findsOneWidget, reason: '首屏应已加载出最近评分');

    // 用户切到评分页 → 仪表盘不可见。
    visible.value = false;
    await tester.pump();

    // 在评分页记一条分：写库 + 让 ScoreProvider 发通知（真实异步，走 runAsync）。
    await tester.runAsync(() async {
      await addRecord('跑步', 2.0);
      await scoreProvider.loadRecords();
    });
    await settle(tester);

    expect(
      find.text('跑步'),
      findsNothing,
      reason: '仪表盘不可见时不该因为记分而去重查（这正是白跑的那六条查询）',
    );
    expect(find.text('早读'), findsOneWidget, reason: '旧内容应原样保留，不能清空');

    // 切回仪表盘 → 补一次刷新，新记的分出现。
    visible.value = true;
    await settle(tester);
    expect(
      find.text('跑步'),
      findsOneWidget,
      reason: '回到仪表盘必须把离开期间攒下的刷新补上，否则用户看到的还是旧数据',
    );
  });

  testWidgets('可见时的记分照常立即刷新（门禁不能挡掉正常路径）', (tester) async {
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);

    await pumpDashboard(tester, visible);
    expect(find.text('早读'), findsOneWidget);

    await tester.runAsync(() async {
      await addRecord('跑步', 2.0);
      await scoreProvider.loadRecords();
    });
    await settle(tester);

    expect(find.text('跑步'), findsOneWidget, reason: '可见时记分必须立刻反映到仪表盘');
  });
}

import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/models/group.dart';
import 'package:class_score/models/score_item.dart';
import 'package:class_score/models/student.dart';
import 'package:class_score/pages/analysis/analysis_detail_page.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/providers/group_provider.dart';
import 'package:class_score/providers/score_item_provider.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:class_score/providers/student_provider.dart';
import 'package:class_score/widgets/score_record_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 图表分析页 UI 守卫：
/// 1. 页面不再出现 Material Card / VerticalDivider / AppBar（统一液态玻璃）；
/// 2. 空态与有数据态都能正常渲染，窄屏不溢出。
class _FakeScoreProvider extends ScoreProvider {
  @override
  int get currentPeriod => 1;
}

class _FakeStudentProvider extends StudentProvider {
  _FakeStudentProvider(this._students);

  final List<Student> _students;

  @override
  List<Student> get students => _students;

  @override
  Future<void> loadStudents({int? groupId}) async {}
}

class _FakeGroupProvider extends GroupProvider {
  _FakeGroupProvider(this._groups);

  final List<Group> _groups;

  @override
  List<Group> get groups => _groups;

  @override
  Future<void> loadGroups() async {}
}

class _FakeScoreItemProvider extends ScoreItemProvider {
  @override
  List<ScoreItem> get items => const [];

  @override
  Future<void> loadItems() async {}
}

class _FakeAuthProvider extends AuthProvider {
  @override
  bool get isUnlocked => false;
}

Widget _host({
  List<Student> students = const [],
  List<Group> groups = const [],
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ScoreProvider>(create: (_) => _FakeScoreProvider()),
      ChangeNotifierProvider<StudentProvider>(
        create: (_) => _FakeStudentProvider(students),
      ),
      ChangeNotifierProvider<GroupProvider>(
        create: (_) => _FakeGroupProvider(groups),
      ),
      ChangeNotifierProvider<ScoreItemProvider>(
        create: (_) => _FakeScoreItemProvider(),
      ),
      ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuthProvider()),
    ],
    child: const MaterialApp(home: AnalysisDetailPage(title: '班级图表分析')),
  );
}

/// 等真实 sqflite 异步在 FakeAsync 下跑完：首次加载是转圈（无限动画），
/// 不能直接 pumpAndSettle，否则会一直等。
Future<void> _pumpAnalysis(WidgetTester tester, Widget host) async {
  await tester.pumpWidget(host);
  await tester.pump(); // 触发 postFrameCallback 里的 _loadData
  for (var i = 0; i < 60; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  await tester.pumpAndSettle();
}

void _useViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_analysis_ui_');
    DatabaseHelper.dbDirOverride = p.join(root.path, 'data');
    await DatabaseHelper.instance.database;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('空数据：全页玻璃化、无 Material Card/AppBar/VerticalDivider，空态齐全', (tester) async {
    _useViewport(tester, const Size(1280, 800));
    await _pumpAnalysis(tester, _host());
    expect(tester.takeException(), isNull);

    expect(find.byType(Card), findsNothing);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(VerticalDivider), findsNothing);
    expect(find.byType(GlassContainer), findsAtLeastNWidgets(5));

    expect(find.text('班级图表分析'), findsOneWidget);
    expect(find.text('评分项分布'), findsOneWidget);
    expect(find.text('总分统计'), findsOneWidget);
    expect(find.text('日均表现'), findsOneWidget);
    expect(find.text('评分变动记录'), findsOneWidget);
    expect(find.text('暂无评分数据'), findsOneWidget);
    expect(find.text('暂无记录'), findsOneWidget);
    expect(find.text('时间范围'), findsOneWidget);
    expect(find.text('筛选学生'), findsOneWidget);
  });

  testWidgets('有数据：展示加分/扣分分布、总览数字与评分记录', (tester) async {
    _useViewport(tester, const Size(1280, 800));
    late int groupId;
    late int studentId;
    await tester.runAsync(() async {
      final db = DatabaseHelper.instance;
      groupId = await db.insertGroup({'name': '第一组'});
      studentId = await db.insertStudent({
        'name': '张三',
        'student_number': '001',
        'group_id': groupId,
        'include_in_group_total': 1,
      });
      final now = DateTime.now().toIso8601String();
      await db.insertScoreRecord({
        'target_type': 'student',
        'target_id': studentId,
        'score': 2.0,
        'reason': '积极回答',
        'custom_name': '积极回答',
        'create_time': now,
        'period': 1,
      });
      await db.insertScoreRecord({
        'target_type': 'student',
        'target_id': studentId,
        'score': -1.0,
        'reason': '迟到',
        'custom_name': '迟到',
        'create_time': now,
        'period': 1,
      });
    });

    await _pumpAnalysis(tester, _host(
      students: [
        Student(
          id: studentId,
          name: '张三',
          studentNumber: '001',
          groupId: groupId,
        ),
      ],
      groups: [Group(id: groupId, name: '第一组')],
    ));
    expect(tester.takeException(), isNull);

    expect(find.text('加分项'), findsOneWidget);
    expect(find.text('扣分项'), findsOneWidget);
    expect(find.text('总加分'), findsOneWidget);
    expect(find.text('总扣分'), findsOneWidget);
    expect(find.text('日均加分'), findsOneWidget);
    expect(find.text('有评分天数'), findsOneWidget);
    expect(find.text('积极回答'), findsWidgets);
    expect(find.text('迟到'), findsWidgets);
    expect(find.text('共 2 条'), findsOneWidget);
    expect(find.byType(ScoreRecordTile), findsNWidgets(2));
    // 总加分 2.0、日均加分 2.0（记录条目里还会以分值形式出现一次）
    expect(find.text('2.0'), findsAtLeastNWidgets(2));
    expect(find.text('-1.0'), findsAtLeastNWidgets(2));
    expect(find.text('1'), findsOneWidget); // 有评分天数
  });

  testWidgets('窄屏 560 宽：筛选区换行、不溢出', (tester) async {
    _useViewport(tester, const Size(560, 800));
    await _pumpAnalysis(tester, _host());
    expect(tester.takeException(), isNull);
    expect(find.text('评分项分布'), findsOneWidget);
    expect(find.text('评分变动记录'), findsOneWidget);
  });
}

import 'package:class_score/models/group.dart';
import 'package:class_score/models/score_item.dart';
import 'package:class_score/models/student.dart';
import 'package:class_score/pages/score/score_input_page.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/providers/group_provider.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:class_score/providers/score_item_provider.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:class_score/providers/student_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassTextField;
import 'package:provider/provider.dart';

// 评分提交的失败路径回归：
// 旧实现没有 try/catch，写入抛异常时 _loading 永不复位（提交按钮永久禁用），
// 且无论成功失败都会清空输入与已选学生并提示「成功录入 0 条记录」。

class _SP extends ScoreProvider {
  _SP(this.mode);

  /// 'ok' 正常写入 | 'throw' 抛异常 | 'zero' 返回 0 条
  String mode;
  int calls = 0;

  @override
  int get currentPeriod => 1;
  @override
  String get scoreRangeMode => 'unlimited';
  @override
  double get scoreRangeMin => -999;
  @override
  double get scoreRangeMax => 999;
  @override
  Future<void> loadStatistics({int? groupId, bool notify = true}) async {}
  @override
  Future<void> loadScoreConfig() async {}
  @override
  Future<void> loadRecords({
    String? targetType,
    int? targetId,
    int? groupId,
    bool resetFilters = false,
    bool notify = true,
  }) async {}

  @override
  Future<int> batchAddScoreRecords({
    required List<int> targetIds,
    required double score,
    String? reason,
    int? scoreItemId,
    String? customName,
    bool isQuick = false,
  }) async {
    calls++;
    if (mode == 'throw') throw Exception('数据库忙');
    if (mode == 'zero') return 0;
    return targetIds.length;
  }
}

class _GP extends GroupProvider {
  @override
  List<Group> get groups => const [];
  @override
  Future<void> loadGroups() async {}
}

class _StP extends StudentProvider {
  _StP(this._list);
  final List<Student> _list;
  @override
  List<Student> get students => _list;
  @override
  List<Map<String, dynamic>> get studentsWithGroup => const [];
  @override
  Future<void> loadStudents({int? groupId}) async {}
}

class _IP extends ScoreItemProvider {
  @override
  List<ScoreItem> get items => const [];
  @override
  Future<void> loadItems() async {}
}

class _AP extends AuthProvider {
  @override
  bool get isUnlocked => true;
}

Future<void> _pumpScorePage(WidgetTester tester, _SP sp) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final students = [
    for (var i = 0; i < 3; i++)
      Student(id: i + 1, name: '学生${i + 1}', studentNumber: '${i + 1}', groupId: 1),
  ];
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<ScoreProvider>(create: (_) => sp),
      ChangeNotifierProvider<GroupProvider>(create: (_) => _GP()),
      ChangeNotifierProvider<StudentProvider>(create: (_) => _StP(students)),
      ChangeNotifierProvider<ScoreItemProvider>(create: (_) => _IP()),
      ChangeNotifierProvider<AuthProvider>(create: (_) => _AP()),
      ChangeNotifierProvider<PersonalizationProvider>(
        create: (_) => PersonalizationProvider(),
      ),
    ],
    child: const MaterialApp(home: ScoreInputPage()),
  ));
  await tester.pumpAndSettle();
}

Future<void> _pickStudentsAndScore(WidgetTester tester, int count) async {
  for (var i = 1; i <= count; i++) {
    await tester.tap(find.textContaining('学生$i', findRichText: true).first);
    await tester.pumpAndSettle();
  }
  // 第 0 个 GlassTextField 是评分项名称，第 1 个是分值。
  await tester.enterText(find.byType(GlassTextField).at(1), '1');
  await tester.pump();
  expect(find.textContaining('提交（$count人）'), findsOneWidget);
}

Future<void> _confirmSubmit(WidgetTester tester) async {
  await tester.tap(find.textContaining('提交（'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('确认提交'));
  await tester.pumpAndSettle();
}

String _scoreText(WidgetTester tester) =>
    tester.widget<GlassTextField>(find.byType(GlassTextField).at(1)).controller!.text;

void main() {
  testWidgets('写入抛异常：loading 复位、输入与已选学生保留、提示失败', (tester) async {
    final sp = _SP('throw');
    await _pumpScorePage(tester, sp);
    await _pickStudentsAndScore(tester, 2);

    await _confirmSubmit(tester);

    expect(tester.takeException(), isNull);
    expect(sp.calls, 1);
    expect(find.textContaining('评分失败'), findsOneWidget);
    // loading 已复位：提交按钮回到可点状态，选中人数没被清掉。
    expect(find.textContaining('提交（2人）'), findsOneWidget);
    // 分值输入保留，用户可以直接重试。
    expect(_scoreText(tester), '1');
  });

  testWidgets('写入返回 0 条：不清空输入与已选学生、提示未写入', (tester) async {
    final sp = _SP('zero');
    await _pumpScorePage(tester, sp);
    await _pickStudentsAndScore(tester, 1);

    await _confirmSubmit(tester);

    expect(sp.calls, 1);
    expect(find.textContaining('评分未写入任何记录'), findsOneWidget);
    expect(find.textContaining('提交（1人）'), findsOneWidget);
    expect(_scoreText(tester), '1');
  });

  testWidgets('写入成功：清空输入与已选学生、提示成功条数', (tester) async {
    final sp = _SP('ok');
    await _pumpScorePage(tester, sp);
    await _pickStudentsAndScore(tester, 2);

    await _confirmSubmit(tester);

    expect(sp.calls, 1);
    expect(find.textContaining('评分完成，成功录入 2 条记录'), findsOneWidget);
    expect(find.textContaining('提交（0人）'), findsOneWidget);
    expect(_scoreText(tester), '');
  });
}
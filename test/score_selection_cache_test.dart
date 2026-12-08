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
import 'package:provider/provider.dart';

class _SP extends ScoreProvider {
  @override int get currentPeriod => 1;
  @override String get scoreRangeMode => 'unlimited';
  @override double get scoreRangeMin => -999;
  @override double get scoreRangeMax => 999;
  @override Future<void> loadStatistics({int? groupId, bool notify = true}) async {}
  @override Future<void> loadScoreConfig() async {}
  @override Future<void> loadRecords({String? targetType, int? targetId, int? groupId, bool resetFilters = false, bool notify = true}) async {}
}
class _GP extends GroupProvider {
  @override List<Group> get groups => const [];
  @override Future<void> loadGroups() async {}
}
class _StP extends StudentProvider {
  _StP(this._list);
  final List<Student> _list;
  @override List<Student> get students => _list;
  @override List<Map<String, dynamic>> get studentsWithGroup => const [];
  @override Future<void> loadStudents({int? groupId}) async {}
}
class _IP extends ScoreItemProvider {
  @override List<ScoreItem> get items => const [];
  @override Future<void> loadItems() async {}
}
class _AP extends AuthProvider { @override bool get isUnlocked => true; }

void main() {
  testWidgets('评分页：点选学生仍能正确切换选中态（卡片实例缓存不破坏交互）', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final students = [
      for (var i = 0; i < 40; i++)
        Student(id: i + 1, name: '学生${i + 1}', studentNumber: '${i + 1}', groupId: 1),
    ];

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<ScoreProvider>(create: (_) => _SP()),
        ChangeNotifierProvider<GroupProvider>(create: (_) => _GP()),
        ChangeNotifierProvider<StudentProvider>(create: (_) => _StP(students)),
        ChangeNotifierProvider<ScoreItemProvider>(create: (_) => _IP()),
        ChangeNotifierProvider<AuthProvider>(create: (_) => _AP()),
        ChangeNotifierProvider<PersonalizationProvider>(create: (_) => PersonalizationProvider()),
      ],
      child: const MaterialApp(home: ScoreInputPage()),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('提交（0人）'), findsOneWidget);

    final first = find.textContaining('学生1', findRichText: true).first;
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.textContaining('提交（1人）'), findsOneWidget);

    await tester.tap(find.textContaining('学生2', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('提交（2人）'), findsOneWidget);

    await tester.tap(find.textContaining('学生1', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('提交（1人）'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}

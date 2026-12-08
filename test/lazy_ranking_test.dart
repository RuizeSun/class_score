import 'package:class_score/models/group.dart';
import 'package:class_score/pages/analysis/statistics_page.dart';
import 'package:class_score/providers/group_provider.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:class_score/widgets/loading_state.dart';
import 'package:class_score/widgets/ranking_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _SP extends ScoreProvider {
  _SP(this.n);
  final int n;
  @override
  List<Map<String, dynamic>> get studentTotalScores => [
    for (var i = 0; i < n; i++)
      {'id': i + 1, 'name': '学生${i + 1}', 'student_number': '${i + 1}',
       'group_name': '第${i % 10 + 1}组', 'total_score': (n - i).toDouble()},
  ];
  @override
  List<Map<String, dynamic>> get groupTotalScores => const [];
  @override
  Future<void> loadStatistics({int? groupId, bool notify = true}) async {}
  @override
  Future<void> loadScoreConfig() async {}
  @override
  Future<void> loadRecords({String? targetType, int? targetId, int? groupId, bool resetFilters = false, bool notify = true}) async {}
}
class _GP extends GroupProvider {
  @override List<Group> get groups => const [];
  @override Future<void> loadGroups() async {}
}

Widget _view(int n) => MultiProvider(
  providers: [
    ChangeNotifierProvider<ScoreProvider>(create: (_) => _SP(n)),
    ChangeNotifierProvider<GroupProvider>(create: (_) => _GP()),
  ],
  child: const MaterialApp(home: Scaffold(body: StatisticsView())),
);

void _useDesktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _CountPainter extends CustomPainter {
  _CountPainter(this.counts);
  final List<int> counts;
  @override
  void paint(Canvas canvas, Size size) => counts[0]++;
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 统计榜单按可视区懒加载，而不是首帧把全班都建出来。
///
/// 以前榜单是 ScrollView 里一整个 Column：60 人的班要建 60 行（实测约 150ms），
/// 而一屏其实只看得见 9 行；换页/记分后的整块重建都会走这条路，于是「一有
/// 动画就卡」。改成 ListView.builder 之后，1800 人也只建可视区那十几个。
void main() {
  testWidgets('统计榜单懒加载：1800 人也只建可视区的行', (tester) async {
    _useDesktopViewport(tester);
    await tester.pumpWidget(_view(1800));
    await tester.pumpAndSettle();

    final built = find.byType(RankingTile, skipOffstage: false).evaluate().length;
    expect(built, lessThan(40), reason: '不应把全班 1800 行都构建出来，实际建了 $built 行');
    expect(built, greaterThan(0), reason: '可视区内的行必须建出来');
  });

  testWidgets('统计榜单懒加载：滚动后仍然能看到靠后的学生', (tester) async {
    _useDesktopViewport(tester);
    await tester.pumpWidget(_view(200));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView).first, const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(find.byType(RankingTile), findsWidgets);
  });

  testWidgets('刷新进度条单独成层：不会连带整块内容重绘', (tester) async {
    _useDesktopViewport(tester);
    final paints = <int>[0];

    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: LoadableContent(
        loading: true,
        hasLoadedOnce: true,
        child: CustomPaint(
          painter: _CountPainter(paints),
          size: const Size(400, 300),
        ),
      ),
    )));
    await tester.pump();
    paints[0] = 0;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      paints[0],
      lessThanOrEqualTo(2),
      reason: '进度条动画期间内容被重绘了 ${paints[0]} 次，说明 RepaintBoundary 没生效',
    );
    await tester.pumpWidget(const SizedBox());
  });
}

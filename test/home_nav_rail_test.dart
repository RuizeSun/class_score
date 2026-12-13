import 'package:class_score/pages/core/home_nav_rail.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

const _items = <HomeNavItem>[
  HomeNavItem(
    icon: Icons.space_dashboard_outlined,
    selectedIcon: Icons.space_dashboard_rounded,
    label: '主页',
  ),
  HomeNavItem(
    icon: Icons.add_circle_outline,
    selectedIcon: Icons.add_circle_rounded,
    label: '评分',
  ),
  HomeNavItem(
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart_rounded,
    label: '查询',
  ),
  HomeNavItem(
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings_rounded,
    label: '设置',
  ),
];

Future<List<int>> _pump(
  WidgetTester tester, {
  int selectedIndex = 0,
  List<HomeNavItem> items = _items,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final taps = <int>[];
  // 与 HomePage 同构：侧栏浮在内容之上。
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(
              child: Padding(
                padding: EdgeInsets.only(left: HomeNavRail.railSpace),
                child: SizedBox(),
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: HomeNavRail(
                items: items,
                selectedIndex: selectedIndex,
                onSelected: taps.add,
                quality: GlassQuality.standard,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return taps;
}

void main() {
  testWidgets('收起态只有图标，文字不可见', (tester) async {
    await _pump(tester);
    // 四项图标都在。
    expect(find.byIcon(Icons.space_dashboard_rounded), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    // 文字仍在树里（用来做淡入），但透明度为 0。
    final opacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.text('主页'),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(opacity.opacity, 0);
  });

  testWidgets('鼠标移入后展开并把文字放出来，移出后收回', (tester) async {
    await _pump(tester);
    final rail = find.byType(HomeNavRail);
    double panelWidth() => tester.getSize(find.byType(GlassContainer)).width;

    expect(panelWidth(), HomeNavRail.collapsedWidth);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(rail));
    await tester.pumpAndSettle();
    expect(panelWidth(), HomeNavRail.expandedWidth);
    final expandedOpacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.text('主页'),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(expandedOpacity.opacity, 1);

    await mouse.moveTo(const Offset(1200, 700));
    await tester.pumpAndSettle();
    expect(panelWidth(), HomeNavRail.collapsedWidth);
  });

  testWidgets('点击 Tab 回调对应下标', (tester) async {
    final taps = await _pump(tester);
    // 行内容包在 IgnorePointer 里（手势归外层的 GestureDetector），所以按
    // 图标去 tap 会报「打不中」——直接点手势层上第二行的位置。
    final track = find.byKey(const ValueKey('nav-rail-track'));
    final inner = HomeNavRail.innerHeightFor(_items.length);
    final slot = inner / _items.length;
    await tester.tapAt(
      tester.getTopLeft(track) + Offset(30, slot * 1 + slot / 2),
    );
    await tester.pumpAndSettle();
    expect(taps, [1]);
  });

  testWidgets('选中项换成实心图标，未选中用线性图标', (tester) async {
    await _pump(tester, selectedIndex: 1);
    expect(find.byIcon(Icons.add_circle_rounded), findsOneWidget);
    expect(find.byIcon(Icons.add_circle_outline), findsNothing);
    expect(find.byIcon(Icons.space_dashboard_outlined), findsOneWidget);
  });

  testWidgets('选中指示器是库自带的 AnimatedGlassIndicator（竖向）', (tester) async {
    // 用户否掉了「自己画一个白圆角矩形滑来滑去」：那不是液态玻璃，也不动。
    await _pump(tester);
    final finder = find.byType(AnimatedGlassIndicator);
    expect(finder, findsOneWidget);
    final widget = tester.widget<AnimatedGlassIndicator>(finder);
    expect(widget.direction, Axis.vertical);
    expect(widget.itemCount, _items.length);
    expect(widget.borderRadius, HomeNavRail.indicatorRadius);
  });

  testWidgets('竖向拖动时指示器跟手，松手选中拖到的那一项', (tester) async {
    // 这是本轮的核心：拖动必须有液态玻璃动效，而不是只有按下那一下。
    final taps = await _pump(tester);
    final panel = find.byKey(const ValueKey('nav-rail-track'));
    expect(panel, findsOneWidget);

    final start = tester.getTopLeft(panel) + const Offset(30, 20);
    final gesture = await tester.startGesture(start);
    // 按住 → 厚度弹簧开始爬升（胶囊溶成玻璃透镜）。弹簧要几帧才离 0。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      tester.widget<AnimatedGlassIndicator>(
        find.byType(AnimatedGlassIndicator),
      ).thickness,
      greaterThan(0),
    );

    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final moved = tester
        .widget<AnimatedGlassIndicator>(find.byType(AnimatedGlassIndicator))
        .alignment;
    // 往下拖 → 对齐值变大（物理坐标：-1 顶、+1 底）。
    expect((moved as Alignment).y, greaterThan(HomeNavRail.alignmentFor(0, 4)));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, isNotEmpty);
    expect(taps.last, greaterThan(0));
  });

  testWidgets('未解锁时少一项也能正常渲染', (tester) async {
    await _pump(tester, items: _items.take(3).toList());
    expect(find.byIcon(Icons.bar_chart_outlined), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsNothing);
    final widget = tester.widget<AnimatedGlassIndicator>(
      find.byType(AnimatedGlassIndicator),
    );
    expect(widget.itemCount, 3);
  });

  testWidgets('收起态不产生布局溢出', (tester) async {
    // 收起态面板很窄，行内固定开销一旦超内宽就会 overflow，调试版直接红屏。
    await _pump(tester);
    expect(tester.takeException(), isNull);
  });

  test('面板与选中块都是胶囊形（Liquid Glass 的形状语言）', () {
    // 用户 2026-12-13 指出：悬浮玻璃条两端必须是半圆，不是圆角矩形。
    expect(HomeNavRail.panelRadius, HomeNavRail.collapsedWidth / 2);
    expect(HomeNavRail.indicatorRadius, HomeNavRail.itemHeight / 2);
    // 展开态不再按一半取（那样会成纵向橄榄球），但仍远大于卡片圆角。
    expect(HomeNavRail.expandedPanelRadius, greaterThan(24));
    expect(
      HomeNavRail.expandedPanelRadius,
      lessThan(HomeNavRail.expandedWidth / 2),
    );
  });

  test('指示器位置按项数均分，首末项落在两端', () {
    expect(HomeNavRail.alignmentFor(0, 4), -1.0);
    expect(HomeNavRail.alignmentFor(3, 4), 1.0);
    expect(HomeNavRail.alignmentFor(0, 1), 0.0);
    for (var i = 1; i < 4; i++) {
      expect(
        HomeNavRail.alignmentFor(i, 4),
        greaterThan(HomeNavRail.alignmentFor(i - 1, 4)),
      );
    }
  });

  test('拖动坐标与对齐值互逆（拖到第 i 行中心 → 对齐到第 i 行）', () {
    const count = 4;
    final inner = HomeNavRail.innerHeightFor(count);
    final slot = inner / count;
    for (var i = 0; i < count; i++) {
      final dy = slot * i + slot / 2;
      expect(
        HomeNavRail.alignmentForDy(dy, count),
        closeTo(HomeNavRail.alignmentFor(i, count), 1e-9),
      );
      expect(HomeNavRail.indexForDy(dy, count), i);
    }
  });
}

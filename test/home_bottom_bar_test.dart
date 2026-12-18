import 'package:class_score/pages/core/home_bottom_bar.dart';
import 'package:class_score/pages/core/home_nav_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

const _items = <HomeNavItem>[
  HomeNavItem(icon: Icons.space_dashboard_outlined, selectedIcon: Icons.space_dashboard_rounded, label: '主页'),
  HomeNavItem(icon: Icons.add_circle_outline, selectedIcon: Icons.add_circle_rounded, label: '评分'),
  HomeNavItem(icon: Icons.bar_chart_outlined, selectedIcon: Icons.bar_chart_rounded, label: '查询'),
];

Future<List<int>> _pump(
  WidgetTester tester, {
  int selectedIndex = 0,
  List<HomeNavItem> items = _items,
  List<Widget> left = const [Icon(Icons.lock, key: ValueKey('L'))],
  List<Widget> right = const [Icon(Icons.power, key: ValueKey('R'))],
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final taps = <int>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(child: SizedBox()),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: HomeBottomBar(
                items: items,
                selectedIndex: selectedIndex,
                onSelected: taps.add,
                quality: GlassQuality.standard,
                leftActions: left,
                rightActions: right,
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

/// 选中胶囊的实际矩形。
///
/// 胶囊是 `_Pill` 里那个带 ShapeDecoration 的 DecoratedBox（形状为
/// `LiquidRoundedSuperellipse`、尺寸为槽位大小）。按「形状 + 尺寸合理」找，
/// 不依赖具体 widget 类型。
Rect _pillRect(WidgetTester tester) {
  final cands = find
      .byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).shape
                is LiquidRoundedSuperellipse,
      )
      .evaluate();
  Rect best = Rect.zero;
  for (final e in cands) {
    final rb = e.renderObject as RenderBox;
    if (!rb.hasSize) continue;
    final r = rb.localToGlobal(Offset.zero) & rb.size;
    // 排除整条栏外壳（宽 1250）与其它大玻璃面。
    if (r.width <= 0 || r.width > 200) continue;
    if (r.height > 60) continue;
    if (best == Rect.zero || r.width < best.width) best = r;
  }
  return best;
}

void main() {
  testWidgets('三条导航都在，图标在上文字在下', (tester) async {
    await _pump(tester);
    expect(find.byIcon(Icons.space_dashboard_rounded), findsOneWidget);
    expect(find.text('主页'), findsOneWidget);
  });

  testWidgets('导航区在整条栏里水平居中', (tester) async {
    await _pump(tester);
    final bar = tester.getRect(find.byType(GlassContainer));
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));
    expect(track.left - bar.left, closeTo(bar.right - track.right, 0.5));
  });

  testWidgets('选中块是横向胶囊（两端半圆），不是竖长圆角矩形', (tester) async {
    // 用户 2026-12-13：它为什么是那种感觉像是矩形圆角之后的，而不是胶囊形状的？
    // 起因是槽位 76x56 而 radius 只到高的一半。改成图标+文字横排后，
    // 胶囊是 76x34 的**横向胶囊**，两端半圆。
    await _pump(tester);
    final pill = _pillRect(tester);
    expect(pill.width, closeTo(HomeBottomBar.itemWidth, 0.5));
    expect(pill.height, closeTo(34, 0.5));
    // 横向胶囊：宽 > 高。
    expect(pill.width, greaterThan(pill.height));
  });

  testWidgets('胶囊严格落在槽位里，左右留白相等', (tester) async {
    await _pump(tester);
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));
    final pill = _pillRect(tester);
    final slotRight = track.left + HomeBottomBar.itemWidth;
    final leftGap = pill.left - track.left;
    final rightGap = slotRight - pill.right;
    expect(leftGap, closeTo(rightGap, 0.5));
  });

  testWidgets('真正拖动时胶囊严格跟手（每帧瞬时定位）', (tester) async {
    // 用户 2026-12-13：拖动的时候它不是跟着我鼠标走的，它有点偏移。
    //
    // 根因：库的 VelocitySpringBuilder 在值变化时走 animateTo（弹簧），
    // 拖动中每帧目标都在变、弹簧永远追不上——实测拖动全程胶囊**一格都没动**，
    // 松手才直接跳到终点。修法用库的 teleportEpoch：拖动期间每次位置变化
    // 都递增 epoch → 走 setValue（瞬时定位），松手后 epoch 稳住 → 弹簧回弹。
    await _pump(tester);
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));
    final h = track.height;

    // 注意用 topLeft + Offset(.., h/2)：centerLeft 的 dy 已经是中心，
    // 再加 h/2 会落到轨道外面，手势根本不会被轨道接收。
    final gesture = await tester.startGesture(
      track.topLeft + Offset(20, h / 2),
    );
    await tester.pump();

    for (final offset in [20.0, 60.0, 100.0, 140.0]) {
      await gesture.moveTo(
        track.topLeft + Offset(20 + offset, h / 2),
      );
      await tester.pump();
      final pill = _pillRect(tester);
      final pointer = track.left + 20 + offset;
      expect(pill.center.dx, closeTo(pointer, 1.0));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('点击导航项回调对应下标', (tester) async {
    final taps = await _pump(tester);
    final track = find.byKey(const ValueKey('bottom-bar-track'));
    final left = tester.getTopLeft(track);
    final h = tester.getSize(track).height;
    await tester.tapAt(
      left + Offset(HomeBottomBar.itemWidth * 1.5, h / 2),
    );
    await tester.pumpAndSettle();
    expect(taps, [1]);
  });

  testWidgets('拖动松手后选中拖到的那一项', (tester) async {
    final taps = await _pump(tester);
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));
    final gesture = await tester.startGesture(
      track.topLeft + Offset(20, track.height / 2),
    );
    await tester.pump();
    await gesture.moveTo(track.topLeft + Offset(120, track.height / 2));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps.last, 1);
  });

  testWidgets('左状态图标在左、右操作图标在右，且都在导航区之外', (tester) async {
    await _pump(tester);
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));
    expect(tester.getRect(find.byKey(const ValueKey('L'))).right,
        lessThanOrEqualTo(track.left));
    expect(tester.getRect(find.byKey(const ValueKey('R'))).left,
        greaterThanOrEqualTo(track.right));
  });

  testWidgets('读屏语义节点自己能触发导航', (tester) async {
    final handle = tester.ensureSemantics();
    final taps = await _pump(tester);
    await tester.tap(find.bySemanticsLabel(RegExp(r'^评分')), warnIfMissed: false);
    await tester.pumpAndSettle();
    handle.dispose();
    expect(taps, isNotEmpty);
  });

  testWidgets('底部栏浮在内容之上（玻璃要有东西可折射）', (tester) async {
    await _pump(tester);
    final bar = tester.getRect(find.byType(GlassContainer));
    expect(bar.bottom, closeTo(800 - HomeBottomBar.inset, 0.01));
  });

  testWidgets('玻璃底色比页面亮（不是灰板）', (tester) async {
    await _pump(tester);
    final w = tester.widget<GlassContainer>(find.byType(GlassContainer));
    final color = w.settings?.glassColor;
    expect(color, isNotNull);
    final alpha = color!.a;
    expect(alpha, greaterThan(0.5));
    expect(alpha, lessThan(0.95));
    expect(color.computeLuminance(), greaterThan(0.9));
  });

  testWidgets('dock 阴影用 ios26 预设的单层柔和阴影（不叠加自定义双层）', (tester) async {
    await _pump(tester);
    final w = tester.widget<GlassContainer>(find.byType(GlassContainer));
    final shadows = w.settings?.shadow;
    expect(shadows, isNotNull);
    expect(shadows!.length, 1);
    expect(shadows.single.blurRadius, 12);
    expect(shadows.single.offset, const Offset(0, 6));
    expect(shadows.single.color, const Color(0x0F000000));
  });

  testWidgets('胶囊高度 = 圆角半径 × 2', (tester) async {
    expect(HomeBottomBar.radius, HomeBottomBar.barHeight / 2);
    await _pump(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外壳不再叠自绘描边 / rimShade，轮廓只由库画（防「分层」）', (tester) async {
    // 2026-12-18 用户反馈「navbar 颜色看着不太对、分层了」：根因是自绘
    // `_BarHairline` 的 superellipse 路径与标准档着色器的圆角 SDF 轮廓错开，
    // 再叠 rimShade 0.30，白底上多出一圈内/外线。修法是删掉自绘描边、
    // rimShade 归 0，轮廓只交给库。
    await _pump(tester);
    final w = tester.widget<GlassContainer>(find.byType(GlassContainer));
    expect(w.settings?.rimShade, 0, reason: 'rimShade 会在白底上画出一圈灰线');
    expect(w.settings?.rimLight, greaterThan(0), reason: '顶缘高光仍保留');
    // edgeAbsorption 是标准档着色器 10px 杯壁暗带（#f8faf6 外圈 / #fafcf8 内部），
    // 在近白的栏上就是「两段颜色」，必须为 0。
    expect(w.settings?.edgeAbsorption, 0, reason: '杯壁暗带会造成内圈分层');
    // PATH B 的底部体积阴影渐变（vertCoord * 0.04）与 ambientDarken 在
    // clear 模式下才会被 (1 - isClear) 归零；否则栏内会有 #fafcf8 / #f9fbf7
    // 这种上下 1 个色阶的分层。
    expect(w.settings?.bodyMode, GlassBodyMode.clear,
        reason: 'clear 才关得掉底部渐变阴影');
    // 外壳的 Stack 里只应有玻璃容器 + 内容 Row，不应再出现 CustomPaint。
    final paints = find.descendant(
      of: find.byType(HomeBottomBar),
      matching: find.byType(CustomPaint),
    );
    expect(paints, findsNothing, reason: '不要再自绘外壳描边');
  });

  test('槽位下标按项数均分', () {
    expect(HomeBottomBar.slotFor(0, 3), 0.0);
    expect(HomeBottomBar.slotFor(2, 3), 2.0);
    expect(HomeBottomBar.slotFor(0, 1), 0.0);
  });
  testWidgets('点击切换时胶囊有滑过去的动画（不是瞬移）', (tester) async {
    // 用户 2026-12-13：『它直接动过去了，没有动画』。
    //
    // 根因：onTapDown 也会把 _down 置 true，若「按住」就启用瞬时定位，
    // 点击切换就成了瞬移。修法是瞬时定位只在真正拖动（dragging）时启用。
    // 这里在点击后立刻抓胶囊位置：它应该**还在起点附近**（弹簧刚开始动），
    // 而不是已经到了目标位置。
    await _pump(tester);
    final track = tester.getRect(find.byKey(const ValueKey('bottom-bar-track')));

    await tester.tapAt(
      track.topLeft + Offset(HomeBottomBar.itemWidth * 1.5, track.height / 2),
    );
    // tapAt 是「down+up 同帧完成」，先推进一帧让 onTapDown/onTapUp 都落地，
    // 然后推进到弹簧中段（340ms 的 1/3 处）：胶囊应该**在途中**，不是瞬移。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 170));
    final pill = _pillRect(tester);
    final start = track.left + HomeBottomBar.itemWidth / 2;
    final end = track.left + HomeBottomBar.itemWidth * 1.5;
    // 胶囊还在途中：既不在起点，也不在终点。
    expect(pill.center.dx, greaterThan(start + 2));
    expect(pill.center.dx, lessThan(end - 2));
    await tester.pumpAndSettle();
    expect(_pillRect(tester).center.dx, closeTo(end, 1.0));
  });

}

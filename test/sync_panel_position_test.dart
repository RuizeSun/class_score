import 'package:class_score/pages/core/home_bottom_bar.dart';
import 'package:class_score/pages/core/home_nav_item.dart';
import 'package:class_score/pages/core/sync_status_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 同步面板的定位回归测试：面板挂在按钮旁边，但必须始终完整落在窗口内。
///
/// 背景：底部合并栏把同步按钮从「状态栏右上」挪到了「窗口左下」，
/// 面板仍然按「按钮右下 + 向右展开」定位，结果既超出下边缘又超出左边缘。
void main() {
  Future<void> pumpAt(WidgetTester tester, Offset anchor, {Size size = const Size(1280, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                left: anchor.dx,
                top: anchor.dy,
                child: const SizedBox(
                  width: 36,
                  height: 56,
                  child: SyncStatusButton(size: 36),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<Rect> openPanel(WidgetTester tester, Offset anchor, {Size size = const Size(1280, 800)}) async {
    await pumpAt(tester, anchor, size: size);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
    final panel = find.ancestor(of: find.text('设置'), matching: find.byType(GlassContainer));
    expect(panel, findsOneWidget, reason: '点击同步按钮后应展开面板');
    return tester.getRect(panel);
  }

  testWidgets('底部合并栏左下角的同步按钮：面板完整可见且贴在按钮上方', (tester) async {
    // 底部栏里同步按钮的实际位置：y 在 800-16-56=728，x 约 60。
    const anchor = Offset(61, 728);
    final panel = await openPanel(tester, anchor);
    expect(panel.left, greaterThanOrEqualTo(0));
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.right, lessThanOrEqualTo(1280));
    expect(panel.bottom, lessThanOrEqualTo(800));
    expect(panel.bottom, lessThanOrEqualTo(anchor.dy), reason: '底部放不下时应翻到按钮上方');
    expect(tester.takeException(), isNull);
  });

  testWidgets('挂在真实 HomeBottomBar 左状态区里：面板完整可见、位于栏上方', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
                  items: const [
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
                  ],
                  selectedIndex: 0,
                  onSelected: (_) {},
                  quality: GlassQuality.standard,
                  leftActions: const [
                    Icon(Icons.lock_rounded, size: 36),
                    SizedBox(
                      width: 36,
                      height: 56,
                      child: SyncStatusButton(size: 36),
                    ),
                  ],
                  rightActions: const [Icon(Icons.power_settings_new_rounded, size: 36)],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final buttonRect = tester.getRect(find.byType(SyncStatusButton));
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
    final panel = find.ancestor(
      of: find.text('设置'),
      matching: find.byType(GlassContainer),
    );
    expect(panel, findsOneWidget);
    final rect = tester.getRect(panel);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(1280));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(buttonRect.top), reason: '面板应贴在底栏上方，不越出窗口底部');
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶部状态栏右侧的同步按钮：仍向下展开、右缘对齐', (tester) async {
    const anchor = Offset(1000, 16);
    final panel = await openPanel(tester, anchor);
    expect(panel.top, greaterThanOrEqualTo(16 + 56), reason: '上方时仍应向下展开');
    expect(panel.right, lessThanOrEqualTo(1280));
    expect(panel.left, greaterThanOrEqualTo(0));
    expect(panel.right, closeTo(anchor.dx + 36, 1), reason: '靠右侧时右缘对齐按钮');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗口下同样不越出左右边界', (tester) async {
    final panel = await openPanel(tester, const Offset(500, 700), size: const Size(560, 800));
    expect(panel.left, greaterThanOrEqualTo(0));
    expect(panel.right, lessThanOrEqualTo(560));
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.bottom, lessThanOrEqualTo(800));
    expect(tester.takeException(), isNull);
  });
}
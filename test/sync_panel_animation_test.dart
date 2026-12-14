import 'package:class_score/pages/core/sync_status_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 同步浮窗的展开/收起过渡。
void main() {
  Future<void> pumpButton(WidgetTester tester, {bool disableAnimations = false}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: const Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: SizedBox(width: 36, height: 56, child: SyncStatusButton()),
            ),
          ),
        ),
      ),
    );
  }

  ScaleTransition panelScale(WidgetTester tester) => tester.widget<ScaleTransition>(
        find.byKey(const ValueKey<String>('sync-panel-scale')),
      );

  FadeTransition panelFade(WidgetTester tester) => tester.widget<FadeTransition>(
        find.byKey(const ValueKey<String>('sync-panel-fade')),
      );

  testWidgets('展开不是瞬时出现：从小放大并渐显，结束后到达 1', (tester) async {
    await pumpButton(tester);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pump();
    expect(find.text('设置'), findsOneWidget, reason: '第一帧面板已挂载但应处于过渡起点');
    expect(panelScale(tester).scale.value, lessThan(1.0));
    expect(panelFade(tester).opacity.value, lessThan(1.0));

    await tester.pump(const Duration(milliseconds: 80));
    final midScale = panelScale(tester).scale.value;
    final midOpacity = panelFade(tester).opacity.value;
    expect(midScale, greaterThan(0.92));
    expect(midScale, lessThan(1.0));
    expect(midOpacity, greaterThan(0.0));
    expect(midOpacity, lessThan(1.0));

    await tester.pumpAndSettle();
    expect(panelScale(tester).scale.value, 1.0);
    expect(panelFade(tester).opacity.value, 1.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收起先播放反向动画，播完才移除面板', (tester) async {
    await pumpButton(tester);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('设置'), findsOneWidget, reason: '收起动画开始时面板还在');
    await tester.pump(const Duration(milliseconds: 70));
    expect(find.text('设置'), findsOneWidget);
    expect(panelFade(tester).opacity.value, lessThan(1.0));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsNothing);
  });

  testWidgets('收起动画途中再次点开：继续展开，不会被迟到的 hide 摘掉', (tester) async {
    await pumpButton(tester);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);
    expect(panelScale(tester).scale.value, 1.0);
    expect(panelFade(tester).opacity.value, 1.0);
  });

  testWidgets('系统开启减少动效时直接显示（不残留 0 透明度面板）', (tester) async {
    await pumpButton(tester, disableAnimations: true);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pump();
    expect(find.text('设置'), findsOneWidget);
    expect(panelFade(tester).opacity.value, 1.0);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('设置'), findsNothing);
  });
}
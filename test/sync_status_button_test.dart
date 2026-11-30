import 'package:class_score/pages/core/home_status_bar.dart';
import 'package:class_score/pages/core/status_bar_layout.dart';
import 'package:class_score/pages/core/sync_status_button.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Future<void> _pump(
  WidgetTester tester, {
  required bool isUnlocked,
  bool? showSyncButton,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ChangeNotifierProvider<PersonalizationProvider>(
      create: (_) => PersonalizationProvider(),
      child: MaterialApp(
        home: Scaffold(
          body: HomeStatusBar(
            isUnlocked: isUnlocked,
            currentCourseName: '语文',
            onUnlock: () {},
            onShowUsbKey: () {},
            onLock: () {},
            showSyncButton: showSyncButton,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('未配置同步时状态栏不出现同步按钮', (tester) async {
    // 单例默认未配置（测试进程里没有 sync_config）。
    await _pump(tester, isUnlocked: true, showSyncButton: false);
    expect(find.byType(SyncStatusButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('配置好之后才显示同步按钮，且收起时只有图标没有文字', (tester) async {
    await _pump(tester, isUnlocked: true, showSyncButton: true);

    expect(find.byType(SyncStatusButton), findsOneWidget);

    // 收起态：只有图标，没有「同步」之类的文字标签
    final button = find.byType(SyncStatusButton);
    expect(
      find.descendant(of: button, matching: find.byType(Text)),
      findsNothing,
      reason: '不点的时候应该只是一个图标，不占文字',
    );
    expect(
      find.descendant(of: button, matching: find.byType(Icon)),
      findsOneWidget,
    );

    // 高度与胶囊一致（贴在胶囊内的按钮行里）
    expect(tester.getSize(button).height, StatusBarMetrics.height);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击展开面板，能看到状态与操作，再点收起', (tester) async {
    await _pump(tester, isUnlocked: true, showSyncButton: true);

    expect(find.text('多端同步'), findsNothing);
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();

    // 面板展开：出现标题与至少一个动作
    expect(find.textContaining('多端同步'), findsWidgets);
    expect(find.text('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsNothing);
  });
}

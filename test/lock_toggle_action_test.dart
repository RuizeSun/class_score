import 'package:class_score/pages/core/bar_icon_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 底部栏「锁按钮二合一」回归：同一时刻只有一枚锁形图标，且它同时表达
/// 状态并执行对应动作（已锁点击解锁、已解锁点击上锁）。
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required bool isUnlocked,
    required VoidCallback onUnlock,
    required VoidCallback onLock,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: LockToggleAction(
              isUnlocked: isUnlocked,
              onUnlock: onUnlock,
              onLock: onLock,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('已锁定：只显示一枚红色闭锁，点击触发解锁', (tester) async {
    var unlocked = 0;
    var locked = 0;
    await pump(
      tester,
      isUnlocked: false,
      onUnlock: () => unlocked++,
      onLock: () => locked++,
    );
    expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
    expect(find.byIcon(Icons.lock_open_rounded), findsNothing);
    expect(find.byIcon(Icons.key_rounded), findsNothing);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('已锁定'));
    expect(tooltip.message, contains('解锁'));
    await tester.tap(find.byType(LockToggleAction));
    expect(unlocked, 1);
    expect(locked, 0);
  });

  testWidgets('已解锁：只显示一枚绿色开锁，点击触发上锁', (tester) async {
    var unlocked = 0;
    var locked = 0;
    await pump(
      tester,
      isUnlocked: true,
      onUnlock: () => unlocked++,
      onLock: () => locked++,
    );
    expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);
    expect(find.byIcon(Icons.lock_rounded), findsNothing);
    final icon = tester.widget<Icon>(find.byIcon(Icons.lock_open_rounded));
    expect(icon.color, Colors.green.shade700);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('已解锁'));
    expect(tooltip.message, contains('上锁'));
    await tester.tap(find.byType(LockToggleAction));
    expect(locked, 1);
    expect(unlocked, 0);
  });

  testWidgets('锁图标是按钮（InkWell 可点），不是纯状态指示', (tester) async {
    await pump(tester, isUnlocked: false, onUnlock: () {}, onLock: () {});
    final ink = tester.widget<InkWell>(
      find.descendant(of: find.byType(LockToggleAction), matching: find.byType(InkWell)),
    );
    expect(ink.onTap, isNotNull);
  });
}
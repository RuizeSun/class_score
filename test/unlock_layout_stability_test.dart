// 解锁面板输入过程中的布局稳定性（2026-12-14）。
//
// 解锁卡片按底部锚定（胶囊栏在底部时）。此前 PIN 错误文案是按需插入的：
// 错误出现卡片变高向上长、下一次按键清错卡片变矮向下缩，整个键盘跟着跳。
// 这里守卫：错误出现 / 清除时，按键与卡片的位置和高度都不变。
import 'package:class_score/pages/core/unlock_page.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const String _correctPin = '123456';

class _FakeAuthProvider extends AuthProvider {
  String? _error;

  @override
  String? get errorMessage => _error;

  @override
  void clearError() {
    _error = null;
    notifyListeners();
  }

  @override
  Future<bool> unlock(String pin) async {
    if (pin == _correctPin) {
      _error = null;
      notifyListeners();
      return true;
    }
    _error = 'PIN 码错误';
    notifyListeners();
    return false;
  }
}

Future<void> _openPanel(WidgetTester tester, _FakeAuthProvider auth) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: auth),
        ChangeNotifierProvider<PersonalizationProvider>(
          create: (_) => PersonalizationProvider(),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showUnlockOverlay(
                  context,
                  barRect: const Rect.fromLTWH(16, 800 - 16 - 56, 1280 - 32, 56),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

Future<void> _tapDigit(WidgetTester tester, String digit) async {
  await tester.tap(find.widgetWithText(GlassActionButton, digit));
  await tester.pump();
}

Future<void> _enterWrongPin(WidgetTester tester) async {
  for (final d in '111111'.split('')) {
    await _tapDigit(tester, d);
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('PIN 错后重按：键盘不随错误文案出现/消失而上下跳', (tester) async {
    final auth = _FakeAuthProvider();
    await _openPanel(tester, auth);

    final keyFinder = find.widgetWithText(GlassActionButton, '5');
    final cardFinder = find.byType(UnlockPage);
    final restKey = tester.getRect(keyFinder);
    final restCard = tester.getRect(cardFinder);

    // 输错 6 位：错误文案出现，卡片与键盘都不应移动。
    await _enterWrongPin(tester);
    expect(auth.errorMessage, isNotNull);
    expect(find.text('PIN 码错误'), findsOneWidget);
    expect(tester.getRect(keyFinder), restKey, reason: '错误文案出现时键盘不应移动');
    expect(tester.getRect(cardFinder), restCard, reason: '错误文案出现时卡片高度不应变化');

    // 再次按键：clearError 触发重建，错误文案消失，键盘仍不应移动。
    await _tapDigit(tester, '5');
    expect(auth.errorMessage, isNull);
    expect(find.text('PIN 码错误'), findsNothing);
    expect(tester.getRect(keyFinder), restKey, reason: '错误文案清除时键盘不应移动');
    expect(tester.getRect(cardFinder), restCard, reason: '错误文案清除时卡片高度不应变化');
  });
}
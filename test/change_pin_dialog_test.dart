import 'package:class_score/pages/settings/pin_dialogs.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _MemoryAuth extends AuthProvider {
  String pin = '123456';

  @override
  bool verifyPin(String candidate) => candidate == pin;

  @override
  Future<bool> changePin(String currentPin, String newPin) async {
    if (currentPin != pin) return false;
    if (newPin.length != 6) return false;
    pin = newPin;
    return true;
  }
}

Future<void> _enterPin(WidgetTester tester, String digits) async {
  for (final d in digits.split('')) {
    await tester.tap(find.text(d));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('修改 PIN 对话框：当前 PIN 错误会提示，三步走完后 PIN 生效', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = _MemoryAuth();
    await tester.pumpWidget(
      ChangeNotifierProvider<AuthProvider>.value(
        value: auth,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showChangePinDialog(context),
                  child: const Text('修改'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    expect(find.text('修改解锁 PIN'), findsOneWidget);

    // 1) 当前 PIN 输错 → 报错并清空，仍在第一步
    await _enterPin(tester, '000000');
    expect(find.text('当前 PIN 不正确，请重试'), findsOneWidget);
    expect(auth.pin, '123456');

    // 2) 当前 PIN 正确 → 新 PIN
    await _enterPin(tester, '123456');
    expect(find.text('请输入新的 6 位 PIN'), findsOneWidget);

    // 3) 两次不一致 → 退回第一步重输
    await _enterPin(tester, '654321');
    expect(find.text('请再次输入新 PIN'), findsOneWidget);
    await _enterPin(tester, '111111');
    expect(find.text('两次输入的新 PIN 不一致，请重新输入'), findsOneWidget);
    expect(find.text('请输入新的 6 位 PIN'), findsOneWidget);
    expect(auth.pin, '123456');

    // 4) 两次一致 → 修改成功并关闭对话框
    await _enterPin(tester, '654321');
    await _enterPin(tester, '654321');
    expect(auth.pin, '654321');
    expect(find.text('修改解锁 PIN'), findsNothing);
  });
}

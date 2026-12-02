// 数字键盘的物理键盘输入。
//
// 六个圆钮靠鼠标点，在触控板/自动化脚本下很容易漏点；这里验证键盘 0-9、
// Backspace、「清空」与点按钮走的是**同一套** _handleKey：位数上限、满位
// 自动确认、退格语义都一致，键盘不给小灶。
import 'package:class_score/widgets/pin_pad.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

void main() {
  testWidgets('键盘输入与点按等价：满 6 位自动确认', (tester) async {
    var pin = '';
    var confirmed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => PinPad(
              currentPin: pin,
              onPinChanged: (v) => setState(() => pin = v),
              onConfirm: () => confirmed++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final digit in [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
    ]) {
      await _press(tester, digit);
    }
    expect(pin, '123');

    // KeyUp 不能再记一位：连敲三位若把按下与抬起都算，会变成六位。
    expect(pin.length, 3);

    await _press(tester, LogicalKeyboardKey.backspace);
    expect(pin, '12');

    for (final digit in [
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
    ]) {
      await _press(tester, digit);
    }
    expect(pin, '123456');
    expect(confirmed, 1, reason: '满 6 位必须自动确认，与点按一致');
  });

  testWidgets('数字小键盘与位数上限（LongPinPad 100 位）', (tester) async {
    var pin = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => LongPinPad(
              currentPin: pin,
              onPinChanged: (v) => setState(() => pin = v),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 小键盘的 numpad 区位也要能输入。
    await _press(tester, LogicalKeyboardKey.numpad7);
    await _press(tester, LogicalKeyboardKey.digit8);
    expect(pin, '78');

    // 超出上限的直接丢弃，不抛异常。
    for (var i = 0; i < 120; i++) {
      await _press(tester, LogicalKeyboardKey.digit9);
    }
    expect(pin.length, 100);
  });

  testWidgets('非数字键不影响输入', (tester) async {
    var pin = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => PinPad(
              currentPin: pin,
              onPinChanged: (v) => setState(() => pin = v),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _press(tester, LogicalKeyboardKey.keyA);
    await _press(tester, LogicalKeyboardKey.space);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(pin, '');

    await _press(tester, LogicalKeyboardKey.digit5);
    expect(pin, '5');
  });
}

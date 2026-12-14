import 'package:class_score/pages/core/home_bottom_bar.dart';
import 'package:class_score/widgets/app_message.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 底部消息提示（评分完成 / 检查更新 / 各种操作结果）：
/// 必须是液态玻璃 toast，且浮在 dock 栏上方，不能盖住导航胶囊。
void main() {
  testWidgets('showAppToast 弹玻璃 toast，底边让开 dock 栏高度', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    showAppToast(context, message: '评分完成，成功录入 1 条记录'),
                child: const Text('弹提示'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('弹提示'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('评分完成，成功录入 1 条记录'), findsOneWidget);
    // 走的是玻璃 toast，不是 Material SnackBar
    expect(find.byType(GlassToast), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // 位置：toast 的底边在 dock 栏顶部（窗口底 800 - (inset 16 + 高 56) = 728）之上
    final rect = tester.getRect(find.byType(GlassToast));
    const dockTop = 800 - (HomeBottomBar.barHeight + HomeBottomBar.inset);
    expect(
      rect.bottom,
      lessThanOrEqualTo(dockTop.toDouble() + 0.5),
      reason: 'toast(${rect.bottom}) 不能压在 dock 栏(顶边 $dockTop)上',
    );
  });
}

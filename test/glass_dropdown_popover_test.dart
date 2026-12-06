import 'package:class_score/widgets/glass_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 下拉框的行为守卫。
///
/// 实现一度从 `MenuAnchor` 换成 `GlassPopover`（为了弹簧开场动画和柔和外沿
/// 阴影），用户看过真机后要求「回滚下拉框的改动」，现已回到 `MenuAnchor` 承载
/// + 玻璃面板。所以这里不断言「用哪种承载」也不断言「必须有开场动画」，只钉住
/// 与实现无关的行为：选项能出来、能选、选完浮层收起、禁用态不展开。改实现时
/// 这些必须一直绿。
Widget _host(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: Center(child: SizedBox(width: 260, child: child)),
    ),
  );
}

Widget _dropdown({ValueChanged<String?>? onChanged}) {
  return GlassDropdownField<String>(
    initialValue: 'a',
    items: const [
      DropdownMenuItem(value: 'a', child: Text('甲')),
      DropdownMenuItem(value: 'b', child: Text('乙')),
      DropdownMenuItem(value: 'c', child: Text('丙')),
    ],
    onChanged: onChanged ?? (_) {},
  );
}

void main() {
  testWidgets('关闭态只显示当前选中项', (tester) async {
    await tester.pumpWidget(_host(_dropdown()));
    await tester.pumpAndSettle();

    expect(find.byType(GlassDropdownField<String>), findsOneWidget);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsNothing);
  });

  testWidgets('展开后列出全部选项', (tester) async {
    await tester.pumpWidget(_host(_dropdown()));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(GlassDropdownField<String>));
    await tester.pumpAndSettle();

    expect(find.text('乙'), findsOneWidget);
    expect(find.text('丙'), findsOneWidget);
  });

  testWidgets('选中一项：回调收到值、浮层收起', (tester) async {
    String? picked;
    await tester.pumpWidget(_host(_dropdown(onChanged: (v) => picked = v)));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(GlassDropdownField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('丙'));
    await tester.pumpAndSettle();

    expect(picked, 'c');
    expect(find.text('丙'), findsOneWidget);
    expect(find.text('乙'), findsNothing);
  });

  testWidgets('禁用态（onChanged 为 null）不会展开', (tester) async {
    await tester.pumpWidget(
      _host(
        GlassDropdownField<String>(
          initialValue: 'a',
          items: const [
            DropdownMenuItem(value: 'a', child: Text('甲')),
            DropdownMenuItem(value: 'b', child: Text('乙')),
          ],
          onChanged: null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(GlassDropdownField<String>));
    await tester.pumpAndSettle();
    expect(find.text('乙'), findsNothing);
  });
}

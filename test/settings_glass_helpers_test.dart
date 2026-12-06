import 'package:class_score/pages/settings/settings_glass.dart';
import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 设置页共用玻璃组件的冒烟测试。
///
/// 这些组件替代了 `AlertDialog` / `SnackBar` / `ListTile`，一旦布局有界性
/// 出问题（`GlassContainer` 不像 Material 那样兜底），表现会是运行时的
/// 「unbounded height」红屏而不是编译错误——所以这里把它们真的挂起来跑一遍。
Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('SettingsGroupCard 自动插分隔线，不出现双线', (tester) async {
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 420,
            child: SettingsGroupCard(
              header: '数据',
              footer: '说明文字',
              children: [
                GlassListTile(title: const Text('第一行'), onTap: () {}),
                GlassListTile(title: const Text('第二行'), onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('数据'), findsOneWidget);
    expect(find.text('第一行'), findsOneWidget);
    expect(find.text('第二行'), findsOneWidget);
    // 两行之间应当恰好一条 GlassDivider（组件自动插入），不能是 Material 的
    // Divider，也不能是两条叠在一起。
    expect(find.byType(GlassDivider), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'Divider',
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmSettings 确认返回 true、取消返回 false', (tester) async {
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => Center(
            child: GlassActionButton(
              onPressed: () async {
                final ok = await confirmSettings(
                  context,
                  title: '确认清除',
                  message: '此操作不可恢复。',
                  confirmLabel: '清除',
                  destructive: true,
                );
                pendingResult = ok;
              },
              child: const Text('触发'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    expect(find.text('确认清除'), findsOneWidget);
    expect(find.text('此操作不可恢复。'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(pendingResult, isFalse);
    expect(find.text('确认清除'), findsNothing);

    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(pendingResult, isTrue);
  });

  testWidgets('showGlassPanel 里放 Flexible 列表不会出现无界高度异常', (tester) async {
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => Center(
            child: GlassActionButton(
              onPressed: () => showGlassPanel<void>(
                context,
                maxWidth: 520,
                builder: (ctx) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(20, 18, 20, 8),
                      child: Text('成员列表'),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        child: SettingsGroupCard(
                          margin: const EdgeInsets.symmetric(horizontal: 12),
                          children: [
                            for (var i = 0; i < 30; i++)
                              GlassListTile(title: Text('成员 $i')),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: GlassActionButton(
                          onPressed: () =>
                              Navigator.of(ctx, rootNavigator: true).pop(),
                          child: const Text('关闭'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('成员列表'), findsOneWidget);
    expect(find.text('成员 0'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('成员列表'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showSettingsMessage 弹出玻璃 toast，不碰 ScaffoldMessenger', (tester) async {
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => Center(
            child: GlassActionButton(
              onPressed: () =>
                  showSettingsMessage(context, message: '已保存'),
              child: const Text('提示'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('提示'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已保存'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });
}

/// 供 [confirmSettings] 回调写入，避免在闭包里做断言。
bool? pendingResult;

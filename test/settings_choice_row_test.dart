import 'package:class_score/pages/settings/settings_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 「点一行弹出若干选项」的选择行守卫。
///
/// 用户反馈原话：「为什么选择的动画会收缩整个设置项，不应该是图三那样的吗」。
/// 旧实现把**整行**当成 `GlassMenu` 的触发器——液态变形是把触发器那块 blob
/// 本身收缩/展开成面板的，于是每次开菜单，整行先缩成一小块、再淡出，标题跟着
/// 一起没了。
///
/// 现在变形源是行尾一个 0×0 的锚点，行只负责 onTap。这一组断言钉的就是
/// 「开合过程中行本身不动」——这正是当初被做坏的那件事，而它既不会编译失败，
/// 也不会有别的测试报红。
Widget _host({ValueChanged<int>? onChanged, bool enabled = true}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 1000,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SettingsGroupCard(
              children: [
                SettingsChoiceRow<int>(
                  icon: Icons.swap_vert,
                  title: '更新源顺序',
                  subtitle: '优先 Gitee，失败再用 GitHub',
                  value: 1,
                  options: const [1, 2, 3],
                  labelOf: (v) => '选项$v',
                  onChanged: onChanged ?? (_) {},
                  menuWidth: 300,
                  enabled: enabled,
                ),
                SettingsChoiceRow<int>(
                  icon: Icons.lock_clock,
                  title: '自动回锁间隔',
                  subtitle: '解锁后 5 分钟自动上锁',
                  value: 2,
                  options: const [1, 2, 3],
                  labelOf: (v) => '回锁$v',
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// 桌面窗口尺寸：这一行在 1000pt 宽的设置卡里，默认的 800×600 测试视口装不下，
/// 点击点会落到视口外（flutter_test 会为此报 hit-test 警告）。
void _useDesktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1100, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _row() => find.widgetWithText(GlassListTile, '更新源顺序');

void main() {
  testWidgets('展开选项面板时整行不变形：位置不动、也不淡出', (tester) async {
    _useDesktopViewport(tester);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    final before = tester.getRect(_row());
    await tester.tap(_row());
    await tester.pump();

    // 逐帧走完展开动画：任何一帧都不许把行缩掉/淡掉
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getRect(_row()),
        before,
        reason: '展开过程中行被液态变形带走了（第 $i 帧）',
      );
      final faded = tester
          .widgetList<Opacity>(
            find.ancestor(of: _row(), matching: find.byType(Opacity)),
          )
          .map((w) => w.opacity)
          .where((o) => o < 1.0);
      expect(faded, isEmpty, reason: '展开过程中行被淡出（第 $i 帧）');
    }

    // 面板确实出来了
    expect(find.text('选项2'), findsOneWidget);
  });

  testWidgets('面板挂在行的下沿、与行右边缘对齐，不盖住左侧标题', (tester) async {
    _useDesktopViewport(tester);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    final row = tester.getRect(_row());
    await tester.tap(_row());
    await tester.pumpAndSettle();

    final items = find.byType(GlassMenuItem);
    expect(items, findsNWidgets(3));
    final first = tester.getRect(items.first);
    final last = tester.getRect(items.last);

    expect(first.top, greaterThanOrEqualTo(row.bottom),
        reason: '面板要从行的下沿往下长，不能压在行上');
    expect(last.right, lessThanOrEqualTo(row.right),
        reason: '面板右侧不能超出行的右边缘（撑出设置卡外）');
    expect(first.left, greaterThan(row.left),
        reason: '面板要挂在行尾，不该横向盖住左侧的图标与标题');
  });

  testWidgets('再点一次收起；选中一项回调收到值并收起', (tester) async {
    int? picked;
    await tester.pumpWidget(_host(onChanged: (v) => picked = v));
    await tester.pumpAndSettle();

    await tester.tap(_row());
    await tester.pumpAndSettle();
    expect(find.text('选项3'), findsOneWidget);

    // 面板打开时铺着一层全屏遮罩，第二下点行实际落在遮罩上——那正是
    // 原生菜单的行为：点外面（含自己那一行）就收起。
    await tester.tap(_row(), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('选项3'), findsNothing, reason: '再点一次应当收起面板');

    await tester.tap(_row());
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项3'));
    await tester.pumpAndSettle();
    expect(picked, 3);
    expect(find.text('选项3'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('禁用态（enabled=false）不展开', (tester) async {
    _useDesktopViewport(tester);
    await tester.pumpWidget(_host(enabled: false));
    await tester.pumpAndSettle();

    // 禁用行没有 onTap，命中测试里本来就没有它——这正是「点不动」，
    // 所以这里要显式关掉 warnIfMissed。
    await tester.tap(_row(), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('选项2'), findsNothing);
  });
}
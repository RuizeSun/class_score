import 'package:class_score/widgets/glass_buttons.dart';
import 'package:class_score/widgets/glass_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 性能红线守卫。
///
/// HANDOFF.md 第 32 行的红线：**成排控件 blur 必须为 0**（blur > 0 会为每个
/// 控件 push 一层 `BackdropFilterLayer`，等于拷一遍整窗画面——低配一体机
/// （i3 / 4GB）上直接掉帧），但 frost 不能一起关（否则玻璃面退化成「外圈描边
/// + 一层纯色底」两个图层，按下时会错开）。
///
/// 浮层是这条红线唯一的例外：一屏最多同时存在一个。
void main() {
  test('成排控件：blur = 0 且 frost > 0', () {
    expect(denseGlassButtonSettings.blur, 0);
    expect(denseGlassButtonSettings.frost, greaterThan(0));
    expect(fieldGlassSettingsForTest.blur, 0);
    expect(fieldGlassSettingsForTest.frost, greaterThan(0));
  });

  test('浮层：允许 blur > 0，并且自带柔和外沿阴影', () {
    // shadowElevation > 0 → GlassShadow.scaled() 生成两层 6%/2% 黑的软投影，
    // 并被反向裁掉内侧。旧的 MenuAnchor 面板没有这个，只有 Material 自己画的
    // 一块深色矩形（用户报的「阴影不对」）。
    expect(overlayGlassSettings.blur, greaterThan(0));
    expect(overlayGlassSettings.shadowElevation, greaterThan(0));
  });

  // 2026-12-20 P1：库的 `_withoutNativeMaterial` 原来无条件把 blur 抬到
  // `max(blur, frost × 0.25)`，让上面「blur: 0」的轻玻璃在 standard 档仍被
  // 算成 blur = 1.5 → 每个控件照样 push 一层 BackdropFilterLayer（实测查询页
  // 常驻 39–42 个层，低配虚拟机上滚动只有约 9.6 fps）。本地 fork 已改为
  // blur = 0 时保持 0；这里直接对真实渲染路径里 LightweightLiquidGlass 拿到
  // 的 settings 做断言，防止以后升级库 / 改回 override 时把抬升带回来。
  testWidgets('标准档：blur: 0 的轻玻璃传给着色器的 blur 仍为 0（不被 frost 抬升）',
      (tester) async {
    Future<List<LightweightLiquidGlass>> pumpGlass(
      LiquidGlassSettings settings,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: AdaptiveGlass(
                shape: const LiquidRoundedSuperellipse(borderRadius: 12),
                settings: settings,
                quality: GlassQuality.standard,
                child: const SizedBox(width: 80, height: 40),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester
          .widgetList<LightweightLiquidGlass>(
            find.byType(LightweightLiquidGlass),
          )
          .toList();
    }

    final dense = await pumpGlass(denseGlassButtonSettings);
    expect(dense, isNotEmpty, reason: '轻玻璃按钮应走 LightweightLiquidGlass 标准档路径');
    for (final widget in dense) {
      expect(
        widget.settings?.blur,
        0,
        reason: 'blur: 0 的轻玻璃必须原样保持 0，否则每个控件都会 push 一层 BackdropFilterLayer',
      );
      // frost 仍然要留着：rimLight / bodyShade 的映射与 frost 字段本身不能被顺手清掉。
      expect(widget.settings?.frost, greaterThan(0));
    }

    final field = await pumpGlass(fieldGlassSettingsForTest);
    expect(field, isNotEmpty);
    for (final widget in field) {
      expect(widget.settings?.blur, 0, reason: '下拉框 / 输入框等成排控件同样必须保持 blur = 0');
    }

    // 对照：显式 blur > 0 的玻璃（状态栏、解锁卡片、浮层、底栏）必须保留真实模糊。
    final blurred = await pumpGlass(glassButtonSettings);
    expect(blurred, isNotEmpty);
    expect(
      blurred.any((widget) => (widget.settings?.blur ?? 0) > 0),
      isTrue,
      reason: '显式 blur > 0 的玻璃不能被这次修复误伤',
    );
  });
}

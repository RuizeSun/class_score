import 'package:class_score/widgets/glass_buttons.dart';
import 'package:class_score/widgets/glass_controls.dart';
import 'package:flutter_test/flutter_test.dart';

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
}

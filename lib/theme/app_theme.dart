import 'package:flutter/material.dart';

/// 全站页面底色的唯一来源。
///
/// 各页面的 `Scaffold` 默认不传 `backgroundColor`，用的就是 M3 的
/// `colorScheme.surface`（浅色随种子色，默认偏冷白、粉/红种子下偏暖）；
/// 设置页以前写死 iOS grouped 的 `#F2F2F7`，切进来会明显换一层底色。
/// 这里收成一个函数，凡是要显式画底色（含抽屉、二级页）的地方都走它。
Color appPageBackground(ColorScheme scheme) => scheme.surface;

/// 各 Tab 页面内容区的**顶部统一留白**。
///
/// 页面底部常驻一条悬浮玻璃导航栏（约 80pt 的让位），而顶部原本各页各写
/// 一套：评分页 16、统计页 16、设置页 16、仪表盘 24。结果第一行控件几乎
/// 贴着窗口上沿，上下留白一头轻一头重，视觉上「上面挤、下面空」。
///
/// 这里收成一个值：所有 Tab 的**首个内容块**顶部都用它，四栏切来切去时
/// 首行控件的纵向位置也不会跳。注意它只作用于滚动内容的顶部，不参与
/// 左右 gutter（水平边距各页仍按自身栅格走）。
const double appPageTopPadding = 28;

/// 把 `MaterialApp` 的「兜底文本样式」换成本应用的正文样式。
///
/// 坑在哪：`MaterialApp` 会向 `WidgetsApp` 传一份 `textStyle: _errorTextStyle`
/// （见 flutter/lib/src/material/app.dart），它是**调试用的醒目兜底样式**——
/// 红色、monospace 48pt、**黄色双下划线**。这份样式挂在 `Theme` **之外**，
/// 所以只有「不经过任何 `Material` 祖先」的 `Text` 才会吃到它。
///
/// 平时看不见，是因为 `Scaffold` 自带 `Material`。但 `Overlay` 里的内容
/// （Toast、悬浮提示）挂在 `Material` 之上，`Text` 又只设了 color/fontSize
/// 这类局部字段时，就会继续合并到这份兜底样式上——表现是「文字底下多了一条
/// 黄色下划线」，而红色与 48pt 又被局部的 color/fontSize 覆盖掉，于是看起来
/// 像「无缘无故的黄线」，很难和 `MaterialApp` 联系起来。
///
/// 修法是在 `MaterialApp.builder` 里统一声明一份正常样式。这个 builder 包在
/// `Navigator`（以及它下面的 `Overlay`）外面，所以所有浮层都继承了正确的
/// 兜底样式；`Material` 子树照旧用自己的 `DefaultTextStyle`，不受影响。
Widget appTextFallback(BuildContext context, Widget? child) {
  // 用 bodyMedium（M3 正文 14pt / onSurface）而不是 bodySmall 之类，
  // 保证「没写样式的文字」有个合理默认。
  final style = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
  return DefaultTextStyle(
    style: style,
    child: child ?? const SizedBox.shrink(),
  );
}

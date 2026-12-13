import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../widgets/motion.dart';
import 'home_nav_item.dart';

export 'home_nav_item.dart' show HomeNavItem;

/// 主窗口左侧的液态玻璃侧边栏：**收起时只有图标，鼠标移上去展开显示文字**。
///
/// ## 交互形制取自用户的参考，视觉参数取自本应用
///
/// 用户给的基准是他自己的主页（ruizesun.github.io）那一版侧栏，**可取的是交互**：
/// 一列浮在内容之上的玻璃，常态只有图标、悬停展开、面板压过内容而不挤布局。
/// 但那一版的视觉参数是给深色整屏网页调的——32/48 的大圆角、`scale(1.1)`
/// 的悬停放大、`0 25px 60px -12px` 的重投影、500ms 的慢过渡。整套搬进这个
/// 应用会和周围打架：
///
/// * 卡片是 16 圆角 + `0 4 10 / 5%` 的浅投影（dashboard_page 的 `_CardWidget`）；
/// * 顶部状态栏是胶囊、四周留 16、投影是带主色的 12pt 柔光；
/// * 全局动效是 [AppMotion] 的 150 / 220 / 320ms + `easeOutCubic`。
///
/// 所以这里只留形制，数字全部改成与应用同一套刻度：圆角 18（夹在卡片 16 与
/// 状态栏 20 之间）、行高 44、投影 `0 6 14 / 6%`、展开走 [AppMotion.slow]。
/// **不做悬停放大**：全应用没有任何一处悬停会缩放，卡片和状态栏都不会，
/// 缩放会让侧栏读成「另一个网站」；而且面板左缘只离窗口 8pt，放大就会顶出去。
///
/// ## 选中态必须看得见
///
/// 之前用过「白色静止胶囊」，在这个近白页面上实测选中与未选中只差十几个色阶，
/// 用户看到的就是「没有选中」。现在胶囊染主色（`scheme.primary` 低透明度），
/// 与全应用的强调色同源，也顺便跟着用户选的种子色走。
///
/// ## 拖动时要有液态玻璃动效
///
/// 早先只有「按下 → 厚度拉满」这一下，指针在栏内滑动时什么都不发生，读起来是
/// 死的。现在按库里 `GlassTabBar` 的那套做：`VelocitySpringBuilder` 给位置弹簧
/// 与速度，`AnimatedGlassIndicator` 拿这个速度做果冻形变（压扁 + 垂直拉伸），
/// 松手按速度甩到最近一项。厚度在「按住 / 正在拖 / 弹簧未落定」三种情况下为 1，
/// 胶囊才溶成真正的玻璃透镜。
///
/// ## 为什么不再自己调玻璃
///
/// 前几版都是手写 magic number 去「模拟」液态玻璃，结果是纯色页上一块灰板。
/// 用户的原话：「你有现成的液态玻璃库为什么不用还自己去调」。现在面板 =
/// [GlassContainer] + `LiquidGlassSettings.ios26(context)`（库对着 iOS 原生
/// `glassEffect(.regular)` 标定出来的预设），只把预设的底色按主题混一点主色、
/// 再补一条暗描边（亮色页上没有它面板边缘会糊进背景）。
///
/// **不要用 `LiquidGlassSettings.ios27*`**：那条预设的 `paraxial` 光路在
/// Standard 档（Windows 默认）实测整窗白屏。
class HomeNavRail extends StatefulWidget {
  const HomeNavRail({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    required this.quality,
  });

  final List<HomeNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final GlassQuality quality;

  /// 侧栏为内容让出的横向空间。
  ///
  /// 只有这么多是**布局**占位；展开后的面板画在内容之上（见 HomePage 用
  /// Stack 承载），不会把页面挤窄。
  ///
  /// **必须 = [panelMargin] + [collapsedWidth]**：收起态外层的 SizedBox 只有
  /// 这么宽，减掉左留白就是面板能拿到的最大宽度；少一像素面板就被压窄，
  /// 行内固定开销（= 收起态内宽）随即溢出，调试版直接红屏。
  static const double railSpace = panelMargin + collapsedWidth;

  /// 面板左侧留白，与顶部状态栏的 16 取同一档的左缘。
  static const double panelMargin = 8;

  /// 收起态面板宽度。内宽 = 64 - 2×8 = 48，正好一个图标盒。
  static const double collapsedWidth = 64;

  /// 展开态面板宽度。内宽 184 = 48(图标盒) + 8(间距) + 128(文字)。
  static const double expandedWidth = 200;

  /// 面板内边距。
  static const double panelPaddingH = 8;
  static const double panelPaddingV = 8;

  /// 行高。44 是 iPadOS 侧栏的行高档位，也比卡片里的行更紧凑。
  static const double itemHeight = 44;

  /// 行间距。两行之间留 2，读起来是一列连续的条目而不是散开的按钮。
  static const double itemGap = 2;

  /// 图标盒宽度：等于收起态内宽（64 - 2×8 = 48），收起时图标天然居中。
  static const double iconBox = 48;

  /// 收起态面板圆角 = 宽度的一半，即**真正的胶囊**。
  ///
  /// 这才是 Liquid Glass 的形状语言：系统里浮在内容之上的玻璃条（标签栏、
  /// 浮动工具条、控件胶囊）两端都是半圆，没有「圆角矩形」这一档。参考实现
  /// 的 2.25rem 也正是这个意思——2.25rem = 36px，面板收起宽 72px，36 恰好是
  /// 一半。之前照着数字抄成 18，把胶囊抄成了圆角矩形，所以看着不像液态玻璃。
  static const double panelRadius = collapsedWidth / 2;

  /// 展开态圆角。
  ///
  /// 展开后宽 200、高不到 200，继续按一半取就成了一个纵向的大橄榄球，条目
  /// 会被挤在中央；所以这里放到 48——仍然远大于卡片的 16，读起来是同一族的
  /// 玻璃面，且与参考实现的 3rem(48) 一致。
  static const double expandedPanelRadius = 48;

  /// 选中胶囊圆角 = 行高的一半，同样是胶囊。
  static const double indicatorRadius = itemHeight / 2;

  /// 展开/收起时长与曲线：跟全应用的 [AppMotion] 一档，不用参考站的 500ms。
  static const Duration expandDuration = AppMotion.slow;
  static const Curve expandCurve = AppMotion.curve;

  static double panelHeightFor(int count) =>
      panelPaddingV * 2 +
      count * itemHeight +
      (count > 1 ? (count - 1) * itemGap : 0);

  /// 面板内可用于摆放行的竖向长度。
  static double innerHeightFor(int count) =>
      panelHeightFor(count) - panelPaddingV * 2;

  /// 选中项在 [-1, 1] 竖向对齐坐标里的位置。
  ///
  /// 与 [AnimatedGlassIndicator] 的 FractionallySizedBox 划分一致：n 项各占
  /// 1/n，首项 -1、末项 +1。
  static double alignmentFor(int index, int count) {
    if (count <= 1) return 0;
    final i = index.clamp(0, count - 1);
    return (i / (count - 1)) * 2 - 1;
  }

  /// 把面板内坐标（相对内容区顶部的 dy）换成 [-1, 1] 对齐值。
  ///
  /// 与 [AnimatedGlassIndicator] 一致：指示器高 = 内容高 / n，它自己的中心
  /// 只能跑 [h/2, inner-h/2] 这段，所以先减半高再归一化。
  static double alignmentForDy(double dy, int count) {
    if (count <= 1) return 0;
    final inner = innerHeightFor(count);
    final slot = inner / count;
    final travel = inner - slot;
    if (travel <= 0) return 0;
    final t = ((dy - slot / 2) / travel).clamp(0.0, 1.0);
    return t * 2 - 1;
  }

  /// 把面板内坐标换成行下标（命中用，等分切，不走上面的中心重映射）。
  static int indexForDy(double dy, int count) {
    if (count <= 0) return 0;
    final inner = innerHeightFor(count);
    if (inner <= 0) return 0;
    final i = (dy / inner * count).floor();
    return i.clamp(0, count - 1);
  }

  @override
  State<HomeNavRail> createState() => _HomeNavRailState();
}

class _HomeNavRailState extends State<HomeNavRail> {
  /// 鼠标是否在侧栏区域内：在则展开。
  bool _hovering = false;

  /// 指针是否按在面板上（按下即让胶囊变成玻璃透镜）。
  bool _down = false;

  /// 是否正在竖向拖动。
  bool _dragging = false;

  /// 指示器当前的 [-1, 1] 位置（拖动时跟手，松手由弹簧拉回目标）。
  double _align = 0;

  /// 面板内容区的 key，用来把全局坐标换成面板内坐标。
  final GlobalKey _panelKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _align = HomeNavRail.alignmentFor(
      widget.selectedIndex,
      widget.items.length,
    );
  }

  @override
  void didUpdateWidget(HomeNavRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.items.length != widget.items.length) {
      if (!_dragging) {
        _align = HomeNavRail.alignmentFor(
          widget.selectedIndex,
          widget.items.length,
        );
      }
    }
  }

  void _setHovering(bool value) {
    if (_hovering == value) return;
    setState(() => _hovering = value);
  }

  /// 全局坐标 → 面板内容区内的 dy；拿不到 render box 时返回 null。
  double? _localDy(Offset globalPosition) {
    final box = _panelKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.globalToLocal(globalPosition).dy;
  }

  void _onPointerDown() {
    if (_down) return;
    setState(() => _down = true);
  }

  void _onPointerUp() {
    if (!_down && !_dragging) return;
    setState(() {
      _down = false;
      _dragging = false;
    });
  }

  void _onDragStart(Offset globalPosition) {
    final dy = _localDy(globalPosition);
    setState(() {
      _dragging = true;
      if (dy != null) {
        _align = HomeNavRail.alignmentForDy(dy, widget.items.length);
      }
    });
  }

  void _onDragUpdate(Offset globalPosition) {
    final dy = _localDy(globalPosition);
    if (dy == null) return;
    setState(() {
      _dragging = true;
      _align = HomeNavRail.alignmentForDy(dy, widget.items.length);
    });
  }

  void _onDragEnd(DragEndDetails details, double target) {
    final count = widget.items.length;
    final rel = (_align + 1) / 2;
    var index = (rel * (count - 1)).round().clamp(0, count - 1);
    // 甩：快甩一下至少走一格，同库里 tab bar 的处理。
    final v = details.velocity.pixelsPerSecond.dy;
    const threshold = 700.0;
    if (v > threshold && index < count - 1) {
      index += 1;
    } else if (v < -threshold && index > 0) {
      index -= 1;
    }
    setState(() {
      _dragging = false;
      _down = false;
      _align = HomeNavRail.alignmentFor(index, count);
    });
    widget.onSelected(index);
  }

  void _onTapDown(Offset globalPosition) {
    final dy = _localDy(globalPosition);
    if (dy == null) return;
    final index = HomeNavRail.indexForDy(dy, widget.items.length);
    setState(
      () => _align = HomeNavRail.alignmentFor(index, widget.items.length),
    );
  }

  /// 面板玻璃：库的 iOS 26 原生预设 + 主题色。
  ///
  /// 预设的底色是纯白（`0x9EFBFBFF`），在浅色主题里会和卡片抢；这里把它与
  /// `scheme.surface` 混一档，再掺一点点主色，于是整块面板跟着用户选的种子色走，
  /// 和状态栏那条胶囊是同一族。
  LiquidGlassSettings _panelSettings(ColorScheme scheme, bool expanded) {
    final isDark = scheme.brightness == Brightness.dark;
    final base = LiquidGlassSettings.ios26(context);

    // 亮色页上玻璃「亮」起来的关键，是它比背景**更白**。
    //
    // 这里踩过一次：直接把 ios26 预设的白色底与主色混一档，实测面板中心
    // (238,241,247) 反而比页面 (248,249,255) 更暗——一块比背景更暗的玻璃
    // 读起来就是「灰板」。原生 light 外观的玻璃是往上提的，所以底色改成
    // 高不透明的白，主色只留一丝做色相呼应。
    final tint = isDark
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.10),
            base.glassColor,
          )
        : Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.03),
            const Color(0xF7FFFFFF),
          );

    return base.copyWith(
      glassColor: tint,
      // 白玻璃压在近白页上，全靠这条暗描边定形；给足才看得出边缘。
      rimShade: isDark ? 0.20 : 0.34,
      rimLight: 1.0,
      // 投影分两层：一层贴边的紧影定轮廓，一层大而软的托起浮层。
      // 整体仍比卡片重一档（卡片是 0 4 10 / 5%），因为侧栏是浮在内容之上的。
      shadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.10),
          blurRadius: expanded ? 20 : 14,
          offset: Offset(0, expanded ? 8 : 6),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.06),
          blurRadius: 4,
          offset: const Offset(0, 1),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final expanded = _hovering || _dragging;
    final count = widget.items.length;
    final panelWidth =
        expanded ? HomeNavRail.expandedWidth : HomeNavRail.collapsedWidth;
    final panelHeight = HomeNavRail.panelHeightFor(count);
    final target = HomeNavRail.alignmentFor(widget.selectedIndex, count);
    final duration = AppMotion.resolve(context, HomeNavRail.expandDuration);

    // 选中胶囊染主色，但要浅。
    //
    // 实测调过三档：0.22 在白玻璃上是一块 (195,204,216) 的灰蓝块，比图标还
    // 抢眼，整条栏读起来「脏」；0.15 又闷成脏灰。0.13 落在原生那点「玻璃后面
    // 透出主色」的量级上——看得见选中，又不会盖过图标本身。
    final indicatorColor = isDark
        ? Colors.white.withValues(alpha: 0.16)
        : scheme.primary.withValues(alpha: 0.13);

    return MouseRegion(
      // 悬停在**整条侧栏区域**上就展开：收起态面板很窄，若只在面板内触发，
      // 用户得瞄准才能展开。
      onEnter: (_) => _setHovering(true),
      onExit: (_) => _setHovering(false),
      child: SizedBox(
        // 悬停判定区：收起时只有留给内容的那 68pt（不挡内容点击）；一旦展开
        // 就跟着铺到面板整个宽度，否则指针移到展开出来的那半截会立刻触发
        // onExit，面板反复收放地抖。
        width: expanded
            ? HomeNavRail.panelMargin + HomeNavRail.expandedWidth
            : HomeNavRail.railSpace,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: HomeNavRail.panelMargin),
            child: AnimatedContainer(
              duration: duration,
              curve: HomeNavRail.expandCurve,
              width: panelWidth,
              height: panelHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 1. 玻璃面板。
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: GlassContainer(
                        padding: EdgeInsets.zero,
                        // 圆角跟着宽度走：收起是胶囊（= 宽/2），展开收到 48。
                        // 两者都由 AnimatedContainer 的 500ms 曲线带动，形状
                        // 会跟着宽度一起「长出来」，不会突变。
                        shape: LiquidRoundedSuperellipse(
                          borderRadius: expanded
                              ? HomeNavRail.expandedPanelRadius
                              : HomeNavRail.panelRadius,
                        ),
                        useOwnLayer: true,
                        allowElevation: true,
                        quality: widget.quality,
                        settings: _panelSettings(scheme, expanded),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                  // 1b. 描边：Standard 档必须自己画。
                  //
                  // 库文档写明「rimShade 轮廓、bodyShade、paraxial 透镜带都是
                  // premium-only」。Windows 上强制 standard 档（premium 会卡死
                  // 启动），于是设了 rimShade 也**一条边都不画**——白玻璃压在
                  // 近白页上，实测面板与背景只差 1 个色阶，整块糊掉。
                  // 这里按同一个超椭圆路径描一条极细的边把它定住。
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _PanelHairline(
                          radius: expanded
                              ? HomeNavRail.expandedPanelRadius
                              : HomeNavRail.panelRadius,
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.16)
                              : Colors.black.withValues(alpha: 0.10),
                        ),
                      ),
                    ),
                  ),
                  // 2. 手势层 + 选中指示器 + 行内容。
                  //
                  // 手势包在**内容区**上，用面板内坐标算位置，这样拖动时
                  // 指示器与行始终对齐（不受外层 padding 影响）。
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HomeNavRail.panelPaddingH,
                        vertical: HomeNavRail.panelPaddingV,
                      ),
                      child: Listener(
                        // 原始指针事件先于手势竞技场触发，按下当帧就能把
                        // 胶囊变成玻璃，不会等 drag 判定。
                        onPointerDown: (_) => _onPointerDown(),
                        onPointerUp: (_) => _onPointerUp(),
                        onPointerCancel: (_) => _onPointerUp(),
                        child: GestureDetector(
                          // 拖动跟手的判定区（面板内容区），测试与手势都对着它。
                          key: const ValueKey('nav-rail-track'),
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (d) => _onTapDown(d.globalPosition),
                          onTapUp: (d) {
                            final dy = _localDy(d.globalPosition);
                            if (dy == null) return;
                            widget.onSelected(
                              HomeNavRail.indexForDy(dy, count),
                            );
                          },
                          onVerticalDragStart: (d) =>
                              _onDragStart(d.globalPosition),
                          onVerticalDragUpdate: (d) =>
                              _onDragUpdate(d.globalPosition),
                          onVerticalDragEnd: (d) => _onDragEnd(d, target),
                          onVerticalDragCancel: () => setState(() {
                            _dragging = false;
                            _down = false;
                            _align = target;
                          }),
                          child: Stack(
                            key: _panelKey,
                            clipBehavior: Clip.none,
                            children: [
                              // 指示器：库的原生实现（含果冻形变）。
                              //
                              // **不能包 Positioned**：[AnimatedGlassIndicator]
                              // 的 build 自己返回 `Positioned.fill`，外面再套
                              // 一层会撞「parent data 来自多个 ParentDataWidget」
                              // 的断言，整页白屏。
                              _Indicator(
                                count: count,
                                target: target,
                                align: _align,
                                active: _down || _dragging,
                                quality: widget.quality,
                                indicatorColor: indicatorColor,
                              ),
                              // 行内容画在指示器之上。
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: ClipRect(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (var i = 0;
                                            i < count;
                                            i++) ...[
                                          if (i > 0)
                                            const SizedBox(
                                              height: HomeNavRail.itemGap,
                                            ),
                                          _RailTab(
                                            item: widget.items[i],
                                            selected:
                                                i == widget.selectedIndex,
                                            expanded: expanded,
                                            accent: scheme.primary,
                                            rest: scheme.onSurface
                                                .withValues(alpha: 0.55),
                                            duration: duration,
                                            onTap: () =>
                                                widget.onSelected(i),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 选中胶囊：库的 [AnimatedGlassIndicator]，外面套位置弹簧与厚度弹簧。
class _Indicator extends StatelessWidget {
  const _Indicator({
    required this.count,
    required this.target,
    required this.align,
    required this.active,
    required this.quality,
    required this.indicatorColor,
  });

  final int count;
  final double target;
  final double align;
  final bool active;
  final GlassQuality quality;
  final Color indicatorColor;

  @override
  Widget build(BuildContext context) {
    return VelocitySpringBuilder(
      value: align,
      springWhenActive: GlassSpring.interactive(),
      springWhenReleased: GlassSpring.snappy(
        duration: const Duration(milliseconds: 340),
      ),
      active: active,
      builder: (context, value, velocity, _) {
        // 厚度：按住、正在拖，或弹簧还没到位 → 1（玻璃透镜）；落定 → 0
        // （原生静止胶囊）。阈值 0.05 才能吃满减速尾巴。
        final moving = active || (value - target).abs() > 0.05;
        return SpringBuilder(
          spring: GlassSpring.snappy(
            duration: const Duration(milliseconds: 300),
          ),
          value: moving ? 1.0 : 0.0,
          builder: (context, thickness, _) {
            return AnimatedGlassIndicator(
              direction: Axis.vertical,
              itemCount: count,
              alignment: Alignment(0, value.clamp(-1.0, 1.0)),
              // 速度交给库做果冻形变：压扁 + 垂直拉伸，这就是「拖动时的
              // 液态玻璃动画」。
              velocity: velocity,
              thickness: thickness,
              quality: quality,
              indicatorColor: indicatorColor,
              // 胶囊靠这层极浅的影离开玻璃面（原生同样靠影定形）。
              shadows: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
              isBackgroundIndicator: false,
              // **必须为零**：指示器已经挂在「已经内缩过 panelPadding」的内容区
              // 里，再传一次就是双重内缩——槽位被压成 32×29.5，胶囊缩成一小块
              // 圆角方片，而不是跟着整行。
              padding: EdgeInsets.zero,
              // 不额外外扩。
              //
              // 库默认 8 是给「横向标签栏」用的：那里槽位比行高宽得多，外扩
              // 才看得出胶囊在动。这里的槽位就是 48×44，几乎正方，再外扩 8
              // 会顶满整个面板内宽，读起来是一条灰横杠而不是一枚选中块。
              expansion: EdgeInsets.zero,
              borderRadius: HomeNavRail.indicatorRadius,
              // 指示器同样不能用 ios27 的 paraxial 光路（Standard 档白屏），
              // 显式换成 iOS 26 那套透镜。
              settings: LiquidGlassSettings.ios26Indicator,
            );
          },
        );
      },
    );
  }
}

class _RailTab extends StatefulWidget {
  const _RailTab({
    required this.item,
    required this.selected,
    required this.expanded,
    required this.accent,
    required this.rest,
    required this.duration,
    required this.onTap,
  });

  final HomeNavItem item;
  final bool selected;
  final bool expanded;
  final Color accent;
  final Color rest;
  final Duration duration;

  /// 语义层的激活动作（读屏软件走这条，不走指针手势）。
  final VoidCallback onTap;

  @override
  State<_RailTab> createState() => _RailTabState();
}

class _RailTabState extends State<_RailTab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.selected ? widget.accent : widget.rest;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.item.label,
      // 行内容在 IgnorePointer 里（手势归外层的 GestureDetector），但语义
      // 节点必须自己能触发，否则读屏用户拿到的 Invoke 是空操作。
      onTap: widget.onTap,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: SizedBox(
          height: HomeNavRail.itemHeight,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.curve,
            decoration: BoxDecoration(
              // 悬停给一层极淡的主色（与卡片的悬停同一档）；选中行有自己的
              // 胶囊，不再叠。
              color: _hovered && !widget.selected && widget.expanded
                  ? widget.accent.withValues(alpha: 0.07)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(
                HomeNavRail.indicatorRadius,
              ),
            ),
            // 行的固定开销必须**正好等于**收起态内宽（64 - 2×8 = 48），
            // 否则收起态就是 RenderFlex overflow（调试版红屏）。所以只有图标盒
            // 是定宽的 48，文字放在 Expanded 里：收起时它拿 0 宽被 ClipRect
            // 裁掉，展开时自动拿到剩下的 128。
            child: Row(
              children: [
                // 图标盒：宽度固定等于收起态内宽，收起时天然居中。
                SizedBox(
                  width: HomeNavRail.iconBox,
                  child: Center(
                    child: Icon(
                      widget.selected
                          ? widget.item.selectedIcon
                          : widget.item.icon,
                      size: 20,
                      color: color,
                    ),
                  ),
                ),
                // 收起态：文字不换行、被面板边缘裁掉（读起来是被推开，而不是
                // 出现省略号）；同时淡出，避免边缘闪字。
                Expanded(
                  child: ClipRect(
                    child: AnimatedOpacity(
                      duration: widget.duration,
                      curve: AppMotion.curve,
                      opacity: widget.expanded ? 1 : 0,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 2, right: 8),
                        child: Text(
                          widget.item.label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.clip,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.1,
                            fontWeight: widget.selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: color,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
/// 面板外圈的 1px 描边（Standard 档下库不会画 rimShade）。
class _PanelHairline extends CustomPainter {
  const _PanelHairline({required this.radius, required this.color});

  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 与 LiquidRoundedSuperellipse 用同一个形状，描边才和玻璃面完全重合。
    final shape = LiquidRoundedSuperellipse(borderRadius: radius);
    final path = shape.getOuterPath(Offset.zero & size);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = color
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(_PanelHairline oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.color != color;
}
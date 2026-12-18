import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
// LiquidStretch（iOS 26 橡皮筋弹性）与 OffsetResistanceExtension（橡皮筋阻尼
// 曲线）都没有从主入口导出——1.19 的 barrel 把它们标成 internal utility
//（见 liquid_glass_widgets.dart 第 7 行注释）。但它们是库自己的实现
//（GlassTabBar 内部就在用），比自造公式可靠；直接引内部路径，升级库版本时
// 若路径变化会在这里编译报错，提醒重新对接。
import 'package:liquid_glass_widgets/src/engine/stretch.dart'
    show OffsetResistanceExtension;

import 'home_nav_item.dart';

/// 底部合并栏：**导航居中、状态图标分居左右**的一条液态玻璃胶囊。
///
/// ## 形制（2026-12-13 用户定稿）
///
/// 用户对前一版的意见：『navbar 的部分放到中间，状态显示都改成仅图标并分别
/// 摆放在左边和右边做一下平衡』『你能不能把下面整个bar做成液态玻璃质感的』。
/// 所以现在是：
///
/// ```text
/// [ 🔒 | ☁ ]            [ 主页 评分 查询 ]            [ 🔑 | ⏻ ]
///   左侧状态图标              居中导航                 右侧操作图标
/// ```
///
/// 三块都用 `Expanded` 等分，导航区在中间**真正居中**，左右两侧的图标组各自
/// 贴边——两侧间距因此天然相等，不靠手调 padding 去凑。
///
/// ## 位置模型：槽位下标，不是 [-1,1] 对齐值
///
/// 指示器的位置一律用「槽位下标」（第 0 项 = 0，第 1 项 = 1 …）。
/// 下标 ↔ 像素是线性映射（`x = (slot + 0.5) × 单项宽`），指针坐标换回来
/// 就是 `slot = dx / 单项宽 - 0.5`——**纯线性、无经验常数**，胶囊严格跟着
/// 指针走。
///
/// 早先误用库 `AnimatedGlassIndicator` 的 `alignment`（[-1,1]）：库把它交给
/// `FractionallySizedBox`，可达行程是 `(父宽 - 子宽)/2`，与「槽位下标」不是
/// 同一套参数化。实测拖到两端时**偏 25.3px**（中间恰好为 0），正是用户说的
/// 「不跟着鼠标走，有点偏移」。
///
/// ## 形状：宽 = 高 才是胶囊
///
/// `AnimatedGlassIndicator` 把指示器**永远铺满父级的 1/n**，槽位是 76×56
/// （整条轨道高），`radius` 取 28（= 高/2）时上下是半圆、左右仍是直边——
/// 读作「胖圆角矩形」。胶囊要求宽 = 高，所以这里改成自己算位置与尺寸：
/// 一枚 44×44 的正圆（`LiquidRoundedSuperellipse(radius = 22)`），玻璃材质
/// 仍走库的 [AdaptiveGlass]（同一套 iOS 26 透镜预设与 Standard 档渲染路径）。
class HomeBottomBar extends StatefulWidget {
  const HomeBottomBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    required this.quality,
    required this.leftActions,
    required this.rightActions,
  });

  final List<HomeNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final GlassQuality quality;

  /// 左侧状态图标组（锁状态、同步），由 HomePage 传入。
  final List<Widget> leftActions;

  /// 右侧操作图标组（密钥、上锁 / 解锁），由 HomePage 传入。
  final List<Widget> rightActions;

  /// 胶囊高度。
  static const double barHeight = 56;

  /// 胶囊四周留白（与顶部状态栏原来的 16 同档）。
  static const double inset = 16;

  /// 胶囊圆角 = 高度的一半，即**真正的胶囊**。
  static const double radius = barHeight / 2;

  /// 一个导航项的宽度。图标在上、文字在下（iOS 底部栏的形制）。
  static const double itemWidth = 76;

  /// 底部栏整体占用的高度（含四周留白），HomePage 用它给内容让位。
  static const double railSpace = barHeight + inset * 2;

  /// 拖出轨道边缘时的橡皮筋阻尼系数——与库底栏的默认值一致（.01）。
  /// 越大越「粘」，胶囊能拉出去的距离越小。
  static const double kOverdragResistance = 0.01;

  /// 拖出边缘的**最大过冲**（槽位）。
  ///
  /// 0.6 槽位 ≈ 46px：胶囊能拉出轨道一小段（有弹性），但永远拉不到
  /// 左右两侧的图标区——一直拖也只是轻轻顶着这条线（用户 2026-12-13
  /// 截图：胶囊一直拖跑到了左侧锁图标上）。
  static const double maxOverdragSlots = 0.6;

  /// 选中项的**槽位下标**。
  static double slotFor(int index, int count) {
    if (count <= 1) return 0;
    return index.clamp(0, count - 1).toDouble();
  }

  @override
  State<HomeBottomBar> createState() => _HomeBottomBarState();
}

class _HomeBottomBarState extends State<HomeBottomBar> {
  bool _down = false;
  bool _dragging = false;

  /// 指示器当前的槽位下标（小数形式，可停在两项之间）。
  double _slot = 0;
  final GlobalKey _trackKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _slot = HomeBottomBar.slotFor(
      widget.selectedIndex,
      widget.items.length,
    );
  }

  @override
  void didUpdateWidget(HomeBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging &&
        (oldWidget.selectedIndex != widget.selectedIndex ||
            oldWidget.items.length != widget.items.length)) {
      _slot = HomeBottomBar.slotFor(
        widget.selectedIndex,
        widget.items.length,
      );
    }
  }

  double? _localDx(Offset globalPosition) {
    final box = _trackKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.globalToLocal(globalPosition).dx;
  }

  /// 轨道内坐标 → 槽位下标（**界内线性，界外库的橡皮筋阻尼**）。
  ///
  /// 第 i 项的中心在 `dx = (i + 0.5) × 单项宽`，反过来就是
  /// `slot = dx / 单项宽 - 0.5`。**纯线性、无经验常数**。
  ///
  /// ## 边界弹性：用库自己的阻尼曲线
  ///
  /// 越界部分不再钳死，而是走库的 `OffsetResistanceExtension.withResistance`
  /// （`GlassTabBar` 内部同款橡皮筋数学）：越远阻力越大、能拉出去一小段，
  /// 松手后 [_onDragEnd] 把 _slot 弹回最近的合法槽位。
  ///
  /// 踩过两头：完全钳死时拖出去没有弹性（用户 2026-12-13 追加：『要能往轨道
  /// 左边拖一点，这才是液态玻璃的弹性和灵活』）；完全不钳时胶囊一半悬出轨道
  /// （用户更早的截图）。阻尼过冲是两全档。
  double _slotForDx(double dx) {
    final count = widget.items.length;
    if (count <= 0) return 0;
    final raw = dx / HomeBottomBar.itemWidth - 0.5;
    if (raw >= 0 && raw <= count - 1) return raw;

    // 越界：指针超出「贴边」位置的像素距离，套库的阻尼曲线（resistance
    // 取 GlassTabBar 底栏同款 .01）。阻尼后除以单项宽换回槽位。
    //
    // **注意符号**：overPx 保留原符号（向左为负），withResistance 保持方向、
    // 只压缩幅值——所以结果直接就是带符号的槽位过冲，不要再取反
    //（先前取反了一次，向左拖胶囊反而向右跑、松手还选中了错误项）。
    //
    // **最后再钳一次 [_maxOverdragSlots]**：阻尼曲线是渐近的（resistance
    // 0.01 时拖 300px 才到 0.75 槽位），一直拖会跑到左侧图标区（用户截图）。
    // 上限 0.6 槽位 ≈ 46px——给足弹性，又永远拉不出导航区。
    final limit = (count - 1) * HomeBottomBar.itemWidth;
    final overPx = raw < 0
        ? raw * HomeBottomBar.itemWidth
        : (raw * HomeBottomBar.itemWidth) - limit;
    final resisted = Offset(overPx, 0).withResistance(HomeBottomBar.kOverdragResistance);
    final overSlots = (resisted.dx / HomeBottomBar.itemWidth).clamp(
      -HomeBottomBar.maxOverdragSlots,
      HomeBottomBar.maxOverdragSlots,
    );
    return raw < 0 ? overSlots : (count - 1) + overSlots;
  }

  int _indexForDx(double dx) {
    final count = widget.items.length;
    if (count <= 0) return 0;
    final i = (dx / HomeBottomBar.itemWidth).floor();
    return i.clamp(0, count - 1);
  }

  void _onDragEnd(DragEndDetails details, double target) {
    final count = widget.items.length;
    var index = _slot.round().clamp(0, count - 1);
    final v = details.velocity.pixelsPerSecond.dx;
    const threshold = 700.0;
    if (v > threshold && index < count - 1) {
      index += 1;
    } else if (v < -threshold && index > 0) {
      index -= 1;
    }
    setState(() {
      _dragging = false;
      _down = false;
      _slot = HomeBottomBar.slotFor(index, count);
    });
    widget.onSelected(index);
  }

  /// 底部栏的玻璃：**一条看得出是玻璃的胶囊**。
  ///
  /// ## 踩过的坑：一块「看不见的玻璃」
  ///
  /// 试过两版都失败，原因值得记下来：
  /// * 第一版底色几乎刷成不透明纯白（`0xF7FFFFFF`）→ 胶囊内部 `(248,249,251)`、
  ///   页面 `(248,249,255)`，只差 4 个色阶，整条栏**根本不存在**；
  /// * 第二版降到 72% 白 → 内部反而变成 `(240,242,247)`，比页面**更暗**，
  ///   读起来是一块灰板。
  ///
  /// 两版都错在同一个地方：以为玻璃感来自底色。其实原生玻璃的「亮」来自
  /// **结构**，底色只需要半透明：
  /// 1. 雾面（frost）把透过来的背景压平，形成一层「面」；
  /// 2. 轮廓完全交给库自己画（ios26 预设的 rimLight + 阴影）——**不要**再
  ///    叠自绘的 `CustomPaint` 描边：2026-12-18 用户反馈「navbar 颜色看着不太
  ///    对、分层了」，根因就是 `_BarHairline` 用 superellipse 路径画线、
  ///    而标准档着色器的 SDF 是普通圆角矩形，两条轮廓错开约 1px，视觉上多
  ///    出一圈内/外线；
  /// 3. 投影让这层面离开背景浮起来。
  ///
  /// 所以现在底色取高亮度半透明白（比页面更亮），frost 让背景透上来一点，
  /// 靠库自己的轮廓与投影定形。
  LiquidGlassSettings _barSettings(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    final base = LiquidGlassSettings.ios26(context);

    // 亮色：接近纯白但半透明（比页面亮，才有「玻璃浮在上面」的观感）。
    // 暗色：深灰半透明。主色只掺一丝做色相呼应。
    final tint = isDark
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.12),
            const Color(0xD91C1C1E),
          )
        : Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.02),
            const Color(0xE6FFFFFF),
          );

    return base.copyWith(
      glassColor: tint,
      // 雾面：把透过来的内容压平，形成「一层玻璃」。
      frost: 18,
      frostOpacity: isDark ? 0.78 : 0.62,
      frostClamp: 0.30,
      frostWeight: 1.4,
      // 真实模糊：内容从下面滑过时边缘会柔化，这是玻璃感的主要来源。
      blur: 8,
      blurWeight: 1.0,
      saturation: isDark ? 1.5 : 1.8,
      // rimShade 交给库自己按档位处理（标准档着色器按 0.30 渲染时会在白底上
      // 画出一圈明显灰线，与自绘描边叠加就是「分层」）；这里只保留 rimLight。
      rimShade: 0,
      rimLight: 1.0,
      // 2026-12-18 第二次排查：edgeAbsorption 归零后仍有 #fafcf8 / #f9fbf7
      // 两段色。根因在标准档着色器的 PATH B：`bottomDarken = vertCoord * 0.04`
      // 是一条**无条件**的「底部体积阴影」渐变，再加上 ambientDarken 随高度
      // 递增 —— 栏顶与栏底天然差 1 个色阶。用库给的开关关掉它：
      // `bodyMode: clear` 会把 ambientDarken / absorbDarken 都乘 (1 - isClear)
      // 归零（着色器里唯一能关掉这条渐变的参数），同时保留 rimLight 与模糊。
      // 对纯白玻璃色而言 clear 与 adaptive 的底色合成结果相同（glassAlpha ≈ 0.9
      // 足够盖过 0.17 的 frost floor），所以观感只剩「均匀」这一点变化。
      bodyMode: GlassBodyMode.clear,
      // 2026-12-18 第一次定位到的另一条暗带：meniscusAbsorption 在 edgeZone=10px
      // 内按 edgeAbsorption 压暗底色（亮侧 1.4×、暗侧 0.6×）。白底栏上同样读作
      // 分层，置 0 关掉；轮廓只留 rimLight 的顶缘高光。
      edgeAbsorption: 0,
      // 阴影**不再自写双层覆盖**，沿用 ios26 预设校准好的单层柔和阴影
      // （亮色 0x0F000000 / blur 12 / offset(0,6)，约 6% 黑；暗色无阴影）。
      // 2026-12-14 用户反馈 dock 阴影「有点奇怪」：此前 blur 20 + offset(0,8)
      // 再叠一层 blur 4，外扩 25~30px，而 dock 距窗口底只有 inset 16px——
      // 阴影被窗口边缘硬裁，底部留下一道没衰减完的灰带；同时 blur>offset
      // 让顶部也晕出一圈灰，读作光晕而不是下投影。
    );
  }

  /// 左右两侧的图标组：等分宽度、各自贴边，于是两侧留白天然相等。
  Widget _actionGroup(List<Widget> actions, {required bool alignLeft}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        mainAxisAlignment:
            alignLeft ? MainAxisAlignment.start : MainAxisAlignment.end,
        children: actions,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final count = widget.items.length;
    final target = HomeBottomBar.slotFor(widget.selectedIndex, count);
    final indicatorColor = isDark
        ? Colors.white.withValues(alpha: 0.16)
        : scheme.primary.withValues(alpha: 0.13);

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HomeBottomBar.inset,
        0,
        HomeBottomBar.inset,
        HomeBottomBar.inset,
      ),
      child: SizedBox(
        height: HomeBottomBar.barHeight,
        child: Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: GlassContainer(
                  padding: EdgeInsets.zero,
                  shape: const LiquidRoundedSuperellipse(
                    borderRadius: HomeBottomBar.radius,
                  ),
                  useOwnLayer: true,
                  allowElevation: true,
                  quality: widget.quality,
                  settings: _barSettings(scheme),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            Positioned.fill(
              child: Row(
                children: [
                  // 三块等分：左状态、中导航、右操作。等分是「两侧对称」的
                  // 结构性保证，不是靠调 padding 凑出来的。
                  Expanded(
                    child: _actionGroup(widget.leftActions, alignLeft: true),
                  ),
                  _NavTrack(
                    trackKey: _trackKey,
                    items: widget.items,
                    count: count,
                    selectedIndex: widget.selectedIndex,
                    target: target,
                    slot: _slot,
                    active: _down || _dragging,
                    dragging: _dragging,
                    quality: widget.quality,
                    indicatorColor: indicatorColor,
                    accent: scheme.primary,
                    rest: scheme.onSurface.withValues(alpha: 0.55),
                    onSelected: widget.onSelected,
                    onPointerDown: () => setState(() => _down = true),
                    onPointerUp: () => setState(() {
                      _down = false;
                      _dragging = false;
                    }),
                    onLocalDx: _localDx,
                    slotForDx: _slotForDx,
                    indexForDx: _indexForDx,
                    onDragStart: () => setState(() => _dragging = true),
                    onDragUpdate: (dx) => setState(() {
                      _dragging = true;
                      _slot = _slotForDx(dx);
                    }),
                    onDragEnd: (d) => _onDragEnd(d, target),
                    onDragCancel: () => setState(() {
                      _dragging = false;
                      _down = false;
                      _slot = target;
                    }),
                    onSlotChanged: (v) => setState(() => _slot = v),
                  ),
                  Expanded(
                    child: _actionGroup(widget.rightActions, alignLeft: false),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 居中的导航轨道（含手势、指示器、图标文字）。
class _NavTrack extends StatelessWidget {
  const _NavTrack({
    required this.trackKey,
    required this.items,
    required this.count,
    required this.selectedIndex,
    required this.target,
    required this.slot,
    required this.active,
    required this.dragging,
    required this.quality,
    required this.indicatorColor,
    required this.accent,
    required this.rest,
    required this.onSelected,
    required this.onPointerDown,
    required this.onPointerUp,
    required this.onLocalDx,
    required this.slotForDx,
    required this.indexForDx,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
    required this.onSlotChanged,
  });

  final GlobalKey trackKey;
  final List<HomeNavItem> items;
  final int count;
  final int selectedIndex;
  final double target;
  final double slot;
  final bool active;
  final bool dragging;
  final GlassQuality quality;
  final Color indicatorColor;
  final Color accent;
  final Color rest;
  final ValueChanged<int> onSelected;
  final VoidCallback onPointerDown;
  final VoidCallback onPointerUp;
  final double? Function(Offset) onLocalDx;
  final double Function(double) slotForDx;
  final int Function(double) indexForDx;
  final VoidCallback onDragStart;
  final void Function(double) onDragUpdate;
  final void Function(DragEndDetails) onDragEnd;
  final VoidCallback onDragCancel;
  final void Function(double) onSlotChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: count * HomeBottomBar.itemWidth,
      child: Listener(
        onPointerDown: (_) => onPointerDown(),
        onPointerUp: (_) => onPointerUp(),
        onPointerCancel: (_) => onPointerUp(),
        child: GestureDetector(
          key: const ValueKey('bottom-bar-track'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) {
            final dx = onLocalDx(d.globalPosition);
            if (dx == null) return;
            onSlotChanged(slotForDx(dx));
          },
          onTapUp: (d) {
            final dx = onLocalDx(d.globalPosition);
            if (dx == null) return;
            onSelected(indexForDx(dx));
          },
          onHorizontalDragStart: (d) {
            final dx = onLocalDx(d.globalPosition);
            if (dx == null) return;
            onDragStart();
            onSlotChanged(slotForDx(dx));
          },
          onHorizontalDragUpdate: (d) {
            final dx = onLocalDx(d.globalPosition);
            if (dx == null) return;
            onDragUpdate(dx);
          },
          onHorizontalDragEnd: onDragEnd,
          onHorizontalDragCancel: onDragCancel,
          child: Stack(
            key: trackKey,
            // **不能裁剪**：胶囊拖出轨道边缘时（橡皮筋过冲）会越出轨道矩形，
            // 默认的 Clip.hardEdge 会把它平直切断——用户截图里「胶囊左半被
            // 截掉一条」就是这个。Clip.none 让它完整地画到轨道外面。
            clipBehavior: Clip.none,
            children: [
              _BottomIndicator(
                itemWidth: HomeBottomBar.itemWidth,
                target: target,
                slot: slot,
                active: active,
                dragging: dragging,
                quality: quality,
                indicatorColor: indicatorColor,
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        SizedBox(
                          width: HomeBottomBar.itemWidth,
                          child: _BottomTab(
                            item: items[i],
                            selected: i == selectedIndex,
                            accent: accent,
                            rest: rest,
                            onTap: () => onSelected(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选中胶囊。
///
/// ## 为什么不用库的 `AnimatedGlassIndicator`
///
/// 那个组件把指示器**永远铺满父级的 1/n**，形状与位置都由它决定，
/// 于是有两个后果：
///
/// 1. **形状不是胶囊**：槽位 76×56（整条轨道高），`radius` 取 28（= 高/2）
///    时上下是半圆、左右仍是直边——读作「胖圆角矩形」。胶囊要求**宽 = 高**，
///    而 76 ≠ 56。实测放大截图确认：顶部与底部切平、两侧带圆角。
/// 2. **位置不跟手**：库把 `alignment` 交给 `FractionallySizedBox`，可达行程
///    是 `(父宽 - 子宽)/2`，与「槽位下标」不是同一套参数化。
///
/// 所以这里位置与尺寸**自己算**，玻璃材质仍用库的 [AdaptiveGlass]
/// （同一套 iOS 26 透镜预设与 Standard 档渲染路径）。
///
/// ## 拖动时必须 1:1 跟手
///
/// 用户 2026-12-13 反馈：『我鼠标在这里拖动的时候，它这个上面这个玻璃这样的
/// 东西，它不是跟着我鼠标走的，它有点偏移。』
///
/// 根因：库的 `VelocitySpringBuilder` 在值变化时走 `animateTo`——**弹簧**。
/// 拖动中每帧目标都在变，弹簧永远追不上，读起来就是「粘着、偏一段」。实测
/// 拖动全程胶囊**一格都没动**，松手才直接跳到终点。
///
/// 正确解法用库的 `teleportEpoch`：它变化时走 `setValue`（**瞬时定位**），
/// 不变才走 `animateTo`。于是：拖动中每次位置变化都递增 epoch → 胶囊严格
/// 贴在指针下；松手后 epoch 不再变 → 弹簧把它回弹到目标槽位（带回弹感）。
class _BottomIndicator extends StatefulWidget {
  const _BottomIndicator({
    required this.itemWidth,
    required this.target,
    required this.slot,
    required this.active,
    required this.dragging,
    required this.quality,
    required this.indicatorColor,
  });

  final double itemWidth;

  /// 目标槽位下标。
  final double target;

  /// 当前槽位下标。
  final double slot;

  /// 是否「按住或拖动中」——决定玻璃透镜要不要浮现。
  final bool active;

  /// 是否**真正在拖动**——决定位置要不要瞬时定位（1:1 跟手）。
  ///
  /// 与 [active] 分开是必须的：点击切换 tab 时也会「按住」，若那一刻也
  /// 瞬时定位，胶囊就是**直接跳过去、没有动画**（用户 2026-12-13 反馈：
  /// 『它直接动过去了，没有动画』）。所以瞬时定位只在真正拖动时启用。
  final bool dragging;

  final GlassQuality quality;
  final Color indicatorColor;

  /// 选中胶囊的尺寸：**横向胶囊** 76（一个项宽）× 34，两端半圆。
  ///
  /// 为什么不是竖着的圆：竖排（图标在上、文字在下）时，选中态只能是「圈住
  /// 图标+文字的竖长圆角矩形」或「一个纯圆」——都不是胶囊（用户 2026-12-13
  /// 嫌那个圆『长这样』）。改成图标与文字**横向并排**（iOS 26 底部栏本来的
  /// 形制）后，76×34 的横向胶囊既容得下图标与文字，两端也确实是半圆。
  static const double width = HomeBottomBar.itemWidth;
  static const double height = 34;

  @override
  State<_BottomIndicator> createState() => _BottomIndicatorState();
}

class _BottomIndicatorState extends State<_BottomIndicator> {
  /// 拖动期间的位置变化计数：每次变化都递增，用来触发库的「瞬时定位」。
  int _epoch = 0;

  /// 上一次的槽位，用来算拖动速度（果冻形变要用）。
  double _lastSlot = 0;

  /// 手动算出来的速度（槽位/秒）。
  double _velocity = 0;

  DateTime _lastChange = DateTime.now();

  @override
  void initState() {
    super.initState();
    _lastSlot = widget.slot;
  }

  @override
  void didUpdateWidget(_BottomIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.slot != oldWidget.slot) {
      final now = DateTime.now();
      final dt = now.difference(_lastChange).inMicroseconds / 1e6;
      if (dt > 0) {
        _velocity = (widget.slot - _lastSlot) / dt;
      }
      _lastChange = now;
      _lastSlot = widget.slot;
      // 真正拖动中：位置每次变都递增 epoch → 瞬时定位，严格跟手。
      // 点击切换（只是按住）不递增 → 走弹簧，有滑过去的动画。
      if (widget.dragging) {
        _epoch++;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return VelocitySpringBuilder(
      value: widget.slot,
      springWhenActive: GlassSpring.interactive(),
      springWhenReleased: GlassSpring.snappy(
        duration: const Duration(milliseconds: 340),
      ),
      active: widget.active,
      // 拖动期间每次位置变化都让它瞬时定位（1:1 跟手）。
      teleportEpoch: _epoch,
      builder: (context, value, velocity, _) {
        final moving =
            widget.active || (value - widget.target).abs() > 0.02;
        // 速度：拖动时用自己算的（库此时给不出瞬时速度），否则用库的。
        final speed = widget.dragging ? _velocity : velocity;
        return SpringBuilder(
          spring: GlassSpring.snappy(
            duration: const Duration(milliseconds: 300),
          ),
          value: moving ? 1.0 : 0.0,
          builder: (context, thickness, _) {
            // 胶囊中心 = (槽位下标 + 0.5) × 单项宽 —— 与指针换算是
            // 同一个线性映射，所以**严格跟手**。
            final cx = (value + 0.5) * widget.itemWidth;
            return Positioned(
              left: cx - _BottomIndicator.width / 2,
              top: (HomeBottomBar.barHeight - _BottomIndicator.height) / 2,
              width: _BottomIndicator.width,
              height: _BottomIndicator.height,
              child: IgnorePointer(
                child: _Pill(
                  velocity: speed,
                  thickness: thickness,
                  quality: widget.quality,
                  color: widget.indicatorColor,
                ),
              ),
            );
          },
        );
      },
    );
  }
}
/// 一枚胶囊形的玻璃选中块。
class _Pill extends StatelessWidget {
  const _Pill({
    required this.velocity,
    required this.thickness,
    required this.quality,
    required this.color,
  });

  final double velocity;
  final double thickness;
  final GlassQuality quality;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final speed = velocity.abs().clamp(0.0, 1.0);
    return Transform.scale(
      // 果冻形变：被拖动时按速度做压缩 + 垂直拉伸，这就是「液态玻璃动画」。
      scaleX: 1.0 - (speed * 0.10 * thickness),
      scaleY: 1.0 + (speed * 0.12 * thickness),
      child: SizedBox(
        width: _BottomIndicator.width,
        height: _BottomIndicator.height,
        // **只用底色，不用玻璃透镜**。
        //
        // 踩过：玻璃透镜（AdaptiveGlass）压在图标**上方**时，会把图标
        // 边缘折射出一圈暗带——放大截图看到「主页」的图标左半亮、右半暗，
        // 像是被切了一刀。原生 iOS 的选中胶囊只是半透明的一层色 + 高光，
        // 图标始终完整清晰。
        //
        // 所以这里只用底色（主色淡一层）+ 顶缘高光，玻璃感交给整条栏
        // 外壳那枚真正的玻璃胶囊。
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: const LiquidRoundedSuperellipse(
              borderRadius: _BottomIndicator.height / 2,
            ),
            // 主色的**淡**一层：让选中项读得出来，又不盖住图标与文字。
            //
            // 踩过：先前用 0.9 不透明的主色，叠上玻璃后整枚变成实心深蓝，
            // 图标与文字被吞掉——那不是「选中高亮」而是「盖了个按钮」。
            color: color.withValues(alpha: 0.20),
            shadows: [
              // 顶缘高光 + 极淡的落影，给这枚胶囊一点厚度感。
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.10),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}
class _BottomTab extends StatelessWidget {
  const _BottomTab({
    required this.item,
    required this.selected,
    required this.accent,
    required this.rest,
    required this.onTap,
  });

  final HomeNavItem item;
  final bool selected;
  final Color accent;
  final Color rest;

  /// 语义层的激活动作（读屏软件走这条，不走指针手势）。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? accent : rest;
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      onTap: onTap,
      child: Center(
        // 图标与文字**横向并排**（iOS 26 底部栏的形制）。
        //
        // 竖排（图标在上、文字在下）时，选中态只能是「一个圈住图标+文字的
        // 竖长圆角矩形」或「一个纯圆」——两者都不是胶囊；用户 2026-12-13
        // 明确指出『你能不能把下面整个bar做成液态玻璃质感的』并嫌那个圆
        // 『长这样』。横排之后，选中胶囊是 76×34 的**横向胶囊**，两端半圆。
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? item.selectedIcon : item.icon,
              size: 20,
              color: color,
            ),
            const SizedBox(width: 5),
            Text(
              item.label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.clip,
              style: TextStyle(
                fontSize: 12,
                height: 1.0,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

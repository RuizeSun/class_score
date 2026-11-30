import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../services/sync/sync_models.dart';
/// 同步浮窗的玻璃参数：白雾稍厚、边缘高光略强，
/// 保证压在深浅不同的页面内容上都读得清。
///
/// 为什么它可以带 blur：这个浮窗是「真的压在内容之上」的一层，
/// 底下有学生列表、表格，模糊才有意义；成排出现的按钮则必须用
/// denseGlassButtonSettings（blur: 0），见 glass_buttons.dart。
const LiquidGlassSettings syncPanelGlassSettings = LiquidGlassSettings(
  glassColor: Color(0x8AFFFFFF),
  thickness: 22,
  blur: 16,
  frost: 8,
  frostOpacity: 0.4,
  chromaticAberration: 0.06,
  rimShade: 0.5,
  rimLight: 1.2,
  glowIntensity: 0.8,
);

/// 同步进度条。
///
/// 与库里的 GlassProgressIndicator 的区别在「开销」这一项：
/// - 官方那版在不确定进度时内部 repeat() 一个 AnimationController，
///   并且外面套一层 AdaptiveLiquidGlassLayer（等于再开一个玻璃图层）；
///   同步浮窗本身已经是玻璃面，里面再叠一层玻璃只会更贵。
/// - 这里只用一块 CustomPaint 画轨道 + 已完成的实心段：
///   已知进度时**没有动画控制器**，只在 value 变化时重绘那一小块；
///   只有真正不确定进度（例如生成快照）时才跑一个低频循环动画，
///   而且这个组件**只在同步中才被挂载**（面板里是 if 构建），
///   同步结束即销毁，不会留一条永久每帧调度的灰条在界面上。
class SyncProgressBar extends StatefulWidget {
  const SyncProgressBar({super.key, required this.progress, this.height = 4});

  final SyncProgress progress;
  final double height;

  @override
  State<SyncProgressBar> createState() => _SyncProgressBarState();
}

class _SyncProgressBarState extends State<SyncProgressBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _sweep;

  @override
  void initState() {
    super.initState();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant SyncProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  /// 只有「未知总量」才需要循环动画；知道百分比时应当彻底停掉控制器。
  void _syncAnimation() {
    if (widget.progress.fraction != null) {
      _sweep?.stop();
      return;
    }
    final controller = _sweep ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (!controller.isAnimating) controller.repeat();
  }

  @override
  void dispose() {
    _sweep?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final fraction = widget.progress.fraction;
    final sweep = _sweep;
    if (fraction != null || sweep == null) {
      // 确定进度：没有动画控制器，重绘只由 value 变化触发。
      return RepaintBoundary(
        child: CustomPaint(
          size: Size(double.infinity, widget.height),
          painter: _SyncBarPainter(value: fraction ?? 0, color: color),
        ),
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: sweep,
        builder: (context, _) => CustomPaint(
          size: Size(double.infinity, widget.height),
          painter: _SyncBarPainter(
            value: null,
            phase: sweep.value,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _SyncBarPainter extends CustomPainter {
  _SyncBarPainter({required this.value, required this.color, this.phase = 0});

  /// 0~1；null 表示不确定进度（由 [phase] 驱动一段来回移动的亮块）。
  final double? value;
  final double phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      Paint()..color = color.withValues(alpha: 0.16),
    );

    final fill = Paint()..color = color;
    final current = value;
    if (current != null) {
      final width = size.width * current.clamp(0.0, 1.0);
      if (width <= 0) return;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, width, size.height),
          radius,
        ),
        fill,
      );
      return;
    }

    // 不确定进度：一块占 32% 宽的亮条在轨道里来回滑。
    // 刻意**不用** MaskFilter.blur：每次重绘都要做一遍高斯模糊，
    // 而这条动画本来就每帧重绘，是这里最不值的一笔开销。
    final barWidth = size.width * 0.32;
    final travel = size.width - barWidth;
    final x = travel * Curves.easeInOut.transform(phase);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, 0, barWidth, size.height),
        radius,
      ),
      fill,
    );
  }

  @override
  bool shouldRepaint(_SyncBarPainter old) =>
      value != old.value || phase != old.phase || color != old.color;
}

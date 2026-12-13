import 'package:flutter/material.dart';

/// 底部栏里的一个图标动作（无文字，靠 tooltip 说明）。
///
/// 状态栏合并进底部栏后，原先「已锁定 | 课程：无 | 解锁」那串文字在 56 高的
/// 胶囊里既挤又抢眼，还把导航压到了左边。改成纯图标后整条栏只读得出三层
/// 信息：左侧状态、中间导航、右侧操作。
class BarIconAction extends StatelessWidget {
  const BarIconAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;

  /// 图标的可点区域直径。
  static const double extent = 36;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = color ?? scheme.onSurface.withValues(alpha: 0.62);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        onTap: onTap,
        child: SizedBox(
          width: extent,
          height: extent,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(extent / 2),
              onTap: onTap,
              child: Center(child: Icon(icon, size: 18, color: fg)),
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部栏里的一个**纯状态**图标（不可点）。
///
/// 与 [BarIconAction] 分开是刻意的：锁状态只该出现一次，而且是「当前是什么
/// 状态」的指示，不是按钮。做成可点按钮会让人以为点它能解锁——实际上右侧
/// 已经有那枚「解锁 / 上锁」动作按钮了，两边再各画一枚锁，用户会指出
/// 「两边锁的图标重复了」（2026-12-13 原话）。
class BarStatusIcon extends StatelessWidget {
  const BarStatusIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final Color? color;

  /// 与 [BarIconAction.extent] 同尺寸，两侧对齐才整齐。
  static const double extent = BarIconAction.extent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = color ?? scheme.onSurface.withValues(alpha: 0.62);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        label: tooltip,
        child: SizedBox(
          width: extent,
          height: extent,
          child: Center(child: Icon(icon, size: 18, color: fg)),
        ),
      ),
    );
  }
}

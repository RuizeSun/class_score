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

/// 底部栏里**唯一的锁按钮**：同时承担状态指示与解锁/上锁动作。
///
/// 2026-12-14 用户定稿原话：「把原本两个锁的图标二合一？改成既能提示当前
/// 上锁状态又能表示解锁/上锁的」。此前是左侧一枚不可点的状态锁 + 右侧
/// 另一枚动作图标（开锁/钥匙/电源），用户连续两次指出两枚并排会让人分不清
/// 哪个能点。现在全栏只此一枚锁形图标：
/// * 已锁定 → 红色闭锁（`lock_rounded`），点击走解锁流程；
/// * 已解锁 → 绿色开锁（`lock_open_rounded`），点击立即上锁。
/// 颜色、开合形状、tooltip 同时表达「当前是什么状态」与「点了会做什么」。
class LockToggleAction extends StatelessWidget {
  const LockToggleAction({
    super.key,
    required this.isUnlocked,
    required this.onUnlock,
    required this.onLock,
  });

  final bool isUnlocked;
  final VoidCallback onUnlock;
  final VoidCallback onLock;

  @override
  Widget build(BuildContext context) {
    return BarIconAction(
      icon: isUnlocked ? Icons.lock_open_rounded : Icons.lock_rounded,
      color: isUnlocked ? Colors.green.shade700 : Colors.red.shade600,
      tooltip: isUnlocked ? '已解锁 · 点击上锁' : '已锁定 · 点击解锁',
      onTap: isUnlocked ? onLock : onUnlock,
    );
  }
}

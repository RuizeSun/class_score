import 'package:flutter/widgets.dart';

/// 主导航栏的一项（侧栏与底部栏共用）。
class HomeNavItem {
  const HomeNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  /// 未选中时的线性图标。
  final IconData icon;

  /// 选中时的实心图标。
  final IconData selectedIcon;

  /// 文字标签。
  final String label;
}

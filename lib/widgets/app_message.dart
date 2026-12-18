import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../pages/core/home_bottom_bar.dart' show HomeBottomBar;

/// 全站统一的底部消息提示：液态玻璃胶囊，浮在 dock 栏**上方**。
///
/// 以前各页各写一套：设置页走 [GlassToast]，其余页面（评分、查询、导入…）仍弹
/// Material 的深色 SnackBar——既不是液态玻璃，又贴着窗口底边把 dock 栏整个盖住
/// （用户 2026-12-14 截图反馈）。这里收成一个入口：
///
/// * 视觉统一走 [GlassToast]（neutral 语义：外沿保持中性色，语义只由图标表达，
///   避免语义色在胶囊外沿描出一圈绿边/粉边）；
/// * 位置抬到 dock 栏上方：`bottomOffset = HomeBottomBar.railSpace - 16`
///   （GlassToast 自身已留 16 底边距），改 dock 高度时这里自动跟着变。
VoidCallback showAppToast(
  BuildContext context, {
  required String message,
  GlassToastType type = GlassToastType.success,
  Duration? duration,
  GlassToastAction? action,
}) {
  final scheme = Theme.of(context).colorScheme;
  final (IconData icon, Color color) = switch (type) {
    GlassToastType.success => (
      Icons.check_circle_rounded,
      const Color(0xFF34C759),
    ),
    GlassToastType.error => (Icons.error_rounded, scheme.error),
    GlassToastType.warning => (
      Icons.warning_amber_rounded,
      const Color(0xFFFF9F0A),
    ),
    GlassToastType.info => (Icons.info_rounded, const Color(0xFF0A84FF)),
    GlassToastType.neutral => (
      Icons.info_rounded,
      scheme.onSurface.withValues(alpha: 0.6),
    ),
  };
  return GlassToast.show(
    context,
    message: message,
    icon: Icon(icon, color: color),
    // 语义词只用来取色的话会把彩色描边一起带出来，这里换成 neutral，
    // 语义改由上面的图标单独表达。
    type: GlassToastType.neutral,
    position: GlassToastPosition.bottom,
    // 底部 dock 栏占位：toast 落在 dock 上方，不再遮挡导航/状态胶囊。
    bottomOffset: HomeBottomBar.railSpace - 16,
    // 出错的信息需要多看两眼；成功/信息 2 秒足够。
    // 带动作（如「撤销」）的提示要留够点击时间。
    duration:
        duration ??
        Duration(
          seconds: action != null ? 6 : (type == GlassToastType.error ? 3 : 2),
        ),
    action: action,
  );
}

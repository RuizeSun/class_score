import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';

/// 设置页专用的「iOS inset-grouped」玻璃卡片。
///
/// 设置项天然成群：一张卡一组（解锁与安全 / 数据与重置 / 关于与更新……）。
/// 以前每组是「若干 `ListTile` + 一条 `Divider(height: 1)`」——那是 Material 3
/// 的列表语言，分组靠一条灰线勉强表达，卡片本身不存在。
///
/// 现在用 [GlassGroupedSection] 的 `solid` 变体：一张白色实心圆角卡（深色主题
/// 下是 #1C1C1E），行与行之间由组件**自动**插入 `GlassDivider`（有 leading 时
/// 缩进 56，否则 16），并且给首行/末行分别切圆角。
///
/// 为什么是 solid 而不是玻璃：设置页一屏能有二三十行，如果每行都是玻璃控件、
/// 每张卡都是一层模糊，低配一体机（i3 / 4GB）上合成层会明显掉帧——这是
/// HANDOFF.md 第 32 行的红线。iOS 26 原生的设置页也是「实心卡 + 玻璃控件点缀」，
/// 玻璃留给真正需要层次的地方（浮层、对话框、工具条）。
///
/// 注意：**不要再手写 `Divider`**。`GlassGroupedSection` 会自动插分隔线，
/// 额外放一条就成双线；同理，手动放的 `GlassDivider` 会抑制自动分隔线。
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.margin = const EdgeInsets.only(bottom: 12),
    this.dividerIndent,
  });

  /// 卡里的行。通常是 [GlassListTile]、[GlassSwitchTile] 等玻璃行控件。
  final List<Widget> children;

  /// 卡上方的分组标题（13pt 次级色）。
  final String? header;

  /// 卡下方的说明（13pt 次级色）。
  final String? footer;

  final EdgeInsetsGeometry margin;

  /// 强制指定分隔线缩进。
  ///
  /// 默认缩进是组件按「前一行是不是带 leading 的 [GlassListTile]」推断的（56）。
  /// 但行一旦被包了一层（比如侧边栏每行都套了 `AnimatedContainer` 做过渡），
  /// 推断就退化成 16——分隔线会横穿到图标下面。这种时候显式传 56。
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final captionStyle = TextStyle(
      fontSize: 13,
      color: scheme.onSurface.withValues(alpha: 0.55),
    );
    return GlassGroupedSection(
      margin: margin,
      dividerIndent: dividerIndent,
      surfaceStyle: GlassSurfaceStyle.solid,
      header: header == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(header!, style: captionStyle),
            ),
      footer: footer == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text(footer!, style: captionStyle),
            ),
      children: children,
    );
  }
}

/// 混合内容的实心玻璃卡片（不是「若干行」的列表卡）。
///
/// [SettingsGroupCard] 面向「一排同样的行」，会自动插分隔线；但设置页里还有另一种
/// 块——表单（几个输入框 + 按钮 + 说明文字）、状态面板。它们不该在每两行之间出现
/// 分隔线，也不该被外层包一层 `Padding`。这一层给这类块一张同样的实心圆角卡。
class SettingsPanelCard extends StatelessWidget {
  const SettingsPanelCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    return GlassContainer.card(
      margin: margin,
      padding: padding,
      surfaceStyle: GlassSurfaceStyle.solid,
      child: child,
    );
  }
}

/// 弹出一块自由布局的玻璃面板（替代「内容太复杂、塞不进 GlassDialog」的
/// `AlertDialog`）。
///
/// 适用场景：成员列表、批量移动这类「标题 + 一列可滚动内容 + 若干按钮」的面板。
/// `GlassDialog` 的 content 是自定义 builder，但它把标题与动作行固定成布局，
/// 而这里的标题里还要放「全选」按钮、动作行里还要放状态条——用一块裸玻璃面板
/// 更直接。
///
/// 面板本身仍是 `GlassContainer`（玻璃、柔和外沿投影），不经过任何 Material
/// 对话框外壳；[showDialog] 只用来提供路由与遮罩。
Future<T?> showGlassPanel<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  double maxWidth = 420,
  double maxHeight = 560,
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: const Color(0x4D000000),
    builder: (dialogContext) => Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: maxHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: GlassContainer.card(
            padding: EdgeInsets.zero,
            child: DefaultTextStyle(
              style: DefaultTextStyle.of(dialogContext).style.merge(
                TextStyle(
                  fontSize: 15,
                  color: Theme.of(dialogContext).colorScheme.onSurface,
                ),
              ),
              child: builder(dialogContext),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 在实心卡片里保留玻璃观感。
///
/// [SettingsGroupCard] 是 `GlassSurfaceStyle.solid`，而 `InheritedGlassSurfaceStyle`
/// 会把 solid 传给子树里所有玻璃控件——`GlassButton` / `GlassIconButton` 收到
/// solid 后会退化成**纯色填充**（不再走玻璃着色器），并在 debug 下打印
/// 「settings / quality have no effect」。设置页里确实需要几枚压在卡片上的玻璃
/// 按钮（「重置位置」「修改」等），用这一层把子树重新声明成 glass。
///
/// iOS 26 的设置页也是这么画的：卡片实心，卡片上的按钮是玻璃。
class GlassOnSolid extends StatelessWidget {
  const GlassOnSolid({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return InheritedGlassSurfaceStyle(
      surfaceStyle: GlassSurfaceStyle.glass,
      child: child,
    );
  }
}

/// 统一的设置页提示消息（替代 `ScaffoldMessenger.showSnackBar`）。
///
/// [GlassToast] 是纯 overlay，不依赖 `ScaffoldMessenger`：跨路由（对话框、
/// 二级页）都能正常显示，样式也跟玻璃一致。Material 的 SnackBar 是一条横贯
/// 底部、带 Material elevation 与圆角的深色条，出现在玻璃界面里就是另一套语言。
///
/// 返回的 `VoidCallback` 可用来提前收起这条消息。
///
/// ## 为什么一律走 `GlassToastType.neutral` + 自带图标
///
/// `GlassToast` 的语义词条会干两件事：给图标上色，以及**在胶囊描一圈同色的
/// 1px 边**（见 `glass_toast.dart` 的 `semanticColor.withValues(alpha: 0.2)`）。
/// 后者在有色底（尤其是粉/暖色主题）上非常扎眼——玻璃本身是透明微折射的，
/// 外沿却挂着一圈绿，看起来像「描边跑出来了」而不是「成功」。
///
/// `neutral` 的语义色是 `secondaryLabel`（灰），描边就退成一道中性的玻璃外沿，
/// 和图标语义分开：**颜色只承担语义，外沿只承担结构**。图标仍然是彩色的
/// （`Icon` 自带的 color 优先级高于外层 `IconTheme`，不会被 neutral 的灰盖住）。
VoidCallback showSettingsMessage(
  BuildContext context, {
  required String message,
  GlassToastType type = GlassToastType.success,
}) {
  final scheme = Theme.of(context).colorScheme;
  final (IconData icon, Color color) = switch (type) {
    GlassToastType.success => (Icons.check_circle_rounded, const Color(0xFF34C759)),
    GlassToastType.error => (Icons.error_rounded, scheme.error),
    GlassToastType.warning => (Icons.warning_amber_rounded, const Color(0xFFFF9F0A)),
    GlassToastType.info => (Icons.info_rounded, const Color(0xFF0A84FF)),
    GlassToastType.neutral => (Icons.info_rounded, scheme.onSurface.withValues(alpha: 0.6)),
  };

  return GlassToast.show(
    context,
    message: message,
    icon: Icon(icon, color: color),
    // 语义词只用来取色的话会把绿边一起带出来，这里换成 neutral，
    // 语义改由上面的图标单独表达。
    type: GlassToastType.neutral,
    position: GlassToastPosition.bottom,
    // 出错的信息需要多看两眼；成功/信息 2 秒足够。
    duration: Duration(seconds: type == GlassToastType.error ? 3 : 2),
  );
}

/// 统一的确认框（替代 `AlertDialog` 的「取消 / 确定」二选一）。
///
/// 返回 `true` 表示用户确认。**不传 onPressed 之外的回调**：`GlassDialogAction`
/// 自己不会 pop（见 glass_dialog.dart 的实现），所以这里每条 action 都显式
/// 关掉路由，并且用 root navigator——`pushGlassAlertRoute` 是把对话框推到根
/// Navigator 上的。
Future<bool> confirmSettings(
  BuildContext context, {
  required String title,
  String? message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final result = await GlassDialog.show<bool>(
    context: context,
    title: title,
    message: message,
    barrierDismissible: true,
    actions: [
      GlassDialogAction(
        label: cancelLabel,
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
      ),
      GlassDialogAction(
        label: confirmLabel,
        isPrimary: true,
        isDestructive: destructive,
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
      ),
    ],
  );
  return result ?? false;
}

/// 设置页里「点一行弹出若干选项」时用的玻璃菜单触发器。
///
/// 设置页有大量这种行（更新源顺序、自动回锁间隔、桌面条位置、调休……），它们
/// 以前统一是 `ListTile + showDialog(SimpleDialog)`。这里收成一个入口，保证
/// 全部走 [GlassMenu]：从触发器变形展开、玻璃面板、柔和外沿投影。
class SettingsChoiceRow<T> extends StatelessWidget {
  const SettingsChoiceRow({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
    this.subtitle,
    this.menuWidth = 220,
    this.menuHeight,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final T value;
  final List<T> options;
  final String Function(T option) labelOf;
  final ValueChanged<T> onChanged;
  final double menuWidth;
  final double? menuHeight;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GlassMenu(
      menuWidth: menuWidth,
      menuHeight: menuHeight,
      autoAdjustToScreen: true,
      settings: overlayGlassSettings,
      // Windows Impeller 下 GlassMenu/GlassPopover 默认走 BlendGroup，浮层内容
      // 会整体不绘制（只剩一块空玻璃）；platformViewBackdrop 让它们退回
      // BackdropFilter 路径，才能正常显示。
      platformViewBackdrop: true,
      triggerBuilder: (context, toggle) => GlassListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              labelOf(value),
              style: TextStyle(fontSize: 14, color: scheme.primary),
            ),
            const SizedBox(width: 4),
            GlassListTile.chevron,
          ],
        ),
        onTap: enabled ? toggle : null,
      ),
      items: [
        for (final option in options)
          GlassMenuItem(
            title: labelOf(option),
            isSelected: option == value,
            semanticsChecked: true,
            onTap: () => onChanged(option),
          ),
      ],
    );
  }
}

/// 设置页二级页的玻璃顶栏（替代 `AppBar`）。
///
/// `AppBar` 是 Material 的：它自带 surfaceTint 染色、Material 阴影与 Material
/// 的标题排版。设置页只在少数「压栈打开的二级页」还需要顶部返回按钮，这里
/// 用一块玻璃条代替，标题与返回键都跟主体一个语言。
class SettingsGlassHeader extends StatelessWidget {
  const SettingsGlassHeader({
    super.key,
    required this.title,
    this.onBack,
    this.actions = const [],
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GlassContainer(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      shape: LiquidRoundedSuperellipse(borderRadius: 18),
      useOwnLayer: true,
      settings: overlayGlassSettings,
      child: Row(
        children: [
          if (onBack != null)
            GlassIconAction(
              icon: const Icon(Icons.arrow_back, size: 20),
              tooltip: '返回',
              size: 36,
              onPressed: onBack,
            ),
          if (onBack != null) const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

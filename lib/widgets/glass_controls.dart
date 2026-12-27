import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'glass_buttons.dart';

/// 所有「浮层」（下拉面板、溢出菜单、导入菜单）共用的玻璃参数。
///
/// 浮层是真压在页面内容之上的独立表面，允许 `blur > 0`——这是成排控件（见
/// [denseGlassButtonSettings]）明令禁止、而浮层明确允许的例外：一屏最多同时
/// 存在一个浮层，多一层全窗口 BackdropFilter 不构成低配机负担，换来的是
/// 「选项浮在模糊的页面之上」这种 iOS 26 的层次感。
///
/// `shadowElevation: 0.8` 是这块面板唯一的光源：它经 `GlassShadow.scaled()`
/// 换算成 6% 黑 / blur 8 / offset (0,2) + 2% 黑 / blur 2 / offset (0,1) 的两层
/// 柔和投影，并被反向裁掉内侧——所以只有玻璃外沿带影，不在面板底下留深色矩形。
///
/// 注意：下拉框（[GlassDropdownField]）用的仍是 Material 的 `MenuAnchor` 承载
/// 面板（用户要求「回滚下拉框的改动」，不要改回去），所以它的阴影由
/// `MenuStyle` 显式置空后再由这块玻璃自己画。
const LiquidGlassSettings overlayGlassSettings = LiquidGlassSettings(
  glassColor: Color(0x47FFFFFF),
  thickness: 24,
  blur: 16,
  frost: 8,
  frostOpacity: 0.4,
  chromaticAberration: 0.06,
  rimShade: 0.55,
  rimLight: 1.2,
  glowIntensity: 0.8,
  shadowElevation: 0.8,
);

/// 下拉输入框的玻璃参数：与 GlassSegmentedControl 的轨道同色，
/// 避免工具条里一个白一个灰。
///
/// 背景模糊关掉（blur: 0）：下拉框成排出现在课表表格、筛选工具条里（一课表
/// 行就有两个），而它底下永远是纯色表单底色——模糊在纯色上看不出差别，却让
/// 每个下拉框各开一层全窗口 BackdropFilter。玻璃底座、圆角与高光保持不变。
const LiquidGlassSettings _fieldGlassSettings = LiquidGlassSettings(
  glassColor: Color(0x21767680),
  thickness: 18,
  blur: 0,
  frost: 6,
  frostOpacity: 0.3,
  chromaticAberration: 0.05,
  rimShade: 0.45,
  rimLight: 0.6,
  glowIntensity: 0.5,
  shadowElevation: 0,
  shadow: [],
);

/// [fieldGlassSettingsForTest] 的只读出口：回归测试要断言「成排控件不许开
/// 模糊」，把它包成 getter 比在测试里复制一份数值可靠。
@visibleForTesting
LiquidGlassSettings get fieldGlassSettingsForTest => _fieldGlassSettings;

/// 液态玻璃复选框（对应 `Checkbox`）。
class GlassCheckbox extends StatelessWidget {
  const GlassCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.size = 24,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double size;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onChanged != null;
    return Semantics(
      checked: value,
      enabled: enabled,
      label: semanticLabel,
      child: GlassIconButton(
        icon: value ? const Icon(Icons.check) : const SizedBox.shrink(),
        onPressed: enabled ? () => onChanged!(!value) : null,
        size: size,
        iconSize: size * 0.62,
        iconColor: value ? scheme.onPrimary : Colors.transparent,
        shape: GlassIconButtonShape.roundedSquare,
        borderRadius: size * 0.3,
        style: value ? GlassButtonStyle.prominent : GlassButtonStyle.filled,
        tintColor: value ? scheme.primary.withValues(alpha: 0.72) : null,
        settings: denseGlassButtonSettings,
        glowRadius: 8,
      ),
    );
  }
}

/// 液态玻璃单选框（对应 `Radio`）。
class GlassRadio extends StatelessWidget {
  const GlassRadio({
    super.key,
    required this.selected,
    required this.onTap,
    this.size = 24,
    this.semanticLabel,
  });

  final bool selected;
  final VoidCallback? onTap;
  final double size;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      checked: selected,
      inMutuallyExclusiveGroup: true,
      enabled: onTap != null,
      label: semanticLabel,
      child: GlassIconButton(
        icon: selected
            ? Icon(Icons.circle, size: size * 0.36)
            : const SizedBox.shrink(),
        onPressed: onTap,
        size: size,
        shape: GlassIconButtonShape.circle,
        iconColor: selected ? scheme.onPrimary : Colors.transparent,
        style: selected ? GlassButtonStyle.prominent : GlassButtonStyle.filled,
        tintColor: selected ? scheme.primary.withValues(alpha: 0.72) : null,
        settings: denseGlassButtonSettings,
        glowRadius: 8,
      ),
    );
  }
}

/// 开关 / 复选 / 单选三种行控件的共用骨架。
///
/// 以前这三个 `*Tile` 内部各自返回一个 Material `ListTile`：点击有水波纹、
/// 选中背景走 `defaultTileColor`、禁用靠 `enabled` 调灰度——这些都是 Material 3
/// 的 affordance，放在整片玻璃界面里很扎眼（用户原话：「仍大面积使用 Material 3
/// 的设计风格」）。这里换成同一套手写行布局：`Row` + `GestureDetector` +
/// `DefaultTextStyle`，语义交给 `Semantics`，禁用态用透明度表达。
///
/// 标题/副标题的样式与 [GlassListTile] 对齐（15/12.5、副标题 65% 不透明度），
/// 两类行混排时字重与行高才一致。
class _GlassControlRow extends StatelessWidget {
  const _GlassControlRow({
    required this.title,
    this.subtitle,
    this.leading,
    this.contentPadding,
    this.dense = false,
    this.enabled = true,
    this.onTap,
    this.trailing,
    this.toggled,
    this.checked,
    this.inMutuallyExclusiveGroup,
    this.semanticLabel,
  });

  final Widget title;
  final Widget? subtitle;

  /// 行首配件，原样渲染（图标或玻璃控件本身，由调用方决定尺寸与颜色）。
  final Widget? leading;

  final EdgeInsetsGeometry? contentPadding;
  final bool dense;
  final bool enabled;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// 无障碍三选一：开关（`toggled`）、复选（`checked`）、单选
  /// （`checked` + `inMutuallyExclusiveGroup`）。
  final bool? toggled;
  final bool? checked;
  final bool? inMutuallyExclusiveGroup;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // 默认水平内边距与 GlassListTile 的 contentPadding 一致（16），
    // 这样同一张分组卡片里「开关行」与「普通行」的左边缘能对齐。
    final padding =
        contentPadding ??
        EdgeInsets.symmetric(horizontal: 16, vertical: dense ? 8 : 12);

    // 标题/副标题的排版。
    //
    // **行高必须取整**：Windows 上中文（微软雅黑回退字形）按像素栅格提示绘制，
    // 同样的 w500 字重落在整数 y 上笔画就实、落在小数 y 上笔画就发虚。以前
    // 标题 15pt×默认行高 + 副标题 12.5pt×默认行高凑出 64.875 高的一行，第二行
    // 的标题就被顶到小数像素上——同一个组件、同一个 TextStyle，肉眼却像
    // 「一个粗一个细」（用户 2026-12-14 截图反馈）。这里固定成整数行高：
    // 标题 15×1.4 = 21、副标题 12×1.5 = 18，加 2 间距与 24 内边距，每行恰好 65。
    final baseStyle = TextStyle(
      fontSize: dense ? 14 : 15,
      height: dense ? 1.5 : 1.4,
      fontWeight: FontWeight.w500,
      color: scheme.onSurface,
    );

    Widget row = Padding(
      padding: padding,
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DefaultTextStyle(
                  style: DefaultTextStyle.of(context).style.merge(baseStyle),
                  child: title,
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  DefaultTextStyle(
                    style: DefaultTextStyle.of(context).style.merge(
                      baseStyle.copyWith(
                        fontSize: 12,
                        height: 1.5,
                        fontWeight: FontWeight.w400,
                        color: scheme.onSurface.withValues(alpha: 0.65),
                      ),
                    ),
                    child: subtitle!,
                  ),
                ],
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );

    if (!enabled) row = Opacity(opacity: 0.5, child: row);

    return Semantics(
      container: true,
      enabled: enabled,
      toggled: toggled,
      checked: checked,
      inMutuallyExclusiveGroup: inMutuallyExclusiveGroup,
      label: semanticLabel,
      child: GestureDetector(
        // 只旁听点击、不画水波纹：`excludeFromSemantics` 让上面这层 Semantics
        // 成为唯一的语义节点，读屏不会读到两个「开关」。
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: enabled ? onTap : null,
        child: row,
      ),
    );
  }
}

/// 用玻璃开关替代 `SwitchListTile`。
class GlassSwitchTile extends StatelessWidget {
  const GlassSwitchTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.dense = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final scheme = Theme.of(context).colorScheme;
    return _GlassControlRow(
      dense: dense,
      contentPadding: contentPadding,
      leading: secondary,
      title: title,
      subtitle: subtitle,
      enabled: enabled,
      toggled: value,
      onTap: () => onChanged!(!value),
      trailing: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: GlassSwitch(
          value: value,
          onChanged: onChanged,
          activeColor: scheme.primary.withValues(alpha: 0.55),
          inactiveColor: Colors.black.withValues(alpha: 0.10),
        ),
      ),
    );
  }
}

/// 用玻璃复选框替代 `CheckboxListTile`。
class GlassCheckboxTile extends StatelessWidget {
  const GlassCheckboxTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.contentPadding,
    this.dense = false,
    this.checkedSemanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;
  final String? checkedSemanticLabel;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return _GlassControlRow(
      dense: dense,
      contentPadding: contentPadding,
      leading: GlassCheckbox(value: value, onChanged: onChanged),
      title: title,
      subtitle: subtitle,
      enabled: enabled,
      checked: value,
      semanticLabel: checkedSemanticLabel,
      onTap: () => onChanged!(!value),
    );
  }
}

/// 用玻璃单选框替代 `RadioListTile`。
class GlassRadioTile extends StatelessWidget {
  const GlassRadioTile({
    super.key,
    required this.selected,
    required this.onTap,
    required this.title,
    this.subtitle,
    this.contentPadding,
    this.dense = false,
    this.semanticLabel,
  });

  final bool selected;
  final VoidCallback? onTap;
  final Widget title;
  final Widget? subtitle;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return _GlassControlRow(
      dense: dense,
      contentPadding: contentPadding,
      leading: GlassRadio(selected: selected, onTap: onTap),
      title: title,
      subtitle: subtitle,
      enabled: enabled,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      semanticLabel: semanticLabel,
      onTap: onTap,
    );
  }
}

/// 液态玻璃 Chip（对应 `ChoiceChip` / `FilterChip` / `InputChip`）。
class GlassChipControl extends StatelessWidget {
  const GlassChipControl({
    super.key,
    required this.label,
    this.child,
    this.icon,
    this.selected = false,
    this.onTap,
    this.onDeleted,
    this.enabled,
    this.tooltip,
    this.fontSize = 13,
    this.height = 32,
    this.foregroundColor,
  });

  final String label;
  final Widget? child;
  final Widget? icon;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onDeleted;
  final bool? enabled;
  final String? tooltip;
  final double fontSize;
  final double height;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasHandler = onTap != null || onDeleted != null;
    final isEnabled = enabled ?? hasHandler;
    final foreground =
        foregroundColor ?? (selected ? scheme.primary : Colors.black87);

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          IconTheme(
            data: IconThemeData(color: foreground, size: 15),
            child: icon!,
          ),
          const SizedBox(width: 5),
        ],
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child:
              child ??
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (onDeleted != null) ...[
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: '删除',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: isEnabled ? onDeleted : null,
              child: Icon(Icons.close, size: 15, color: foreground),
            ),
          ),
        ],
      ],
    );

    final chip = GlassActionButton(
      onPressed: isEnabled ? (onTap ?? () {}) : null,
      height: height,
      // 选项胶囊成排出现（调休日期、筛选项），一律用轻玻璃。
      dense: true,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      foregroundColor: foreground,
      tintColor: selected ? scheme.primary.withValues(alpha: 0.22) : null,
      fontSize: fontSize,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      // 胶囊：半径取高度的一半。**不要用 LiquidOval**——它走 OvalBorder，
      // 是内切椭圆，宽胶囊会被拉成橄榄球（「已按「X」筛选」这枚 chip 最明显，
      // 2026-11-25 用户实测截图确认）。
      shape: LiquidRoundedSuperellipse(borderRadius: height / 2),
      child: content,
    );

    final message = tooltip;
    return message == null ? chip : Tooltip(message: message, child: chip);
  }
}

/// 分段控件中的一个选项。
class GlassSegmentedOption<T> {
  const GlassSegmentedOption({
    required this.value,
    required this.label,
    this.icon,
  });

  final T value;
  final String label;
  final IconData? icon;
}

/// 液态玻璃分段控件（对应 `SegmentedButton`）。
///
/// 用官方 [GlassSegmentedControl]：浅色轨道 + 白色液态玻璃指示块，
/// 文本与图标沿用 Cupertino label 的对比度。
class GlassSegmentedChoice<T> extends StatelessWidget {
  const GlassSegmentedChoice({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.expand = false,
    this.width,
    this.height = 40,
  });

  final List<GlassSegmentedOption<T>> options;
  final T selected;
  final ValueChanged<T> onChanged;

  /// 是否占满父级宽度（父级必须给出确定宽度）。
  final bool expand;

  /// 显式宽度；为空时按选项数量估算。
  final double? width;

  final double height;

  double get _defaultWidth =>
      options.length *
      (options.any((option) => option.icon != null) ? 96.0 : 84.0);

  @override
  Widget build(BuildContext context) {
    final selectedIndex = options.indexWhere(
      (option) => option.value == selected,
    );
    // 库内的分段文字样式是裸 TextStyle（不带 fontFamily），不会继承外层
    // DefaultTextStyle 的字体——在自定义主题字体（或测试字体）下会掉回引擎
    // 默认字体，与页面其它文字不一致。这里只把字族透传进去，字号/字重仍由
    // 库的默认样式决定。
    final inherited = DefaultTextStyle.of(context).style;
    final fontStyle =
        inherited.fontFamily == null && inherited.fontFamilyFallback == null
        ? null
        : TextStyle(
            fontFamily: inherited.fontFamily,
            fontFamilyFallback: inherited.fontFamilyFallback,
          );
    return SizedBox(
      width: width ?? (expand ? double.infinity : _defaultWidth),
      height: height,
      child: GlassSegmentedControl(
        segments: [
          for (final option in options)
            GlassSegment(
              label: option.label,
              icon: option.icon == null ? null : Icon(option.icon, size: 16),
            ),
        ],
        selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
        onSegmentSelected: (index) => onChanged(options[index].value),
        height: height,
        useOwnLayer: true,
        selectedTextStyle: fontStyle,
        unselectedTextStyle: fontStyle,
      ),
    );
  }
}

/// 液态玻璃下拉选择框（对应 `DropdownButtonFormField`）。
///
/// 关闭态是玻璃按钮；展开后是真正的玻璃菜单（`MenuAnchor` + `GlassContainer`，
/// 背景会被液态玻璃模糊）。选项仍沿用原来的 [DropdownMenuItem.child] 组件。
class GlassDropdownField<T> extends StatefulWidget {
  const GlassDropdownField({
    super.key,
    required this.initialValue,
    required this.items,
    required this.onChanged,
    this.decoration,
    this.isExpanded = true,
    this.menuMaxHeight = 320,
    this.menuWidth = 240,
    this.height,
    this.menuRadius = 16,
  });

  final T? initialValue;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final InputDecoration? decoration;
  final bool isExpanded;
  final double menuMaxHeight;
  final double menuWidth;
  final double? height;
  final double menuRadius;

  @override
  State<GlassDropdownField<T>> createState() => _GlassDropdownFieldState<T>();
}

class _GlassDropdownFieldState<T> extends State<GlassDropdownField<T>> {
  late T? _value;
  MenuController? _controller;

  @override
  void initState() {
    super.initState();
    _value = widget.initialValue;
  }

  @override
  void didUpdateWidget(covariant GlassDropdownField<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue) {
      _value = widget.initialValue;
    }
  }

  DropdownMenuItem<T>? get _selectedItem {
    for (final item in widget.items) {
      if (item.value == _value) return item;
    }
    return null;
  }

  bool get _enabled => widget.onChanged != null;

  void _select(DropdownMenuItem<T> item) {
    _controller?.close();
    setState(() => _value = item.value);
    widget.onChanged?.call(item.value);
  }

  @override
  Widget build(BuildContext context) {
    final labelText = widget.decoration?.labelText;
    final field = MenuAnchor(
      alignmentOffset: const Offset(0, 6),
      style: const MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Colors.transparent),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(0),
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(18)),
          ),
        ),
      ),
      menuChildren: [_buildMenu(context)],
      builder: (context, controller, _) {
        _controller = controller;
        return _buildTrigger(context, controller);
      },
    );

    if (labelText == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          labelText,
          style: const TextStyle(
            fontSize: 12,
            color: Colors.black54,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        field,
      ],
    );
  }

  Widget _buildTrigger(BuildContext context, MenuController controller) {
    final decoration = widget.decoration;
    final selected = _selectedItem;
    final hintText = decoration?.hintText ?? '';
    final prefixIcon = decoration?.prefixIcon;
    final fieldHeight =
        widget.height ?? (decoration?.isDense == true ? 40 : 44);

    return GlassButton.custom(
      onTap: _enabled
          ? () => controller.isOpen ? controller.close() : controller.open()
          : () {},
      enabled: _enabled,
      width: widget.isExpanded ? double.infinity : null,
      height: fieldHeight,
      shape: LiquidRoundedSuperellipse(borderRadius: fieldHeight / 2),
      settings: _fieldGlassSettings,
      glowColor: Colors.black.withValues(alpha: 0.06),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            if (prefixIcon != null) ...[
              IconTheme(
                data: const IconThemeData(size: 18, color: Colors.black54),
                child: prefixIcon,
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: selected != null
                  ? selected.child
                  : Text(
                      hintText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        color: Colors.black54,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.expand_more, size: 20, color: Colors.black54),
          ],
        ),
      ),
    );
  }

  Widget _buildMenu(BuildContext context) {
    final selected = _selectedItem;
    return SizedBox(
      width: widget.menuWidth,
      child: GlassContainer(
        padding: const EdgeInsets.all(6),
        shape: LiquidRoundedSuperellipse(borderRadius: widget.menuRadius),
        useOwnLayer: true,
        settings: overlayGlassSettings,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.menuMaxHeight),
          child: Material(
            type: MaterialType.transparency,
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in widget.items)
                    _buildMenuItem(
                      context,
                      item,
                      item.value == selected?.value,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMenuItem(
    BuildContext context,
    DropdownMenuItem<T> item,
    bool selected,
  ) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: item.enabled ? () => _select(item) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Opacity(
                opacity: item.enabled ? 1 : 0.5,
                child: item.child,
              ),
            ),
            if (selected) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.check,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

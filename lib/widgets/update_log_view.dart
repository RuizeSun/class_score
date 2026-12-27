import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../services/update_log.dart';

/// 更新日志分组类型对应的强调色（只用于分组标题，不改变条目正文颜色）。
Color updateLogKindColor(BuildContext context, String kind) {
  final scheme = Theme.of(context).colorScheme;
  switch (kind) {
    case 'feat':
      return scheme.primary;
    case 'fix':
      return const Color(0xFFD97706);
    case 'perf':
      return const Color(0xFF0D9488);
    case 'style':
      return const Color(0xFF8B5CF6);
    case 'refactor':
      return scheme.onSurfaceVariant;
    default:
      return scheme.onSurfaceVariant;
  }
}

/// 单个版本的更新日志：版本号（+ 可选日期）与分组条目。
///
/// 「更新导览」「查看更新日志」与「发现新版本」弹窗共用；
/// 只负责正文，不包含外层滚动与弹窗壳。
class UpdateLogEntryView extends StatelessWidget {
  const UpdateLogEntryView({
    super.key,
    required this.entry,
    this.showDate = true,
    this.mutedStyle,
  });

  final UpdateLogEntry entry;

  /// 是否在版本号旁显示日期；单个版本的导览可隐藏以保持简洁。
  final bool showDate;

  /// 日期使用的次要文字样式；缺省按主题推导。
  final TextStyle? mutedStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final date = entry.date.trim();
    final muted = mutedStyle ??
        theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              entry.version,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            if (showDate && date.isNotEmpty) ...[
              const SizedBox(width: 10),
              Text(date, style: muted),
            ],
          ],
        ),
        const SizedBox(height: 12),
        UpdateLogGroupsView(groups: entry.groups),
      ],
    );
  }
}

/// 更新日志相邻两个版本之间的玻璃分隔线。
class UpdateLogDivider extends StatelessWidget {
  const UpdateLogDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: GlassDivider(
        height: 1,
        thickness: 1,
        color: Theme.of(context)
            .colorScheme
            .outlineVariant
            .withValues(alpha: 0.5),
      ),
    );
  }
}

/// 按分组展示更新日志（「更新导览」与「发现新版本」弹窗共用）。
///
/// 只负责正文部分（分组标题 + 条目列表），不包含版本标题与滚动外壳。
class UpdateLogGroupsView extends StatelessWidget {
  const UpdateLogGroupsView({
    super.key,
    required this.groups,
    this.dense = false,
  });

  final List<UpdateLogGroup> groups;

  /// 紧凑模式（发现新版本弹窗里空间较小，字号与间距收紧）。
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleSize = dense ? 13.5 : 15.0;
    final itemSize = dense ? 13.0 : 14.0;
    final groupGap = dense ? 12.0 : 18.0;
    final itemGap = dense ? 5.0 : 8.0;
    final children = <Widget>[];
    for (var i = 0; i < groups.length; i++) {
      final group = groups[i];
      if (i > 0) children.add(SizedBox(height: groupGap));
      children.add(
        Text(
          stripInlineMarkdown(group.title),
          style: TextStyle(
            fontSize: titleSize,
            fontWeight: FontWeight.w600,
            color: updateLogKindColor(context, group.kind),
          ),
        ),
      );
      children.add(SizedBox(height: dense ? 6 : 8));
      for (var j = 0; j < group.items.length; j++) {
        if (j > 0) children.add(SizedBox(height: itemGap));
        children.add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: itemSize * 0.62),
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.7,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  stripInlineMarkdown(group.items[j]),
                  style: TextStyle(
                    fontSize: itemSize,
                    height: 1.5,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}

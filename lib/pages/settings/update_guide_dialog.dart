import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../services/update_guide_service.dart';
import '../../services/update_log.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/update_log_view.dart';
import 'settings_glass.dart';

/// 弹出更新导览（升级后首次启动时展示）。
///
/// 内容来自打包进应用的 `CHANGELOG.md`：标题显示「从 X 更新 / 欢迎使用 Y」，
/// 下面按版本从新到旧列出 `(X, Y]` 区间内每个版本的新功能与修复条目。
/// 来源版本未知时只显示「欢迎使用 Y」与当前版本的更新内容。
Future<void> showUpdateGuideDialog(
  BuildContext context,
  UpdateGuideInfo guide,
) {
  return showGlassPanel<void>(
    context,
    barrierDismissible: false,
    maxWidth: 560,
    maxHeight: 680,
    builder: (dialogContext) => _UpdateGuidePanel(guide: guide),
  );
}

class _UpdateGuidePanel extends StatelessWidget {
  const _UpdateGuidePanel({required this.guide});

  final UpdateGuideInfo guide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final from = guide.fromVersion;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    from == null
                        ? Icons.auto_awesome_rounded
                        : Icons.refresh_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    from == null ? '版本更新' : '从 $from 更新',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '欢迎使用 ${guide.currentVersion}',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < guide.entries.length; i++) ...[
                  if (i > 0) const _EntryDivider(),
                  _VersionSection(
                    entry: guide.entries[i],
                    mutedStyle: muted,
                    showDate: guide.entries.length > 1,
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              GlassOnSolid(
                child: GlassActionButton(
                  onPressed: () =>
                      Navigator.of(context, rootNavigator: true).pop(),
                  variant: GlassActionVariant.prominent,
                  child: const Text('知道了'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EntryDivider extends StatelessWidget {
  const _EntryDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: GlassDivider(
        height: 1,
        thickness: 1,
        color: Theme.of(context).colorScheme.outlineVariant.withValues(
          alpha: 0.5,
        ),
      ),
    );
  }
}

class _VersionSection extends StatelessWidget {
  const _VersionSection({
    required this.entry,
    required this.mutedStyle,
    required this.showDate,
  });

  final UpdateLogEntry entry;
  final TextStyle? mutedStyle;

  /// 跨多个版本时才在每个版本号旁标注日期，避免单个版本时显得冗杂。
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final date = entry.date.trim();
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
              Text(date, style: mutedStyle),
            ],
          ],
        ),
        const SizedBox(height: 12),
        UpdateLogGroupsView(groups: entry.groups),
      ],
    );
  }
}

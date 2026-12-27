import 'package:flutter/material.dart';

import '../../services/update_guide_service.dart';
import '../../services/update_log.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/update_log_view.dart';
import 'settings_glass.dart';

/// 弹出完整的更新日志面板（设置 → 关于与更新 → 查看更新日志）。
///
/// 数据来源与「更新导览」相同：打包进应用的 `CHANGELOG.md`，按版本从新到旧展示。
Future<void> showUpdateLogDialog(BuildContext context) {
  return showGlassPanel<void>(
    context,
    maxWidth: 560,
    maxHeight: 680,
    builder: (dialogContext) => const _UpdateLogPanel(),
  );
}

class _UpdateLogPanel extends StatefulWidget {
  const _UpdateLogPanel();

  @override
  State<_UpdateLogPanel> createState() => _UpdateLogPanelState();
}

class _UpdateLogPanelState extends State<_UpdateLogPanel> {
  List<UpdateLogEntry>? _entries;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await UpdateGuideService.instance.loadAllLogs();
    if (!mounted) return;
    setState(() => _entries = entries);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final entries = _entries;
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
                  Icon(Icons.history_rounded, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  Text(
                    '更新日志',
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
                entries == null
                    ? '正在读取…'
                    : entries.isEmpty
                        ? '暂无更新日志'
                        : '共 ${entries.length} 个版本',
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
          child: entries == null || entries.isEmpty
              ? SizedBox(
                  height: 120,
                  child: Center(
                    child: Text(
                      entries == null ? '正在读取更新日志…' : '暂无更新日志',
                      style: muted,
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < entries.length; i++) ...[
                        if (i > 0) const UpdateLogDivider(),
                        UpdateLogEntryView(
                          entry: entries[i],
                          mutedStyle: muted,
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
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

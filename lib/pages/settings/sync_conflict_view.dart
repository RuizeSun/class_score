import 'package:flutter/material.dart';

import '../../services/sync/sync_conflict.dart';
import '../../services/sync/sync_repository.dart';
import '../../widgets/glass_buttons.dart';
import 'settings_common.dart';

/// 同步冲突：逐条看、逐条选。
///
/// 为什么需要这一页：同步遇到「两端都改过同一行」时，机器唯一安全的做法是
/// 保留本地并留痕——它不能替用户判断哪一份才是对的。但如果只留痕不给处理
/// 入口，这个痕就成了一个只会涨的数字：用户看到「3 条记录保留了本机内容」，
/// 却既看不到是哪 3 条，也没法确认自己到底失去了什么。所以这一页要做完
/// 三件事：**说清是哪条、差在哪、然后给出口**。
class SyncConflictView extends StatefulWidget {
  const SyncConflictView({super.key});

  @override
  State<SyncConflictView> createState() => _SyncConflictViewState();
}

class _SyncConflictViewState extends State<SyncConflictView> {
  List<SyncConflictEntry> _entries = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final entries = await SyncRepository.instance.listConflicts();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _resolve(SyncConflictEntry entry, ConflictResolution choice) async {
    setState(() => _busy = true);
    try {
      final error = await SyncRepository.instance.resolveConflict(
        entry.id,
        choice,
      );
      if (!mounted) return;
      if (error != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error)));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_doneText(choice))),
        );
        // 处理冲突可能改了业务表，让界面重新读一遍。
        SyncServiceReloadHook.notify();
      }
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _doneText(ConflictResolution choice) {
    switch (choice) {
      case ConflictResolution.keepLocal:
        return '已保留本机内容';
      case ConflictResolution.keepRemote:
        return '已改用云端内容';
      case ConflictResolution.keepBoth:
        return '已保留两份';
    }
  }

  Future<void> _dismissAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('全部忽略这些冲突？'),
        content: const Text(
          '只是不再提醒，本机的内容维持现状。\n\n'
          '如果你还没看过它们，建议先逐条看一遍——这些条目里可能有'
          '你刚改过、但被另一端覆盖的东西。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('全部忽略'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await SyncRepository.instance.clearConflicts();
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Text(
          '读取冲突记录失败：$_error',
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      );
    }
    if (_entries.isEmpty) {
      return const SettingsEmptyState(
        icon: Icons.verified_outlined,
        message: '没有需要处理的同步冲突',
        hint: '两端都改过同一条内容时才会出现在这里。平时是空的。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsToolbar(
          children: [
            Text(
              '${_entries.length} 条待处理',
              style: const TextStyle(fontSize: SettingsLayout.hintFontSize),
            ),
            GlassActionButton.icon(
              onPressed: _busy ? null : _dismissAll,
              icon: const Icon(Icons.clear_all, size: 16),
              label: const Text('全部忽略'),
              tooltip: '只清掉提醒，不改动任何数据',
            ),
          ],
        ),
        Expanded(
          child: ListView.separated(
            itemCount: _entries.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) => _ConflictCard(
              entry: _entries[index],
              busy: _busy,
              onResolve: (choice) => _resolve(_entries[index], choice),
            ),
          ),
        ),
      ],
    );
  }
}

/// 处理完冲突后通知主页刷新列表的挂点。
///
/// 沿用 SyncService.onRemoteDataApplied 的思路：设置页不该反向依赖 Provider，
/// 由 main.dart 在启动时接一次。
class SyncServiceReloadHook {
  SyncServiceReloadHook._();

  static void Function()? onReload;

  static void notify() => onReload?.call();
}

/// 一条冲突：先说清是什么，再摆出口。
class _ConflictCard extends StatefulWidget {
  const _ConflictCard({
    required this.entry,
    required this.busy,
    required this.onResolve,
  });

  final SyncConflictEntry entry;
  final bool busy;
  final ValueChanged<ConflictResolution> onResolve;

  @override
  State<_ConflictCard> createState() => _ConflictCardState();
}

class _ConflictCardState extends State<_ConflictCard> {
  List<ConflictFieldDiff>? _diffs;
  String _title = '';
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  /// 冲突内容要翻外键（uid → 名字），是异步的；先渲染骨架再补内容。
  Future<void> _prepare() async {
    final entry = widget.entry;
    final title = await SyncTables.describe(
      entry.table,
      entry.localRow ?? entry.remoteRow,
      uidFallback: entry.entityUid,
    );
    final diffs = await SyncTables.diff(
      entry.table,
      local: entry.localRow,
      remote: entry.remoteRow,
    );
    if (!mounted) return;
    setState(() {
      _title = title;
      _diffs = diffs;
    });
  }

  String _when(int? millis) {
    if (millis == null || millis <= 0) return '时间未知';
    final at = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final scheme = Theme.of(context).colorScheme;
    final hint = TextStyle(
      fontSize: SettingsLayout.hintFontSize,
      color: Theme.of(context).hintColor,
    );
    final diffs = _diffs;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.call_split, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${entry.tableLabel} · $_title',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (entry.isSkipped)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '未能自动落库',
                    style: TextStyle(fontSize: 11, color: scheme.onErrorContainer),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            entry.remoteIsDelete
                ? '另一台设备删除了这一条，而本机对它还有没传上去的改动。'
                : (entry.isSkipped
                      ? '这一条与另一台设备的内容冲突（例如同一天有两份不同的调休安排），'
                            '自动同步时没能落库，已被跳过。'
                      : '本机与另一台设备都改过这一条，本机的内容被保留了下来。'),
            style: hint,
          ),
          const SizedBox(height: 6),
          Text(
            '本机：${_when(entry.localTime)}　云端：${_when(entry.remoteTime)}',
            style: hint.copyWith(fontSize: 12),
          ),
          if (diffs != null && diffs.isNotEmpty) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _expanded ? '收起差异' : '看差在哪里（${diffs.length} 处不同）',
                    style: hint.copyWith(color: scheme.primary),
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: 6),
              _DiffTable(diffs: diffs),
            ],
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              GlassActionButton(
                onPressed: widget.busy
                    ? null
                    : () => widget.onResolve(ConflictResolution.keepLocal),
                child: const Text('保留本机'),
              ),
              GlassActionButton(
                onPressed: widget.busy
                    ? null
                    : () => widget.onResolve(ConflictResolution.keepRemote),
                child: Text(entry.remoteIsDelete ? '跟随云端删除' : '采用云端'),
              ),
              // 「保留两份」只在有内容可复制时出现：一边是删除时没有第二份可留，
              // 摆一个必然失败的按钮比不摆更糟。
              if (entry.localRow != null && !entry.remoteIsDelete)
                GlassActionButton(
                  onPressed: widget.busy
                      ? null
                      : () => widget.onResolve(ConflictResolution.keepBoth),
                  child: const Text('两份都留'),
                ),
              GlassActionButton(
                onPressed: widget.busy ? null : () => widget.onResolve(
                  ConflictResolution.keepLocal,
                ),
                child: const Text('先放着'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 差异表格：字段 / 本机 / 云端。
class _DiffTable extends StatelessWidget {
  const _DiffTable({required this.diffs});

  final List<ConflictFieldDiff> diffs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final head = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: scheme.onSurfaceVariant,
    );
    final cell = const TextStyle(fontSize: 12.5);
    return Table(
      columnWidths: const {
        0: IntrinsicColumnWidth(),
        1: FlexColumnWidth(),
        2: FlexColumnWidth(),
      },
      border: TableBorder(
        horizontalInside: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      children: [
        TableRow(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('字段', style: head),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              child: Text('本机', style: head),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('云端', style: head),
            ),
          ],
        ),
        for (final diff in diffs)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(diff.label, style: cell),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                child: Text(diff.localText, style: cell),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  diff.remoteText,
                  style: cell.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

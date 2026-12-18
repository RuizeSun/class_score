import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/score_item_provider.dart';
import '../providers/score_provider.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'glass_buttons.dart';
import 'app_message.dart';
import 'glass_controls.dart';
import 'glass_inputs.dart';
import 'student_name_text.dart';

/// 评分记录条目（列表样式 + 操作逻辑的唯一实现）。
///
/// 「记录管理」与「图表分析」共用此组件，避免重复实现条目样式。
/// [record] 需为 `score_records.*` 关联查询结果，包含：
/// `target_name` / `target_student_number` / `target_include_in_group_total` /
/// `score_item_name`。
class ScoreRecordTile extends StatelessWidget {
  /// 记录数据
  final Map<String, dynamic> record;

  /// 批量选择模式：显示勾选框，点击整行切换选中状态
  final bool batchMode;

  /// 当前是否被选中（仅批量模式生效）
  final bool selected;

  /// 批量模式下切换选中状态
  final VoidCallback? onToggleSelect;

  /// 是否已解锁：解锁后才显示编辑/查看修改记录/删除按钮
  final bool isUnlocked;

  /// 自定义「编辑记录」行为；为空时使用内置标准流程
  final VoidCallback? onEdit;

  /// 自定义「查看修改记录」行为；为空时使用内置标准流程
  final VoidCallback? onShowHistory;

  /// 自定义「删除」行为；为空时使用内置标准流程
  final VoidCallback? onDelete;

  /// 记录被修改/删除成功后回调，供页面刷新自身数据
  final VoidCallback? onMutated;

  const ScoreRecordTile({
    super.key,
    required this.record,
    this.batchMode = false,
    this.selected = false,
    this.onToggleSelect,
    this.isUnlocked = false,
    this.onEdit,
    this.onShowHistory,
    this.onDelete,
    this.onMutated,
  });

  Future<void> _handleEdit(BuildContext context) async {
    if (onEdit != null) {
      onEdit!();
      return;
    }
    final changed = await RecordActions.editRecord(context, record);
    if (changed) onMutated?.call();
  }

  Future<void> _handleShowHistory(BuildContext context) async {
    if (onShowHistory != null) {
      onShowHistory!();
      return;
    }
    await RecordActions.showHistory(context, record);
  }

  Future<void> _handleDelete(BuildContext context) async {
    if (onDelete != null) {
      onDelete!();
      return;
    }
    final deleted = await RecordActions.deleteRecords(context, [record]);
    if (deleted) onMutated?.call();
  }

  /// 窄栏阈值：低于该宽度时把「编辑 / 查看修改记录 / 删除」收进溢出菜单，
  /// 保证「姓名#学号」与分数不被操作按钮挤掉（左右分栏的右栏常见情形）。
  static const double compactBreakpoint = 560;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => _buildTile(
        context,
        compact: constraints.maxWidth < compactBreakpoint,
      ),
    );
  }

  Widget _buildTile(BuildContext context, {required bool compact}) {
    final r = record;
    final score = (r['score'] as num).toDouble();
    final isPositive = score >= 0;
    final time = r['create_time'] as String? ?? '';
    // Format time display
    final displayTime = time.length >= 19
        ? time.replaceFirst('T', ' ').substring(0, 19)
        : time;

    final studentNumber = r['target_student_number'] as String? ?? '';
    // 姓名#学号（学号灰色）；小组记录的学号为空，只显示名称
    final titleSpan = StudentDisplay.span(
      name: r['target_name'] as String? ?? '(未知)',
      studentNumber: studentNumber,
    );

    // 该学生是否不参与小组总分统计
    final notInGroupTotal =
        r['target_type'] == 'student' &&
        ((r['target_include_in_group_total'] as int?) ?? 1) == 0;

    // 是否由快速评分产生
    final isQuick = (r['is_quick'] as num? ?? 0) != 0;

    // 构建原因/评分项文本
    final scoreItemName = r['score_item_name'] as String? ?? '';
    final customName = r['custom_name'] as String? ?? '';
    final reason = r['reason'] as String? ?? '';

    // 构建显示文本：同时显示评分项和变动原因
    String? displayReason;
    final hasScoreItem = scoreItemName.isNotEmpty || customName.isNotEmpty;
    final hasReason = reason.isNotEmpty;

    if (hasScoreItem && hasReason) {
      final itemText = scoreItemName.isNotEmpty ? scoreItemName : customName;
      displayReason = '$itemText · $reason';
    } else if (hasScoreItem) {
      displayReason = scoreItemName.isNotEmpty ? scoreItemName : customName;
    } else if (hasReason) {
      displayReason = reason;
    }

    // 快速评分记录：标识来源，未填写原因时提示
    if (isQuick) {
      displayReason =
          '快速评分 · '
          '${displayReason?.isNotEmpty == true ? displayReason : '未填写原因'}';
    }

    // 构建subtitle内容
    String subtitleContent;
    if (displayReason != null && displayReason.isNotEmpty) {
      subtitleContent = '$displayReason\n$displayTime';
    } else {
      subtitleContent = displayTime;
    }

    final showActions = !batchMode && isUnlocked;

    return ListTile(
      leading: batchMode
          ? GlassCheckbox(
              value: selected,
              onChanged: (_) => onToggleSelect?.call(),
            )
          : null,
      selected: selected,
      tileColor: batchMode && selected
          ? Colors.blueGrey.withValues(alpha: 0.08)
          : null,
      onTap: batchMode ? () => onToggleSelect?.call() : null,
      title: Row(
        children: [
          Flexible(
            child: Text.rich(titleSpan, overflow: TextOverflow.ellipsis),
          ),
          if (notInGroupTotal) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.orange.shade100,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '不参与小组总分',
                style: TextStyle(fontSize: 11, color: Colors.orange.shade800),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        subtitleContent,
        maxLines: displayReason != null && displayReason.isNotEmpty ? 2 : 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            score.toStringAsFixed(1),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: isPositive ? Colors.green : Colors.red,
            ),
          ),
          if (showActions) ...[
            const SizedBox(width: 8),
            // 窄栏：操作收进溢出菜单，优先保证姓名与分数可读
            if (compact)
              // 溢出菜单用 GlassMenu：Material 的 PopupMenuButton 会自己画一块
              // 深色 elevation 阴影 + 灰底 Tooltip，和整片玻璃对不上（用户报的
              // 「阴影不对」说的就是它）。
              GlassMenu(
                menuWidth: 190,
                autoAdjustToScreen: true,
                settings: overlayGlassSettings,
                // Windows Impeller 下 GlassMenu/GlassPopover 默认走 BlendGroup，浮层内容
                // 会整体不绘制（只剩一块空玻璃）；platformViewBackdrop 让它们退回
                // BackdropFilter 路径，才能正常显示。
                platformViewBackdrop: true,
                triggerBuilder: (context, toggle) => GlassIconAction(
                  tooltip: '更多操作',
                  icon: const Icon(Icons.more_vert, size: 20),
                  size: 36,
                  foregroundColor: Colors.blueGrey,
                  onPressed: toggle,
                ),
                items: [
                  GlassMenuItem(
                    title: '编辑记录',
                    icon: const Icon(Icons.edit_outlined),
                    onTap: () => _handleEdit(context),
                  ),
                  GlassMenuItem(
                    title: '查看修改记录',
                    icon: const Icon(Icons.history),
                    onTap: () => _handleShowHistory(context),
                  ),
                  GlassMenuItem(
                    title: '删除',
                    icon: const Icon(Icons.delete_outline),
                    isDestructive: true,
                    onTap: () => _handleDelete(context),
                  ),
                ],
              )
            else ...[
              // 编辑记录（修改分值/变动原因/评分项关联；所有记录可用）
              GlassIconAction(
                tooltip: '编辑记录',
                icon: const Icon(Icons.edit, size: 20),
                size: 34,
                foregroundColor: Colors.blueGrey,
                onPressed: () => _handleEdit(context),
              ),
              const SizedBox(width: 4),
              // 查看该记录的修改记录
              GlassIconAction(
                tooltip: '查看修改记录',
                icon: const Icon(Icons.history, size: 20),
                size: 34,
                foregroundColor: Colors.blueGrey,
                onPressed: () => _handleShowHistory(context),
              ),
              const SizedBox(width: 4),
              // 单条删除（移入回收站；批量模式下交由批量删除处理）
              GlassIconAction(
                icon: const Icon(Icons.delete, size: 20),
                size: 34,
                onPressed: () => _handleDelete(context),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// 评分记录的通用操作：编辑 / 查看修改记录 / 删除（移入回收站）。
///
/// 「记录管理」与「图表分析」共用，保证行为与文案一致。
class RecordActions {
  const RecordActions._();

  /// 编辑单条记录（分值/变动原因/评分项关联）。返回是否保存成功。
  static Future<bool> editRecord(
    BuildContext context,
    Map<String, dynamic> r,
  ) async {
    final scoreProvider = context.read<ScoreProvider>();
    final formKey = GlobalKey<_EditRecordFormState>();
    final result = await GlassDialog.show<_EditRecordResult>(
      context: context,
      title: '编辑记录',
      maxWidth: 420,
      barrierDismissible: true,
      content: _EditRecordForm(
        key: formKey,
        currentScore: (r['score'] as num).toDouble(),
        currentReason: (r['reason'] as String? ?? ''),
        currentItemId: r['score_item_id'] as int?,
        currentCustom: (r['custom_name'] as String? ?? ''),
      ),
      actions: [
        GlassDialogAction(
          label: '取消',
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(),
        ),
        GlassDialogAction(
          label: '保存',
          isPrimary: true,
          onPressed: () {
            final submitted = formKey.currentState?.submit();
            if (submitted == null) return;
            Navigator.of(context, rootNavigator: true).pop(submitted);
          },
        ),
      ],
    );
    if (result == null || !context.mounted) return false;

    if (!scoreProvider.isScoreAllowed(result.score)) {
      showAppToast(
        context,
        message: '分值不在允许范围内，无法保存',
        type: GlassToastType.warning,
      );
      return false;
    }
    await scoreProvider.editScoreRecord(
      id: r['id'] as int,
      score: result.score,
      reason: result.reason,
      scoreItemId: result.scoreItemId,
      customName: result.customName,
    );
    if (!context.mounted) return false;
    showAppToast(context, message: '记录已修改');
    return true;
  }

  /// 查看某条记录的修改记录（新增/补充变动原因/修改/删除）。
  static Future<void> showHistory(
    BuildContext context,
    Map<String, dynamic> r,
  ) async {
    final provider = context.read<ScoreProvider>();
    final logs = await provider.getRecordLogs(r['id'] as int);
    if (!context.mounted) return;
    final name = r['target_name'] as String? ?? '(未知)';
    final number = r['target_student_number'] as String? ?? '';
    await GlassDialog.show<void>(
      context: context,
      title: number.isEmpty ? '$name 的修改记录' : '$name#$number 的修改记录',
      maxWidth: 520,
      barrierDismissible: true,
      content: _RecordHistoryList(logs: logs),
      actions: [
        GlassDialogAction(
          label: '关闭',
          isPrimary: true,
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
  }

  /// 批量删除确认并执行（单条删除同样适用）。返回是否删除成功。
  /// [onDeleted] 在删除成功后回调被删除的记录 id，供页面清理选中状态。
  static Future<bool> deleteRecords(
    BuildContext context,
    List<Map<String, dynamic>> targets, {
    ValueChanged<List<int>>? onDeleted,
  }) async {
    if (targets.isEmpty) return false;
    final ids = targets.map((r) => r['id'] as int).toList();
    final isSingle = targets.length == 1;
    // 删除实际是「移入回收站，保留 7 天可恢复」，文案必须如实说明；
    // 成功后 toast 带「撤销」，直接按本次归档 id 恢复，不用去翻回收站。
    final confirmed = await GlassDialog.show<bool>(
      context: context,
      title: isSingle ? '确认删除' : '批量删除',
      message: isSingle
          ? '这条评分记录将被移入回收站，可在 7 天内从回收站恢复。'
          : '选中的 ${targets.length} 条评分记录将被移入回收站，可在 7 天内从回收站恢复。',
      barrierDismissible: true,
      actions: [
        GlassDialogAction(
          label: '取消',
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(false),
        ),
        GlassDialogAction(
          label: '删除',
          isPrimary: true,
          isDestructive: true,
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(true),
        ),
      ],
    );
    if (confirmed != true || !context.mounted) return false;
    final archiveIds = await context
        .read<ScoreProvider>()
        .deleteScoreRecords(ids);
    if (!context.mounted) return false;
    onDeleted?.call(ids);
    final messengerContext = context;
    showAppToast(
      context,
      message: '已删除 ${targets.length} 条评分记录，已移入回收站',
      action: archiveIds.isEmpty
          ? null
          : GlassToastAction(
              label: '撤销',
              onPressed: () => _undoDelete(messengerContext, archiveIds),
            ),
    );
    return true;
  }

  /// 撤销一次删除：按归档 id 把记录恢复回 score_records（保留原主键与 uid）。
  static Future<void> _undoDelete(
    BuildContext context,
    List<int> archiveIds,
  ) async {
    if (!context.mounted) return;
    final provider = context.read<ScoreProvider>();
    var restored = 0;
    try {
      for (final archiveId in archiveIds) {
        restored += await provider.restoreRecordFromArchive(archiveId);
      }
    } catch (_) {
      if (!context.mounted) return;
      showAppToast(
        context,
        message: '撤销失败，请到回收站手动恢复',
        type: GlassToastType.error,
      );
      return;
    }
    if (!context.mounted) return;
    if (restored > 0) {
      showAppToast(context, message: '已恢复 $restored 条评分记录');
    } else {
      showAppToast(
        context,
        message: '恢复失败：对应学生或小组可能已被删除',
        type: GlassToastType.warning,
      );
    }
  }
}

/// 编辑记录对话框的返回结果。
class _EditRecordResult {
  final double score;
  final int? scoreItemId; // null 表示自定义/不关联预设
  final String customName;
  final String reason;

  _EditRecordResult({
    required this.score,
    this.scoreItemId,
    this.customName = '',
    this.reason = '',
  });
}

/// 编辑单条评分记录（分值/变动原因/评分项关联）的表单内容。
/// 外壳与动作按钮由 [GlassDialog.show] 提供；本组件只管表单与校验。
class _EditRecordForm extends StatefulWidget {
  final double currentScore;
  final String currentReason;
  final int? currentItemId;
  final String currentCustom;

  const _EditRecordForm({
    super.key,
    required this.currentScore,
    required this.currentReason,
    this.currentItemId,
    this.currentCustom = '',
  });

  @override
  State<_EditRecordForm> createState() => _EditRecordFormState();
}

class _EditRecordFormState extends State<_EditRecordForm> {
  late final TextEditingController _scoreController;
  late final TextEditingController _reasonController;
  late final TextEditingController _customController;
  late int? _chosenItemId;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _scoreController = TextEditingController(
      text: widget.currentScore.toString(),
    );
    _reasonController = TextEditingController(text: widget.currentReason);
    _customController = TextEditingController(text: widget.currentCustom);
    _chosenItemId = widget.currentItemId;
  }

  @override
  void dispose() {
    _scoreController.dispose();
    _reasonController.dispose();
    _customController.dispose();
    super.dispose();
  }

  /// 校验并返回结果；校验失败返回 null 并在表单内显示错误。
  _EditRecordResult? submit() {
    final score = double.tryParse(_scoreController.text.trim());
    if (score == null) {
      setState(() => _error = '请输入有效的分值（可含负号与小数，如 0.5 或 -1）');
      return null;
    }
    if (!context.read<ScoreProvider>().isScoreAllowed(score)) {
      setState(() => _error = '分值不在当前允许范围内，无法保存');
      return null;
    }
    return _EditRecordResult(
      score: score,
      scoreItemId: _chosenItemId,
      customName: _customController.text.trim(),
      reason: _reasonController.text.trim(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = context.read<ScoreItemProvider>().items;
    final isCustom = _chosenItemId == null;
    return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  _error,
                  style: TextStyle(color: Colors.red.shade700, fontSize: 13),
                ),
              ),
            GlassInput(
              controller: _scoreController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              label: '分值',
              hint: '请输入分值（支持小数，如 0.5 或 -1）',
            ),
            const SizedBox(height: 12),
            GlassDropdownField<int?>(
              key: ValueKey('item_$_chosenItemId'),
              initialValue: _chosenItemId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '评分项',
                border: OutlineInputBorder(),
                hintText: '选择预设（自定义则不填）',
              ),
              items: [
                const DropdownMenuItem<int?>(
                  value: null,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('自定义'),
                  ),
                ),
                ...items.map(
                  (item) => DropdownMenuItem<int?>(
                    value: item.id,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          (item.defaultScore > 0 ? '+' : '') +
                              item.defaultScore.toStringAsFixed(1),
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              onChanged: (v) => setState(() => _chosenItemId = v),
            ),
            if (isCustom) ...[
              const SizedBox(height: 12),
              GlassInput(
                controller: _customController,
                label: '评分项名称（自定义）',
                hint: '如：考勤扣分、作业加分（不填则清除评分项）',
              ),
            ],
            const SizedBox(height: 12),
            GlassTextAreaInput(
              controller: _reasonController,
              label: '变动原因',
              hint: '请输入具体变动原因（可选）',
            ),
          ],
    );
  }
}

/// 修改记录列表（玻璃弹窗外壳内的滚动内容）。
class _RecordHistoryList extends StatelessWidget {
  final List<Map<String, dynamic>> logs;

  const _RecordHistoryList({required this.logs});

  String _fmtTime(String iso) {
    if (iso.length < 19) return iso;
    return iso.replaceFirst('T', ' ').substring(0, 19);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
        width: 460,
        height: 380,
        child: logs.isEmpty
            ? const Center(child: Text('暂无修改记录'))
            : ListView.builder(
                itemCount: logs.length,
                itemBuilder: (_, i) {
                  final log = logs[i];
                  final action = log['action_type'] as String? ?? 'update';
                  final content = log['content'] as String? ?? '';
                  final time = log['log_time'] as String? ?? '';
                  final (
                    IconData icon,
                    String label,
                    Color color,
                  ) = switch (action) {
                    'create' => (
                      Icons.add_circle_outline,
                      '新增记录',
                      Colors.green.shade700,
                    ),
                    'supplement' => (
                      Icons.note_add_outlined,
                      '补充变动原因',
                      Colors.blue.shade700,
                    ),
                    'delete' => (
                      Icons.delete_outline,
                      '删除',
                      Colors.red.shade700,
                    ),
                    _ => (Icons.edit_outlined, '修改', Colors.orange.shade800),
                  };
                  final subtitle = content.isNotEmpty
                      ? '$content\n${_fmtTime(time)}'
                      : _fmtTime(time);
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, color: color, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                label,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: color,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
    );
  }
}

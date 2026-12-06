import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../models/score_item.dart';
import '../../providers/score_item_provider.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_inputs.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// Show dialog to add or edit a score item.
void showScoreItemDialog(BuildContext context, {ScoreItem? item}) {
  final nameController = TextEditingController(text: item?.name ?? '');
  final scoreController = TextEditingController(
    text: item?.defaultScore.toString() ?? '',
  );
  final descController = TextEditingController(text: item?.description ?? '');

  GlassDialog.show<void>(
    context: context,
    title: item == null ? '添加评分项' : '编辑评分项',
    barrierDismissible: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GlassInput(
          controller: nameController,
          label: '评分项名称',
          autofocus: true,
        ),
        const SizedBox(height: 12),
        GlassInput(
          controller: scoreController,
          label: '默认分值',
          hint: '支持小数，如 -1 或 +0.5',
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
        ),
        const SizedBox(height: 12),
        GlassTextAreaInput(
          controller: descController,
          label: '描述（可选）',
          minLines: 2,
          maxLines: 2,
        ),
      ],
    ),
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
      GlassDialogAction(
        label: '确定',
        isPrimary: true,
        onPressed: () {
          final name = nameController.text.trim();
          final scoreText = scoreController.text.trim();
          if (name.isEmpty || scoreText.isEmpty) return;
          final score = double.tryParse(scoreText);
          if (score == null) return;

          final newItem = ScoreItem(
            name: name,
            defaultScore: score,
            description: descController.text.trim(),
          );
          if (item == null) {
            context.read<ScoreItemProvider>().addItem(newItem);
          } else {
            context.read<ScoreItemProvider>().updateItem(item.id!, newItem);
          }
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    ],
  );
}

class ScoreItemsManagementView extends StatelessWidget {
  const ScoreItemsManagementView({super.key, required this.onShowItemDialog});

  final void Function({ScoreItem? item}) onShowItemDialog;

  Future<void> _confirmDelete(BuildContext context, ScoreItem item) async {
    final confirmed = await confirmSettings(
      context,
      title: '确认删除',
      message: '确定删除评分项"${item.name}"吗？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    await context.read<ScoreItemProvider>().deleteItem(item.id!);
  }

  @override
  Widget build(BuildContext context) {
    final items = context.watch<ScoreItemProvider>().items;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsToolbar(
          children: [
            GlassActionButton.icon(
              onPressed: () => onShowItemDialog(),
              icon: const Icon(Icons.add),
              label: const Text('添加评分项'),
              variant: GlassActionVariant.prominent,
            ),
          ],
        ),
        Expanded(
          child: items.isEmpty
              ? const SettingsEmptyState(
                  icon: Icons.list_alt_outlined,
                  message: '暂无预设评分项',
                  hint: '点击上方"添加评分项"创建第一个评分项',
                )
              : ListView(
                  children: [
                    SettingsGroupCard(
                      children: [
                        for (final item in items)
                          GlassListTile(
                            leading: const Icon(Icons.list_alt_outlined),
                            title: Text(item.name),
                            subtitle: Text(
                              '${item.defaultScore.toStringAsFixed(1)} 分'
                              '${item.description.isNotEmpty ? '  •  ${item.description}' : ''}',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.edit),
                                    tooltip: '编辑评分项',
                                    size: 36,
                                    onPressed: () =>
                                        onShowItemDialog(item: item),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.delete),
                                    tooltip: '删除评分项',
                                    size: 36,
                                    onPressed: () =>
                                        _confirmDelete(context, item),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../models/group.dart';
import '../../providers/group_provider.dart';
import '../../providers/student_provider.dart';
import '../../database/database_helper.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/glass_inputs.dart';
import '../../widgets/student_name_text.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// Show dialog to add or edit a group.
void showGroupDialog(BuildContext context, {Group? group}) {
  final controller = TextEditingController(text: group?.name ?? '');
  // 表单里的错误提示要能改写对话框内部状态，而 actions 在 StatefulBuilder 之外，
  // 所以先把 setter 接出来（内容构建时赋值），action 里再回调。
  StateSetter? setDialogState;

  GlassDialog.show<void>(
    context: context,
    title: group == null ? '添加小组' : '编辑小组',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (ctx, setLocalState) {
        setDialogState = setLocalState;
        return GlassInput(
          controller: controller,
          label: '小组名称',
          autofocus: true,
        );
      },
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
          final name = controller.text.trim();
          if (name.isEmpty) return;
          // 禁止创建 / 改名为「未分组」：系统已内置该默认分组，重名会让
          // 「未分组」这个落点变得有歧义。
          if (name == '未分组') {
            setDialogState?.call(() {});
            showSettingsMessage(
              context,
              message: group == null
                  ? '不能创建名为"未分组"的分组，系统已内置该默认分组'
                  : '不能将分组名称修改为"未分组"，这是系统保留名称',
              type: GlassToastType.warning,
            );
            return;
          }
          if (group == null) {
            context.read<GroupProvider>().addGroup(name);
          } else {
            context.read<GroupProvider>().updateGroup(group.id!, name);
          }
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    ],
  );
}

/// Show a simple dialog listing members of a group.
Future<void> showGroupMembers(BuildContext context, Group group) async {
  final students = await DatabaseHelper.instance.getStudentsWithGroupName(
    groupId: group.id,
  );
  if (!context.mounted) return;
  await showGlassPanel<void>(
    context,
    maxWidth: 520,
    builder: (ctx) => ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 480),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Text(
              '${group.name} - 成员列表',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          if (students.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Text('暂无成员'),
            )
          else
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 8),
                child: SettingsGroupCard(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    for (final student in students)
                      GlassListTile(
                        // 姓名#学号（学号灰色）
                        title: StudentNameText(
                          name: student['name'] as String,
                          studentNumber:
                              (student['student_number'] as String?) ?? '',
                        ),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: GlassOnSolid(
                child: GlassActionButton(
                  onPressed: () => Navigator.of(ctx, rootNavigator: true).pop(),
                  child: const Text('关闭'),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Show a rich group members dialog with batch selection and move support.
Future<void> showGroupMembersWithBatch(
  BuildContext context,
  Group group,
) async {
  final students = await DatabaseHelper.instance.getStudentsWithGroupName(
    groupId: group.id,
  );
  if (!context.mounted) return;

  final allGroups = await DatabaseHelper.instance.getGroups();

  await showGlassPanel<void>(
    context,
    maxWidth: 520,
    maxHeight: 620,
    builder: (ctx) => _GroupMembersDialog(
      group: group,
      students: students,
      allGroups: allGroups,
    ),
  );
}

/// 小组成员对话框 - 支持多选和批量移动
class _GroupMembersDialog extends StatefulWidget {
  final Group group;
  final List<Map<String, dynamic>> students;
  final List<Map<String, dynamic>> allGroups;

  const _GroupMembersDialog({
    required this.group,
    required this.students,
    required this.allGroups,
  });

  @override
  State<_GroupMembersDialog> createState() => _GroupMembersDialogState();
}

class _GroupMembersDialogState extends State<_GroupMembersDialog> {
  Set<int> _selectedStudentIds = {};
  bool _isSelectionMode = false;
  int? _targetGroupId;

  bool get _isUnassignedOptionSelected => _targetGroupId == null;

  void _toggleSelection(int studentId) {
    setState(() {
      if (_selectedStudentIds.contains(studentId)) {
        _selectedStudentIds.remove(studentId);
        if (_selectedStudentIds.isEmpty) {
          _isSelectionMode = false;
        }
      } else {
        _selectedStudentIds.add(studentId);
        _isSelectionMode = true;
      }
    });
  }

  void _selectAll() {
    setState(() {
      if (_selectedStudentIds.length == widget.students.length) {
        _selectedStudentIds.clear();
        _isSelectionMode = false;
      } else {
        _selectedStudentIds = widget.students
            .map((s) => s['id'] as int)
            .toSet();
        _isSelectionMode = true;
      }
    });
  }

  void _clearSelection() {
    setState(() {
      _selectedStudentIds.clear();
      _isSelectionMode = false;
    });
  }

  Future<void> _batchMoveStudents() async {
    if (_selectedStudentIds.isEmpty || _targetGroupId == null) return;

    final studentProvider = context.read<StudentProvider>();
    await studentProvider.batchUpdateStudentsGroup(
      studentIds: _selectedStudentIds.toList(),
      groupId: _targetGroupId,
    );

    if (context.mounted) {
      Navigator.pop(context);
      context.read<GroupProvider>().loadGroups();
      showSettingsMessage(
        context,
        message:
            '已成功将 ${_selectedStudentIds.length} 名学生移动到'
            '${_isUnassignedOptionSelected ? "未分组" : widget.allGroups.firstWhere((g) => g['id'] == _targetGroupId, orElse: () => {'name': '未知'})['name']}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${widget.group.name} - 成员列表',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.students.isNotEmpty)
                GlassOnSolid(
                  child: GlassActionButton(
                    onPressed: _isSelectionMode ? _clearSelection : _selectAll,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    fontSize: 13,
                    child: Text(_isSelectionMode ? '取消选择' : '全选'),
                  ),
                ),
            ],
          ),
        ),
        if (_isSelectionMode) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: GlassContainer.card(
              padding: const EdgeInsets.all(12),
              surfaceStyle: GlassSurfaceStyle.solid,
              shape: const LiquidRoundedSuperellipse(borderRadius: 14),
              color: scheme.primary.withValues(alpha: 0.10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '已选择 ${_selectedStudentIds.length} 名学生',
                        style: TextStyle(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '选择目标小组：',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                  const SizedBox(height: 4),
                  GlassRadioTile(
                    title: const Text('未分组'),
                    selected: _targetGroupId == null,
                    onTap: () => setState(() => _targetGroupId = null),
                    dense: true,
                  ),
                  for (final g in widget.allGroups.where(
                    (g) => g['id'] != widget.group.id,
                  ))
                    GlassRadioTile(
                      title: Text(g['name'] as String),
                      selected: _targetGroupId == (g['id'] as int?),
                      onTap: () =>
                          setState(() => _targetGroupId = g['id'] as int?),
                      dense: true,
                    ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: GlassOnSolid(
                      child: GlassActionButton.icon(
                        onPressed: _targetGroupId != null
                            ? _batchMoveStudents
                            : null,
                        icon: const Icon(Icons.group_add),
                        label: const Text('移动到所选小组'),
                        variant: GlassActionVariant.prominent,
                        tintColor: Colors.green.withValues(alpha: 0.6),
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (widget.students.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Text('暂无成员'),
          )
        else
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 8),
              child: SettingsGroupCard(
                margin: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final s in widget.students)
                    GlassCheckboxTile(
                      dense: true,
                      value: _selectedStudentIds.contains(s['id'] as int),
                      onChanged: (_) => _toggleSelection(s['id'] as int),
                      // 姓名#学号（学号灰色）
                      title: StudentNameText(
                        name: s['name'] as String,
                        studentNumber: (s['student_number'] as String?) ?? '',
                      ),
                    ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: Align(
            alignment: Alignment.centerRight,
            child: GlassOnSolid(
              child: GlassActionButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 可嵌入 SettingsHubPage 的分组管理视图（不包含 Scaffold/AppBar）。
class GroupManagementView extends StatelessWidget {
  const GroupManagementView({
    super.key,
    required this.onShowGroupDialog,
    required this.onShowGroupMembers,
  });

  final void Function({Group? group}) onShowGroupDialog;
  final void Function(Group group) onShowGroupMembers;

  Future<void> _confirmDelete(BuildContext context, Group group) async {
    final confirmed = await confirmSettings(
      context,
      title: '确认删除',
      message: '确定删除"${group.name}"及其所有学生吗？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    await context.read<GroupProvider>().deleteGroup(group.id!);
  }

  @override
  Widget build(BuildContext context) {
    final groups = context.watch<GroupProvider>().groups;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsToolbar(
          children: [
            GlassActionButton.icon(
              onPressed: () => onShowGroupDialog(),
              icon: const Icon(Icons.add),
              label: const Text('添加小组'),
              variant: GlassActionVariant.prominent,
            ),
          ],
        ),
        Expanded(
          child: groups.isEmpty
              ? const SettingsEmptyState(
                  icon: Icons.groups_outlined,
                  message: '暂无分组',
                  hint: '点击上方"添加小组"创建第一个小组',
                )
              : ListView(
                  children: [
                    SettingsGroupCard(
                      children: [
                        for (final group in groups)
                          GlassListTile(
                            leading: const Icon(Icons.groups_outlined),
                            title: Text(group.name),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.group),
                                    tooltip: '查看成员',
                                    size: 36,
                                    onPressed: () =>
                                        onShowGroupMembers(group),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.edit),
                                    tooltip: '编辑小组',
                                    size: 36,
                                    onPressed: () =>
                                        onShowGroupDialog(group: group),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.delete),
                                    tooltip: '删除小组',
                                    size: 36,
                                    onPressed: () {
                                      if (group.name == '未分组') {
                                        showSettingsMessage(
                                          context,
                                          message: '不能删除默认分组"未分组"',
                                          type: GlassToastType.warning,
                                        );
                                        return;
                                      }
                                      _confirmDelete(context, group);
                                    },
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

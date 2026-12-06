import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../models/student.dart';
import '../../models/group.dart';
import '../../providers/student_provider.dart';
import '../../providers/group_provider.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/glass_inputs.dart';
import '../../widgets/student_name_text.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// Show dialog to add or edit a student.
void showStudentDialog(BuildContext context, {Student? student}) {
  final nameController = TextEditingController(text: student?.name ?? '');
  final studentNumberController = TextEditingController(
    text: student?.studentNumber ?? '',
  );
  final groups = context.read<GroupProvider>().groups;

  // 查找数据库中"未分组"分组的 id
  final defaultGroupId = groups
      .firstWhere(
        (g) => g.name == '未分组',
        orElse: () => Group(id: -1, name: '未分组'),
      )
      .id;

  // 如果学生属于"未分组"分组或 group_id 为 0，将 selectedGroupId 设为 null
  int? selectedGroupId;
  if (student == null) {
    selectedGroupId = null;
  } else if (student.groupId == null || student.groupId == 0) {
    selectedGroupId = null;
  } else if (student.groupId == defaultGroupId) {
    selectedGroupId = null;
  } else {
    selectedGroupId = student.groupId;
  }

  // 是否参与小组总分统计，默认开启
  bool includeInGroupTotal = student?.includeInGroupTotal ?? true;

  StateSetter? setDialogState;

  GlassDialog.show<void>(
    context: context,
    title: student == null ? '添加学生' : '编辑学生',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (ctx, setLocalState) {
        setDialogState = setLocalState;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlassInput(
              controller: nameController,
              label: '学生姓名',
              autofocus: true,
            ),
            const SizedBox(height: 12),
            GlassInput(
              controller: studentNumberController,
              label: '学号',
              hint: '请输入唯一学号（留空则自动生成）',
            ),
            const SizedBox(height: 16),
            GlassDropdownField<int?>(
              initialValue: selectedGroupId,
              decoration: const InputDecoration(labelText: '所属小组'),
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('未分组')),
                ...groups
                    .where((g) => g.name != '未分组')
                    .map(
                      (g) => DropdownMenuItem(value: g.id, child: Text(g.name)),
                    ),
              ],
              onChanged: (v) {
                setDialogState?.call(() {
                  selectedGroupId = v;
                });
              },
            ),
            const SizedBox(height: 8),
            GlassSwitchTile(
              value: includeInGroupTotal,
              onChanged: (v) {
                setDialogState?.call(() {
                  includeInGroupTotal = v;
                });
              },
              title: const Text('加入小组总分统计'),
              subtitle: const Text('关闭后该学生的分数不计入其小组总分'),
            ),
          ],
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
        onPressed: () async {
          final name = nameController.text.trim();
          final studentNumber = studentNumberController.text.trim();
          if (name.isEmpty) return;
          if (student == null) {
            await context.read<StudentProvider>().addStudent(
              name,
              studentNumber,
              selectedGroupId,
              includeInGroupTotal: includeInGroupTotal,
            );
            // 可能会自动创建"未分组"默认分组，因此这里刷新一次分组列表。
            await context.read<GroupProvider>().loadGroups();
          } else {
            await context.read<StudentProvider>().updateStudent(
              student.id!,
              name,
              studentNumber,
              selectedGroupId,
              includeInGroupTotal: includeInGroupTotal,
            );
            await context.read<GroupProvider>().loadGroups();
          }
          if (!context.mounted) return;
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    ],
  );
}

class StudentManagementView extends StatefulWidget {
  const StudentManagementView({super.key, required this.onShowStudentDialog});

  final void Function({Student? student}) onShowStudentDialog;

  @override
  _StudentManagementViewState createState() => _StudentManagementViewState();
}

class _StudentManagementViewState extends State<StudentManagementView> {
  Set<int> _selectedStudentIds = {};
  bool _isSelectionMode = false;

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

  void _selectAll(List<Map<String, dynamic>> students) {
    setState(() {
      if (_selectedStudentIds.length == students.length) {
        _selectedStudentIds.clear();
        _isSelectionMode = _selectedStudentIds.isNotEmpty;
      } else {
        _selectedStudentIds = students.map((s) => s['id'] as int).toSet();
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

  void _showBatchAddToGroupDialog() {
    final studentProvider = context.read<StudentProvider>();
    final selectedStudents = studentProvider.students.where((s) {
      return _selectedStudentIds.contains(s.id);
    }).toList();

    if (selectedStudents.isNotEmpty) {
      StudentProvider.showBatchAddToGroupDialog(context, selectedStudents);
    }
  }

  Future<void> _batchDeleteStudents() async {
    final confirmed = await confirmSettings(
      context,
      title: '确认批量删除',
      message: '确定删除选中的 ${_selectedStudentIds.length} 名学生吗？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    final provider = context.read<StudentProvider>();
    // 一次备份 + 一条 SQL 删完 + 一次重载（逐条删会成倍放大开销）
    final ids = _selectedStudentIds.toList();
    await runBusy(
      context,
      () => provider.deleteStudents(ids),
      message: '正在删除学生…',
    );
    if (!mounted) return;
    _clearSelection();
    showSettingsMessage(
      context,
      message: '已删除选中的学生',
      type: GlassToastType.warning,
    );
  }

  @override
  Widget build(BuildContext context) {
    final students = context.watch<StudentProvider>().studentsWithGroup;
    final groups = context.watch<GroupProvider>().groups;
    final filterGroupId = context.watch<StudentProvider>().filterGroupId;

    return Column(
      children: [
        SettingsToolbar(
          children: [
            // Filter by group dropdown
            SizedBox(
              width: 240,
              child: GlassDropdownField<int?>(
                initialValue: filterGroupId,
                decoration: const InputDecoration(
                  labelText: '筛选小组',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                items: [
                  const DropdownMenuItem(value: null, child: Text('全部小组')),
                  ...groups.map(
                    (g) => DropdownMenuItem(value: g.id, child: Text(g.name)),
                  ),
                ],
                onChanged: (v) {
                  _clearSelection();
                  context.read<StudentProvider>().loadStudents(groupId: v);
                },
              ),
            ),
            // Batch operation button
            if (_isSelectionMode)
              GlassActionButton.icon(
                onPressed: _showBatchAddToGroupDialog,
                icon: const Icon(Icons.group_add),
                label: const Text('添加到小组'),
                variant: GlassActionVariant.prominent,
              ),
            if (_isSelectionMode)
              GlassActionButton.icon(
                onPressed: _batchDeleteStudents,
                icon: const Icon(Icons.delete),
                label: const Text('删除'),
                variant: GlassActionVariant.prominent,
                tintColor: Colors.red.withValues(alpha: 0.55),
                foregroundColor: Colors.white,
              ),
            if (_isSelectionMode)
              GlassActionButton.icon(
                onPressed: _clearSelection,
                icon: const Icon(Icons.close),
                label: const Text('取消选择'),
              ),
            // Import students from CSV / Excel
            // 导入菜单用 GlassMenu：Material 的 PopupMenuButton 自带的深色
            // elevation 阴影与灰底 Tooltip 和整片玻璃对不上。
            GlassMenu(
              menuWidth: 200,
              autoAdjustToScreen: true,
              settings: overlayGlassSettings,
              // Windows Impeller 下 GlassMenu/GlassPopover 默认走 BlendGroup，浮层内容
              // 会整体不绘制（只剩一块空玻璃）；platformViewBackdrop 让它们退回
              // BackdropFilter 路径，才能正常显示。
              platformViewBackdrop: true,
              triggerBuilder: (context, toggle) => GlassIconAction(
                tooltip: '导入学生',
                icon: const Icon(Icons.file_download, size: 20),
                size: 40,
                onPressed: toggle,
              ),
              items: [
                GlassMenuItem(
                  title: '从 CSV 导入',
                  icon: const Icon(Icons.file_download_outlined),
                  onTap: () => StudentProvider.showImportDialog(context),
                ),
                GlassMenuItem(
                  title: '从 Excel 导入',
                  icon: const Icon(Icons.grid_on_outlined),
                  onTap: () => StudentProvider.showImportDialog(context),
                ),
              ],
            ),
            // Add student
            GlassActionButton.icon(
              onPressed: () => widget.onShowStudentDialog(),
              icon: const Icon(Icons.add),
              label: const Text('添加学生'),
              variant: GlassActionVariant.prominent,
            ),
          ],
        ),
        // Selection info bar
        if (_isSelectionMode)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassContainer.card(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              surfaceStyle: GlassSurfaceStyle.solid,
              shape: const LiquidRoundedSuperellipse(borderRadius: 14),
              color: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: 0.10),
              child: Row(
                children: [
                  Icon(
                    Icons.check_circle,
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '已选择 ${_selectedStudentIds.length} 名学生',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const Spacer(),
                  GlassOnSolid(
                    child: GlassActionButton(
                      onPressed: () => _selectAll(students),
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      fontSize: 13,
                      child: _selectedStudentIds.length == students.length
                          ? const Text('取消全选')
                          : const Text('全选'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        // Student list
        Expanded(
          child: students.isEmpty
              ? const SettingsEmptyState(
                  icon: Icons.person_outline,
                  message: '暂无学生',
                  hint: '点击上方“添加学生”或从 CSV / Excel 导入名单',
                )
              : ListView(
                  children: [
                    SettingsGroupCard(
                      children: [
                        for (int i = 0; i < students.length; i++)
                          _buildStudentRow(context, students[i]),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildStudentRow(BuildContext context, Map<String, dynamic> s) {
    final studentId = s['id'] as int;
    final isSelected = _selectedStudentIds.contains(studentId);
    return GlassListTile(
      leading: GlassCheckbox(
        value: isSelected,
        onChanged: (_) => _toggleSelection(studentId),
      ),
      // 姓名#学号（学号灰色）
      title: StudentNameText(
        name: s['name'] as String,
        studentNumber: (s['student_number'] as String?) ?? '',
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(s['group_name'] as String? ?? ''),
          if (((s['include_in_group_total'] as int?) ?? 1) == 0)
            Text(
              '不参与小组总分',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.tertiary,
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_isSelectionMode) ...[
            GlassOnSolid(
              child: GlassIconAction(
                icon: const Icon(Icons.edit),
                tooltip: '编辑学生',
                size: 36,
                onPressed: () {
                  widget.onShowStudentDialog(
                    student: Student(
                      id: s['id'] as int,
                      name: s['name'] as String,
                      studentNumber: (s['student_number'] as String?) ?? '',
                      groupId: s['group_id'] as int?,
                      includeInGroupTotal:
                          ((s['include_in_group_total'] as int?) ?? 1) == 1,
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 4),
            GlassOnSolid(
              child: GlassIconAction(
                icon: const Icon(Icons.delete),
                tooltip: '删除学生',
                size: 36,
                onPressed: () => _confirmDeleteStudent(s),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _confirmDeleteStudent(Map<String, dynamic> s) async {
    final confirmed = await confirmSettings(
      context,
      title: '确认删除',
      message: '确定删除学生"${s['name']}"吗？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    // deleteStudent 第一件事是强制备份（createBackup(force:true)，不节流），
    // 大库上要几百毫秒到几秒。这里必须给遮罩，否则对话框一消失就像是
    // 「点了没反应」。批量删除那边一直有这层，单个删除曾漏掉。
    await runBusy(
      context,
      () => context.read<StudentProvider>().deleteStudent(s['id'] as int),
      message: '正在备份并删除学生…',
    );
  }
}

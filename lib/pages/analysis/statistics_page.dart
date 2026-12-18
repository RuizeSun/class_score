import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassToastType, GlassDialog, GlassDialogAction;
import 'package:provider/provider.dart';
import '../../models/score_item.dart';
import '../../providers/score_provider.dart';
import '../../providers/score_item_provider.dart';
import '../../providers/group_provider.dart';
import '../../providers/student_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/personalization_provider.dart';
import '../../theme/app_theme.dart';
import '../../utils/ranking.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/app_message.dart';
import '../settings/settings_glass.dart' show showGlassPanel;
import '../../widgets/glass_controls.dart';
import '../../widgets/glass_inputs.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/motion.dart';
import '../../widgets/pane_header.dart';
import '../../widgets/ranking_tile.dart';
import '../../widgets/resizable_split_view.dart';
import '../../widgets/score_record_tile.dart';
import '../../widgets/student_name_text.dart';
import 'analysis_detail_page.dart';
import 'ranking_summary_page.dart';

/// 「查询」页：左侧「统计报表」+ 右侧「记录管理」的平板式分屏。
///
/// 两栏同时可见，中间一条竖线可拖拽调整比例（比例持久化到个性化设置）；
/// 点击左栏榜单行即联动筛选右栏该学生/小组的记录，避免数据与
/// 小组/学生名字被分在两个互斥 Tab 里、互相看不到。
class StatisticsAnalysisPage extends StatefulWidget {
  const StatisticsAnalysisPage({super.key, this.visible});

  /// 本页是否处在可见 Tab（由 HomePage 注入，null = 一直可见）。
  ///
  /// 用途见 [ScoreProvider.setAnalysisVisible]：记分发生在「评分」Tab，而这里
  /// 的两份榜单与记录列表**只被本页读取**。不可见时还每次记分都重查一遍，
  /// 等于白扫一次整期记录，还要把不可见的右栏重建一次。
  final ValueListenable<bool>? visible;

  @override
  State<StatisticsAnalysisPage> createState() => _StatisticsAnalysisPageState();
}

class _StatisticsAnalysisPageState extends State<StatisticsAnalysisPage>
    with AutomaticKeepAliveClientMixin<StatisticsAnalysisPage> {
  /// 左栏选中的目标：联动右栏记录列表，并高亮左栏该行。
  ({String type, int id, String name})? _selectedTarget;

  @override
  void initState() {
    super.initState();
    widget.visible?.addListener(_onVisibilityChanged);
    // 首帧同步一次实际可见性：本页可能在「不可见」状态下被创建
    // （PageView 会在切到本页之前就先建好它）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onVisibilityChanged();
    });
  }

  @override
  void dispose() {
    widget.visible?.removeListener(_onVisibilityChanged);
    super.dispose();
  }

  /// 可见性变化：把「我现在在前台/后台」告诉 [ScoreProvider]，切回来时若数据
  /// 已落后就补一次刷新。
  void _onVisibilityChanged() {
    final visible = widget.visible?.value ?? true;
    final provider = context.read<ScoreProvider>();
    provider.setAnalysisVisible(visible);
    if (visible && provider.analysisStale) {
      unawaited(provider.refreshAnalysisIfStale());
    }
  }

  /// 打开图表分析页：targetId 为空时打开班级（全部）视图。
  void _openAnalysis(String targetType, int? targetId, String name) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AnalysisDetailPage(
          targetType: targetType,
          targetId: targetId,
          title: targetId == null ? '班级图表分析' : '图表分析 · $name',
        ),
      ),
    );
  }

  /// 左栏点击学生/小组：右栏筛选该目标的记录（两栏联动）。
  void _selectTarget(String targetType, int targetId, String name) {
    setState(
      () => _selectedTarget = (type: targetType, id: targetId, name: name),
    );
  }

  void _clearSelection() {
    setState(() => _selectedTarget = null);
  }

  /// 切走再切回「查询」Tab 时保留两栏 State（含已选联动目标与滚动位置）。
  ///
  /// 两栏初始化要跑十几条查询，被销毁重建的代价最直观：切回来先空白再填。
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ratio = context.watch<PersonalizationProvider>().analysisSplitRatio;
    final selected = _selectedTarget;

    return Scaffold(
      body: ResizableSplitView(
        ratio: ratio,
        onRatioChanged: (value) => context
            .read<PersonalizationProvider>()
            .setAnalysisSplitRatio(value),
        left: StatisticsView(
          onSelectTarget: _selectTarget,
          onOpenAnalysis: _openAnalysis,
          selectedTarget: selected == null
              ? null
              : (type: selected.type, id: selected.id),
        ),
        right: RecordManagementView(
          externalFilter: selected,
          onClearExternalFilter: _clearSelection,
        ),
      ),
    );
  }
}

// ==================== 统计报表 ====================

/// 「统计报表」栏真正依赖的 [ScoreProvider] 字段。
///
/// 用 `context.select` 订阅这个记录（record）而不是整个 Provider：排行榜只关心
/// 两份榜单数据与名次规则，其余字段（当前周期、快速评分开关、记录列表…）变化时
/// 没理由重建榜单。
typedef _RankingRules = ({
  List<Map<String, dynamic>> students,
  List<Map<String, dynamic>> groups,
  bool mergeSameRank,
  bool competitionRanking,
  int? filterGroupId,
});

/// 统计报表栏：学生榜 / 小组榜（分屏左栏）。
class StatisticsView extends StatefulWidget {
  /// 点击学生/小组行：联动筛选右侧记录列表（[targetId] 必不为空）。
  final void Function(String targetType, int targetId, String name)?
  onSelectTarget;

  /// 点击行尾「图表分析」图标：打开对应目标的图表分析页。
  /// [targetType] = 'student' | 'group'，[targetId] 为空表示班级（全部）视图。
  final void Function(String targetType, int? targetId, String name)?
  onOpenAnalysis;

  /// 当前选中的目标：用于高亮该行（与右栏筛选保持一致）。
  final ({String type, int id})? selectedTarget;

  const StatisticsView({
    super.key,
    this.onSelectTarget,
    this.onOpenAnalysis,
    this.selectedTarget,
  });

  @override
  State<StatisticsView> createState() => _StatisticsViewState();
}

class _StatisticsViewState extends State<StatisticsView>
    with LoadableStateMixin<StatisticsView> {
  // 切换学生/小组视图
  bool _showGroup = false;

  @override
  void initState() {
    super.initState();
    // 同步就置为「加载中」：首帧直接渲染转圈，而不是先闪一下空榜单。
    beginLoad();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  /// 载入榜单数据。左栏进页面时要跑约 10 条查询，切换小组筛选又是 9 条，
  /// 以前全程没有任何反馈——加载期间显示的是「暂无排名」，看起来像没数据。
  Future<void> _loadAll({int? groupId, bool filterChanged = false}) async {
    // await 之前取好 provider 引用：之后不再用 context。
    final groupProvider = context.read<GroupProvider>();
    final scoreProvider = context.read<ScoreProvider>();
    final token = beginLoad();
    if (filterChanged) setState(() {});
    try {
      await groupProvider.loadGroups();
      await scoreProvider.loadStatistics(groupId: groupId);
    } finally {
      if (mounted) {
        // 只有最新一次请求才允许收掉加载态：旧请求先结束会把仍在新请求
        // 进行中的页面提前摘掉转圈，看起来像「加载完了但内容还是旧的」。
        if (isLatest(token)) {
          endLoad();
          setState(() {});
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 本帧的「学生 / 小组」模式快照：ListView.builder 的 itemBuilder 延迟执行，
    // 必须把本帧的值带进去（原因见 [_buildRankingTile]）。
    final showGroup = _showGroup;
    // 只订阅本栏真正渲染的字段。
    //
    // 以前是 `watch<ScoreProvider>()` 整体订阅：ScoreProvider 每次记分、删除、
    // 改规则都会 notify，连与榜单无关的「当前周期 / 快速评分开关」变化也会
    // 重建整个榜单（含 buildRankedEntries 的整表排序）。
    final stats = context.select<ScoreProvider, _RankingRules>(
      (p) => (
        students: p.studentTotalScores,
        groups: p.groupTotalScores,
        mergeSameRank: p.mergeSameRank,
        competitionRanking: p.competitionRanking,
        filterGroupId: p.filterGroupId,
      ),
    );
    final studentScores = stats.students;
    final groupScores = stats.groups;
    final groups = context.watch<GroupProvider>().groups;
    // 仅「全部小组」时提供班级图表分析入口（小组模式等效全部小组）
    final showClassAnalysis = _showGroup || stats.filterGroupId == null;
    // 名次分组：默认合并同名次并使用标准比赛名次（并列后跳号），
    // 可在「计分规则 → 统计报表」调整；学生榜与小组榜共用同一套名次计算与行样式。
    final rankedEntries = buildRankedEntries(
      _showGroup ? groupScores : studentScores,
      mergeSameRank: stats.mergeSameRank,
      competitionRanking: stats.competitionRanking,
    );

    // 工具栏固定在顶部、只有榜单滚动。
    //
    // 以前是「SingleChildScrollView 里一整个 Column」：榜单的每一行都在首帧
    // 一次性构建出来（没有懒加载），而一屏其实只看得见 9 行。60 人班级的实测：
    // 整个榜单 60 个 RankingTile 全建（约 150ms），1800 人时首帧要 6.5 秒；
    // 而 ListView.builder 只建可视区那十几个（60 人 83ms、1800 人 63ms）。
    // 换页 / 记分后的整块重建都走这条路，于是「一有动画就卡」。
    return LoadableContent(
      loading: isLoading,
      hasLoadedOnce: hasLoadedOnce,
      loadingLabel: '正在统计榜单…',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 以下三块是固定的页头与工具栏：不随榜单滚动，也不必每次重建。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, appPageTopPadding, 16, 0),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: RankingMetrics.contentMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 栏头：替代原 Tab，标明本栏内容
                    const PaneHeader(
                      icon: Icons.leaderboard_outlined,
                      title: '统计报表',
                      padding: EdgeInsets.fromLTRB(0, 0, 0, 8),
                    ),
                    // 工具栏：学生/小组切换 + 小组筛选 + 查询入口收拢在同一行
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        GlassSegmentedChoice<bool>(
                          selected: _showGroup,
                          onChanged: (value) => setState(() => _showGroup = value),
                          options: const [
                            GlassSegmentedOption(
                              value: false,
                              label: '学生',
                              icon: Icons.person,
                            ),
                            GlassSegmentedOption(
                              value: true,
                              label: '小组',
                              icon: Icons.groups,
                            ),
                          ],
                        ),
                        // 学生模式下可按小组筛选榜单
                        if (!_showGroup)
                          SizedBox(
                            width: 220,
                            child: GlassDropdownField<int?>(
                              initialValue: stats.filterGroupId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                prefixIcon: Icon(Icons.filter_alt_outlined, size: 18),
                                prefixIconConstraints: BoxConstraints(minWidth: 36),
                                isDense: true,
                              ),
                              items: [
                                const DropdownMenuItem(
                                  value: null,
                                  child: Text('全部小组'),
                                ),
                                ...groups.map(
                                  (g) => DropdownMenuItem(
                                    value: g.id,
                                    child: Text(g.name),
                                  ),
                                ),
                              ],
                              onChanged: (v) {
                                // 切换筛选会重跑 9 条查询：先进加载态，再拉数据。
                                _loadAll(groupId: v, filterChanged: true);
                              },
                            ),
                          ),
                        GlassActionButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (ctx) => const RankingSummaryPage(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.filter_list, size: 18),
                          label: const Text('高级查询'),
                        ),
                        if (showClassAnalysis)
                          GlassActionButton.icon(
                            onPressed: () => widget.onOpenAnalysis?.call(
                              _showGroup ? 'group' : 'student',
                              null,
                              '班级',
                            ),
                            icon: const Icon(Icons.bar_chart, size: 18),
                            label: const Text('班级图表分析'),
                            variant: GlassActionVariant.prominent,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          // 榜单：同名次共处一个圆角块（RankingGroup），不同名次之间统一留白。
          // 学生 / 小组切换时整块淡入；用 [ListView.builder] 按名次组懒加载，
          // 只有落在可视区的名次组才会被构建（见本方法开头的说明）。
          Expanded(
            child: FadeThroughSwitcher(
              expand: true,
              switchKey: _showGroup ? 'group' : 'student',
              child: rankedEntries.isEmpty
                  ? const RankingEmptyState()
                  : Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: RankingMetrics.contentMaxWidth,
                        ),
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          // +1 是顶部的表头。
                          itemCount: rankedEntries.length + 1,
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              // 表头：与行内「名称 / 总分」两列对齐
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 0),
                                child: RankingListHeader(
                                  title: _showGroup ? '小组' : '学生',
                                ),
                              );
                            }
                            final entryIndex = index - 1;
                            final entry = rankedEntries[entryIndex];
                            return Padding(
                              // 不同名次之间统一留白（第一组不额外加）
                              padding: EdgeInsets.only(
                                top: entryIndex == 0
                                    ? 0
                                    : (stats.mergeSameRank
                                          ? RankingMetrics.rankGroupSpacing
                                          : RankingMetrics.rowSpacing),
                              ),
                              child: RankingGroup(
                                children: [
                                  for (final row in entry.rows)
                                    _buildRankingTile(
                                      entry.rank,
                                      row,
                                      isGroup: showGroup,
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// 构建一行排名行：学生榜为「姓名#学号 + 所属小组」，小组榜为「组名 + 成员数」，
  /// 两者结构与行高一致（见 [RankingTile]）。
  /// 点击整行 = 联动筛选右栏记录；行尾图标 = 打开该目标的图表分析。
  ///
  /// [isGroup] 必须由调用方按**构建时**的 [_showGroup] 快照传入，不能在函数里
  /// 现读 [_showGroup]：榜单用 ListView.builder 懒加载，itemBuilder 是延迟到
  /// 布局时才执行的闭包。淡出中的旧列表会在新一帧里再跑一次 itemBuilder，
  /// 若那时才读 [_showGroup]，旧的学生榜会被当场渲染成「小组」形态
  /// （副标题变成「0 名成员」），过渡中出现一眼可见的错乱。
  Widget _buildRankingTile(
    int rank,
    Map<String, dynamic> data, {
    required bool isGroup,
  }) {
    final targetType = isGroup ? 'group' : 'student';
    final name = data['name'] as String;
    final id = data['id'] as int;
    final scheme = Theme.of(context).colorScheme;

    return RankingTile(
      rank: rank,
      score: (data['total_score'] as num).toDouble(),
      title: name,
      studentNumber: isGroup ? '' : (data['student_number'] as String? ?? ''),
      subtitle: isGroup
          ? '${(data['member_count'] as num?)?.toInt() ?? 0} 名成员'
          : (data['group_name'] as String? ?? ''),
      subtitleIcon: isGroup ? Icons.person_outline : Icons.groups_outlined,
      badgeColor: RankingMetrics.badgeColor(
        rank: rank,
        isGroup: isGroup,
        scheme: scheme,
      ),
      selected: widget.selectedTarget == (type: targetType, id: id),
      onTap: () => widget.onSelectTarget?.call(targetType, id, name),
      onOpenAnalysis: () => widget.onOpenAnalysis?.call(targetType, id, name),
    );
  }
}

// ==================== 记录管理 ====================

/// 记录管理栏：筛选 + 记录列表（分屏右栏）。
///
/// 支持左栏（统计报表）联动：外部传入 [externalFilter] 时同步筛选并高亮提示；
/// 反过来说，用户在本栏下拉里改过筛选后，联动提示会随之消失（见
/// [_RecordManagementViewState._releaseLinkedFilterIfChanged]）。
class RecordManagementView extends StatefulWidget {
  const RecordManagementView({
    super.key,
    this.externalFilter,
    this.onClearExternalFilter,
  });

  /// 左栏联动过来的筛选目标；为空表示无联动筛选。
  final ({String type, int id, String name})? externalFilter;

  /// 清除联动筛选：撤掉「已按「X」筛选」提示与左栏高亮。
  /// 点提示上的 ✕ 时一并清空本栏筛选回到全部记录；若因本栏手动改筛选而触发，
  /// 则保留用户刚选的筛选（见 [State.didUpdateWidget] 的判定）。
  final VoidCallback? onClearExternalFilter;

  @override
  State<RecordManagementView> createState() => _RecordManagementViewState();
}

class _RecordManagementViewState extends State<RecordManagementView>
    with LoadableStateMixin<RecordManagementView> {
  int? _filterGroupId;
  int? _filterStudentId;

  // 批量操作状态
  bool _batchMode = false;
  final Set<int> _selectedRecordIds = {};

  @override
  void initState() {
    super.initState();
    // 左栏可能已选中某个学生/小组（分屏初建时）
    _syncExternalFilter(widget.externalFilter);
    // 首帧直接进加载态：本栏初始化要跑 4 个 provider 加载 + 记录查询，
    // 以前这段时间显示的是「暂无评分记录」，看起来像库是空的。
    beginLoad();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  /// 一次性加载本栏需要的全部数据，并在期间维持加载态。
  Future<void> _loadAll() async {
    final groupProvider = context.read<GroupProvider>();
    final studentProvider = context.read<StudentProvider>();
    final itemProvider = context.read<ScoreItemProvider>();
    final scoreProvider = context.read<ScoreProvider>();
    final token = beginLoad();
    try {
      await Future.wait([
        groupProvider.loadGroups(),
        studentProvider.loadStudents(),
        itemProvider.loadItems(),
        scoreProvider.loadScoreConfig(),
      ]);
      await _loadRecordsAsync();
    } finally {
      if (mounted) {
        // 只有最新一次请求才允许收掉加载态：旧请求先结束会把仍在新请求
        // 进行中的页面提前摘掉转圈，看起来像「加载完了但内容还是旧的」。
        if (isLatest(token)) {
          endLoad();
          setState(() {});
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant RecordManagementView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.externalFilter == widget.externalFilter) return;
    // 联动已被本栏手动筛选取代（见 _releaseLinkedFilterIfChanged）：本栏筛选已不是旧
    // 联动目标，保留用户刚选的筛选，只让提示与左栏高亮消失，不回退到「全部记录」。
    if (widget.externalFilter == null &&
        oldWidget.externalFilter != null &&
        !_matchesExternalFilter(oldWidget.externalFilter)) {
      return;
    }
    // 左栏选中变化（或清除联动）：同步筛选并重新拉取记录
    _syncExternalFilter(widget.externalFilter);
    _loadRecords();
  }

  /// 本栏当前筛选是否仍与左栏联动的目标一致（[filter] 为空表示无联动，恒为 true）。
  bool _matchesExternalFilter(({String type, int id, String name})? filter) {
    if (filter == null) return true;
    if (filter.type == 'group') {
      return _filterGroupId == filter.id && _filterStudentId == null;
    }
    return _filterStudentId == filter.id;
  }

  /// 本栏（记录管理）手动改过筛选后调用：一旦筛选目标已不是左栏联动的那一个，
  /// 就通知左栏清除联动——「已按「X」筛选」提示与左栏榜单高亮同步消失。
  /// 仍选中同一目标时不打扰联动，避免同值重选也把提示抹掉。
  void _releaseLinkedFilterIfChanged() {
    final filter = widget.externalFilter;
    if (filter == null || _matchesExternalFilter(filter)) return;
    widget.onClearExternalFilter?.call();
  }

  /// 把左栏联动的目标同步到本栏筛选状态。
  ///
  /// 学生 → 只筛该学生（小组筛选清空，保证学生下拉仍可选）；
  /// 小组 → 只筛该小组；为空 → 两栏筛选都清空（回到全部记录）。
  void _syncExternalFilter(({String type, int id, String name})? filter) {
    if (filter == null) {
      _filterGroupId = null;
      _filterStudentId = null;
    } else if (filter.type == 'group') {
      _filterGroupId = filter.id;
      _filterStudentId = null;
    } else {
      _filterGroupId = null;
      _filterStudentId = filter.id;
    }
  }

  /// 按当前筛选拉取记录，并在期间维持加载态（筛选变更走这里）。
  Future<void> _loadRecords() async {
    final token = beginLoad();
    setState(() {});
    try {
      await _loadRecordsAsync();
    } finally {
      if (mounted) {
        // 只有最新一次请求才允许收掉加载态：旧请求先结束会把仍在新请求
        // 进行中的页面提前摘掉转圈，看起来像「加载完了但内容还是旧的」。
        if (isLatest(token)) {
          endLoad();
          setState(() {});
        }
      }
    }
  }

  /// 按当前筛选拉取记录（不管理加载态；由 [_loadAll] / [_loadRecords] 包住）。
  Future<void> _loadRecordsAsync() {
    final scoreProvider = context.read<ScoreProvider>();
    if (_filterGroupId != null) {
      if (_filterStudentId != null) {
        return scoreProvider.loadRecords(
          targetType: 'student',
          targetId: _filterStudentId,
        );
      }
      return scoreProvider.loadRecords(groupId: _filterGroupId);
    }
    if (_filterStudentId != null) {
      return scoreProvider.loadRecords(
        targetType: 'student',
        targetId: _filterStudentId,
      );
    }
    return scoreProvider.loadRecords(targetType: 'student');
  }

  // ===== 补充/修改变动原因与批量操作逻辑 =====
  /// 补充/修改变动原因：单选或批量。可关联预设评分项或自定义说明。
  /// [targets] 为待处理的记录 map 列表（来自 recordsWithName）。
  Future<void> _runSupplementFlow(List<Map<String, dynamic>> targets) async {
    if (targets.isEmpty || !mounted) return;
    final result = await _showSupplementFormDialog(targets);
    if (result == null || !mounted) return;

    final ids = targets.map((r) => r['id'] as int).toList();
    final reason = result.reason.trim();
    final provider = context.read<ScoreProvider>();

    try {
      if (result.scoreItemId != null && result.item != null) {
        // 关联预设评分项
        final presetScore = result.item!.defaultScore;
        final conflicting = targets.where((r) {
          final orig = (r['score'] as num).toDouble();
          return orig != presetScore;
        }).toList();

        bool applyPreset = false;
        if (conflicting.isNotEmpty) {
          final decision = await _showScoreConflictDialog(
            item: result.item!,
            conflicting: conflicting,
          );
          if (decision == null || !mounted) return; // 用户取消
          applyPreset = decision;
        }

        await provider.batchUpdateRecordComplements(
          ids: ids,
          reason: reason,
          scoreItemId: result.scoreItemId,
          presetScore: presetScore,
          applyPresetScore: applyPreset,
        );
      } else {
        // 自定义：仅写自定义名称与原因，不改变分值
        await provider.batchUpdateRecordComplements(
          ids: ids,
          reason: reason,
          customName: result.customName.trim(),
        );
      }

      _selectedRecordIds.removeAll(ids);
      if (!mounted) return;
      showAppToast(context, message: '已为 ${ids.length} 条记录保存变动原因');
    } catch (_) {
      if (!mounted) return;
      showAppToast(
        context,
        message: '保存失败，请重试',
        type: GlassToastType.error,
      );
    }
  }

  /// 弹出补充/修改变动原因表单。返回 null 表示取消。
  Future<_SupplementResult?> _showSupplementFormDialog(
    List<Map<String, dynamic>> targets,
  ) async {
    final items = context.read<ScoreItemProvider>().items;
    final isBatch = targets.length > 1;
    // 单选时预填已有原因
    final initialReason = !isBatch
        ? (targets.first['reason'] as String? ?? '')
        : '';

    final reasonController = TextEditingController(text: initialReason);
    final customNameController = TextEditingController();
    int? chosenItemId; // null => 自定义

    final result = await GlassDialog.show<_SupplementResult>(
      context: context,
      title: isBatch ? '批量补充变动原因' : '补充变动原因',
      maxWidth: 440,
      barrierDismissible: true,
      content: StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isCustom = chosenItemId == null;
          return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isBatch
                        ? '为选中的 ${targets.length} 条记录补充原因，可关联预设评分项或自定义说明。'
                        : '为该条记录补充原因，可关联预设评分项或自定义说明。',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                  ),
                  const SizedBox(height: 12),
                  // 预设评分项 / 自定义 选择
                  GlassDropdownField<int?>(
                    key: ValueKey('item_$chosenItemId'),
                    initialValue: chosenItemId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '预设评分项',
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
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              _scoreChip(item.defaultScore),
                            ],
                          ),
                        ),
                      ),
                    ],
                    onChanged: (v) => setDialogState(() => chosenItemId = v),
                  ),
                  if (isCustom) ...[
                    const SizedBox(height: 12),
                    GlassInput(
                      controller: customNameController,
                      label: '评分项名称（自定义）',
                      hint: '如：考勤扣分、作业加分',
                    ),
                  ],
                  const SizedBox(height: 12),
                  GlassTextAreaInput(
                    controller: reasonController,
                    label: '变动原因',
                    hint: '请输入具体变动原因（可选）',
                  ),
                ],
              );
        },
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
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(
            _SupplementResult(
              scoreItemId: chosenItemId,
              item: chosenItemId == null
                  ? null
                  : items.firstWhere((i) => i.id == chosenItemId),
              customName: customNameController.text,
              reason: reasonController.text,
            ),
          ),
        ),
      ],
    );

    reasonController.dispose();
    customNameController.dispose();
    return result;
  }

  /// 分值冲突确认弹窗。返回 true=应用预设分值；false=保留原分值；null=取消。
  Future<bool?> _showScoreConflictDialog({
    required ScoreItem item,
    required List<Map<String, dynamic>> conflicting,
  }) async {
    final preset = item.defaultScore;
    final presetLabel = _scoreLabel(preset);
    final isMultiple = conflicting.length > 1;

    String content;
    if (isMultiple) {
      content =
          '所选评分项「${item.name}」的预设分值为 $presetLabel，'
          '与选中的 ${conflicting.length} 条记录当前分值不一致。\n\n'
          '请选择保留各记录当前分值，还是统一改为该评分项的预设分值 $presetLabel。';
    } else {
      final orig = (conflicting.first['score'] as num).toDouble();
      content =
          '所选评分项「${item.name}」的预设分值为 $presetLabel，'
          '与该条记录当前分值 ${_scoreLabel(orig)} 不一致。\n\n'
          '请选择保留记录当前分值，还是改为该评分项的预设分值。';
    }

    return GlassDialog.show<bool>(
      context: context,
      title: '分值不一致',
      message: content,
      maxWidth: 420,
      barrierDismissible: true,
      actions: [
        GlassDialogAction(
          label: '取消',
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(),
        ),
        GlassDialogAction(
          label: '保留原分值',
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(false),
        ),
        GlassDialogAction(
          label: '应用预设分值',
          isPrimary: true,
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(true),
        ),
      ],
    );
  }

  /// 打开回收站（先清理超过 7 天的记录，再展示剩余被删记录）。
  Future<void> _openRecycleBin() async {
    final provider = context.read<ScoreProvider>();
    await provider.purgeExpiredArchives();
    if (!mounted) return;
    await showGlassPanel<void>(
      context,
      maxWidth: 620,
      maxHeight: 560,
      builder: (_) => const RecycleBinDialog(),
    );
  }

  String _scoreLabel(double v) {
    if (v > 0) return '+${v.toStringAsFixed(1)}';
    if (v < 0) return v.toStringAsFixed(1);
    return '0.0';
  }

  Widget _scoreChip(double score) {
    final Color color;
    if (score > 0) {
      color = Colors.green.shade700;
    } else if (score < 0) {
      color = Colors.red.shade700;
    } else {
      color = Colors.grey.shade600;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        _scoreLabel(score),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
      ),
    );
  }

  void _enterBatchMode() {
    setState(() {
      _batchMode = true;
      _selectedRecordIds.clear();
    });
  }

  void _exitBatchMode() {
    setState(() {
      _batchMode = false;
      _selectedRecordIds.clear();
    });
  }

  void _toggleRecordSelection(int id) {
    setState(() {
      if (!_selectedRecordIds.add(id)) {
        _selectedRecordIds.remove(id);
      }
    });
  }

  void _toggleSelectAll(List<Map<String, dynamic>> records) {
    final allIds = records.map((r) => r['id'] as int).toSet();
    if (allIds.isEmpty) return;
    final allSelected = allIds.every(_selectedRecordIds.contains);
    setState(() {
      if (allSelected) {
        _selectedRecordIds.removeAll(allIds);
      } else {
        _selectedRecordIds.addAll(allIds);
      }
    });
  }

  bool _allSelected(List<Map<String, dynamic>> records) {
    final allIds = records.map((r) => r['id'] as int).toSet();
    return allIds.isNotEmpty && allIds.every(_selectedRecordIds.contains);
  }

  List<Map<String, dynamic>> _selectedRecords(
    List<Map<String, dynamic>> records,
  ) => records.where((r) => _selectedRecordIds.contains(r['id'])).toList();

  /// 批量操作控制栏：非批量时显示「批量操作」入口，批量时显示选择信息与操作按钮
  Widget _buildBatchBar(List<Map<String, dynamic>> records) {
    if (!_batchMode) {
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            GlassIconAction(
              tooltip: '回收站',
              icon: const Icon(Icons.delete_outline, size: 18),
              size: 34,
              onPressed: _openRecycleBin,
            ),
            if (records.isNotEmpty) ...[
              const SizedBox(width: 6),
              GlassIconAction(
                tooltip: '批量操作',
                icon: const Icon(Icons.checklist, size: 18),
                size: 34,
                onPressed: _enterBatchMode,
              ),
            ],
          ],
        ),
      );
    }
    final selected = _selectedRecords(records);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '已选 ${selected.length} 条',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: Colors.blueGrey.shade700,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          GlassActionButton(
            onPressed: () => _toggleSelectAll(records),
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            fontSize: 13,
            child: Text(_allSelected(records) ? '取消全选' : '全选'),
          ),
          GlassActionButton(
            onPressed: selected.isNotEmpty
                ? () => _runSupplementFlow(selected)
                : null,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            fontSize: 13,
            child: const Text('补充原因'),
          ),
          GlassActionButton(
            onPressed: selected.isNotEmpty
                ? () => RecordActions.deleteRecords(
                    context,
                    selected,
                    onDeleted: (ids) =>
                        setState(() => _selectedRecordIds.removeAll(ids)),
                  )
                : null,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            fontSize: 13,
            foregroundColor: Colors.red,
            tintColor: Colors.red.withValues(alpha: 0.16),
            child: const Text('删除'),
          ),
          GlassIconAction(
            tooltip: '完成',
            icon: const GlassCloseIcon(),
            size: 34,
            onPressed: _exitBatchMode,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 只订阅记录列表本身：本栏不关心榜单、周期、计分规则。
    final records = context.select<ScoreProvider, List<Map<String, dynamic>>>(
      (p) => p.recordsWithName,
    );
    final allStudents = context.watch<StudentProvider>().students;
    final groups = context.watch<GroupProvider>().groups;
    final isUnlocked = context.watch<AuthProvider>().isUnlocked;

    // 根据所选小组过滤学生列表
    final students = _filterGroupId != null
        ? allStudents.where((s) => s.groupId == _filterGroupId).toList()
        : allStudents;

    return Column(
      children: [
        // 栏头：替代原 Tab，标明本栏内容
        const PaneHeader(icon: Icons.receipt_long_outlined, title: '记录管理'),
        // 左栏联动筛选提示（可一键清除）：出现 / 消失时高度平滑展开收起，
        // 切换筛选对象时提示文字淡入，避免工具栏整体跳动
        AppSizeTransition(
          alignment: Alignment.topLeft,
          child: FadeThroughSwitcher(
            switchKey: widget.externalFilter == null
                ? null
                : '${widget.externalFilter!.type}/${widget.externalFilter!.id}',
            alignment: Alignment.topLeft,
            duration: AppMotion.fast,
            child: widget.externalFilter == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: GlassChipControl(
                        label: '已按「${widget.externalFilter!.name}」筛选',
                        icon: Icon(
                          widget.externalFilter!.type == 'group'
                              ? Icons.groups
                              : Icons.person,
                          size: 16,
                        ),
                        onDeleted: widget.onClearExternalFilter,
                      ),
                    ),
                  ),
          ),
        ),
        // 筛选区域（定宽 + Wrap：窄栏自动换行，不挤压文字）
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 180,
                child: GlassDropdownField<int?>(
                  key: ValueKey('group_$_filterGroupId'),
                  initialValue: _filterGroupId,
                  decoration: const InputDecoration(
                    labelText: '筛选小组',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('全部小组')),
                    ...groups.map(
                      (g) => DropdownMenuItem(value: g.id, child: Text(g.name)),
                    ),
                    // 联动筛选的小组可能还没出现在列表中（小组数据仍在加载）
                    if (_filterGroupId != null &&
                        !groups.any((g) => g.id == _filterGroupId))
                      DropdownMenuItem(
                        value: _filterGroupId,
                        child: Text(widget.externalFilter?.name ?? '当前筛选小组'),
                      ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _filterGroupId = v;
                      _filterStudentId = null;
                    });
                    // 改成本栏自己的筛选后，左栏联动提示不再成立
                    _releaseLinkedFilterIfChanged();
                    _loadRecords();
                  },
                ),
              ),
              SizedBox(
                width: 180,
                child: GlassDropdownField<int?>(
                  key: ValueKey('student_$_filterStudentId'),
                  initialValue: _filterStudentId,
                  decoration: const InputDecoration(
                    labelText: '筛选学生',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('全部学生')),
                    ...students.map(
                      (s) => DropdownMenuItem(
                        value: s.id,
                        // 姓名#学号（学号灰色）
                        child: StudentNameText(
                          name: s.name,
                          studentNumber: s.studentNumber,
                        ),
                      ),
                    ),
                    // 联动筛选的学生可能还没出现在列表中（学生数据仍在加载），
                    // 补一个匹配项，避免下拉的选中值与 items 不一致
                    if (_filterStudentId != null &&
                        !students.any((s) => s.id == _filterStudentId))
                      DropdownMenuItem(
                        value: _filterStudentId,
                        child: Text(widget.externalFilter?.name ?? '当前筛选学生'),
                      ),
                  ],
                  onChanged: (v) {
                    setState(() => _filterStudentId = v);
                    // 改成本栏自己的筛选后，左栏联动提示不再成立
                    _releaseLinkedFilterIfChanged();
                    _loadRecords();
                  },
                ),
              ),
            ],
          ),
        ),
        // 批量操作/回收站控制栏：普通 ↔ 批量模式切换时淡入上移
        if (isUnlocked)
          AppSizeTransition(
            child: FadeThroughSwitcher(
              switchKey: _batchMode,
              duration: AppMotion.fast,
              child: _buildBatchBar(records),
            ),
          ),

        // 记录列表：筛选（含左栏联动）变化时整块淡出 → 淡入。列表批量替换用
        // 更快节奏，避免长列表出现明显的空窗。
        //
        // 加载中与「真的没有记录」必须是两种不同的呈现：以前两者都显示
        // 「暂无评分记录」，慢查询看起来就像数据丢了。
        Expanded(
          child: LoadableContent(
            loading: isLoading,
            hasLoadedOnce: hasLoadedOnce,
            loadingLabel: '正在读取评分记录…',
            child: FadeThroughSwitcher(
              expand: true,
              duration: AppMotion.fast,
              switchKey: '${_filterGroupId}_$_filterStudentId',
              child: records.isEmpty
                  ? const Center(child: Text('暂无评分记录'))
                  : ListView.builder(
                      itemCount: records.length,
                      itemBuilder: (_, i) {
                        final r = records[i];
                        final recordId = r['id'] as int;
                        final isSelected = _selectedRecordIds.contains(
                          recordId,
                        );

                        // 条目样式与操作逻辑复用「记录管理」的 ScoreRecordTile
                        return ScoreRecordTile(
                          record: r,
                          batchMode: _batchMode,
                          selected: isSelected,
                          onToggleSelect: () => _toggleRecordSelection(
                            recordId,
                          ),
                          isUnlocked: isUnlocked,
                          onMutated: () => setState(
                            () => _selectedRecordIds.remove(recordId),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 补充/修改变动原因表单的返回结果
class _SupplementResult {
  final int? scoreItemId; // null 表示自定义
  final ScoreItem? item; // 选中的预设评分项（自定义时为 null）
  final String customName;
  final String reason;

  _SupplementResult({
    this.scoreItemId,
    this.item,
    this.customName = '',
    this.reason = '',
  });
}

/// 回收站对话框：展示被删记录，支持恢复/永久删除。
class RecycleBinDialog extends StatefulWidget {
  const RecycleBinDialog({super.key});

  @override
  State<RecycleBinDialog> createState() => _RecycleBinDialogState();
}

class _RecycleBinDialogState extends State<RecycleBinDialog> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final items = await context.read<ScoreProvider>().fetchArchivedRecords();
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  String _fmtTime(String iso) {
    if (iso.length < 19) return iso;
    return iso.replaceFirst('T', ' ').substring(0, 19);
  }

  String _scoreText(double v) {
    if (v > 0) return '+${v.toStringAsFixed(1)}';
    if (v < 0) return v.toStringAsFixed(1);
    return '0.0';
  }

  String _remainingLabel(String deletedAt) {
    final deleted = DateTime.tryParse(deletedAt);
    if (deleted == null) return '';
    final leftDays = 7 - DateTime.now().difference(deleted).inDays;
    if (leftDays <= 0) return '今日将自动清理';
    return '$leftDays 天后自动清理';
  }

  Future<void> _restore(Map<String, dynamic> item) async {
    final restored = await context
        .read<ScoreProvider>()
        .restoreRecordFromArchive(item['id'] as int);
    if (!mounted) return;
    if (restored == 0) {
      showAppToast(
        context,
        message: '目标学生/小组已不存在，无法恢复',
        type: GlassToastType.warning,
      );
      return;
    }
    setState(() => _items.removeWhere((e) => e['id'] == item['id']));
    showAppToast(context, message: '已恢复该记录');
  }

  Future<void> _permanentlyDelete(Map<String, dynamic> item) async {
    final confirmed = await GlassDialog.show<bool>(
      context: context,
      title: '永久删除',
      message: '该记录将被永久删除，其修改记录也将一并清除，且不可恢复。确定继续吗？',
      barrierDismissible: true,
      actions: [
        GlassDialogAction(
          label: '取消',
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(false),
        ),
        GlassDialogAction(
          label: '永久删除',
          isPrimary: true,
          isDestructive: true,
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).pop(true),
        ),
      ],
    );
    if (confirmed != true || !mounted) return;
    await context.read<ScoreProvider>().permanentlyDeleteArchivedRecords([
      item['id'] as int,
    ]);
    if (!mounted) return;
    setState(() => _items.removeWhere((e) => e['id'] == item['id']));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 18, 20, 6),
          child: Text(
            '回收站',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
            ? const Center(child: Text('回收站为空'))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '被删除的记录保留 7 天，可恢复或手动永久删除。',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                  ),
                  const SizedBox(height: 8),

                  Expanded(
                    child: ListView.builder(
                      itemCount: _items.length,
                      itemBuilder: (_, i) {
                        final it = _items[i];
                        final score = (it['score'] as num).toDouble();
                        final name = it['target_name'] as String? ?? '(未知)';
                        final number =
                            it['target_student_number'] as String? ?? '';
                        // 姓名#学号（学号灰色）
                        final titleSpan = StudentDisplay.span(
                          name: name,
                          studentNumber: number,
                        );
                        final period = it['period'] as int? ?? 1;
                        final reason = it['reason'] as String? ?? '';
                        final deletedAt = it['deleted_at'] as String? ?? '';
                        // 该学生是否不参与小组总分统计
                        final notInGroupTotal =
                            it['target_type'] == 'student' &&
                            ((it['target_include_in_group_total'] as int?) ??
                                    1) ==
                                0;
                        final baseSubtitle = reason.isNotEmpty
                            ? '周期$period · $reason'
                            : '周期$period';
                        final subtitle =
                            '${notInGroupTotal ? '不参与小组总分 · ' : ''}$baseSubtitle\n删除于 ${_fmtTime(deletedAt)}';
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text.rich(
                                            titleSpan,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        Text(
                                          _scoreText(score),
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: score >= 0
                                                ? Colors.green.shade700
                                                : Colors.red.shade700,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _remainingLabel(deletedAt),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              GlassIconAction(
                                tooltip: '恢复',
                                icon: const Icon(Icons.restore, size: 20),
                                size: 34,
                                onPressed: () => _restore(it),
                              ),
                              GlassIconAction(
                                tooltip: '永久删除',
                                icon: const Icon(
                                  Icons.delete_forever,
                                  size: 20,
                                ),
                                size: 34,
                                foregroundColor: Colors.red,
                                tintColor: Colors.red.withValues(alpha: 0.16),
                                onPressed: () => _permanentlyDelete(it),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Align(
            alignment: Alignment.centerRight,
            child: GlassActionButton(
              onPressed: () =>
                  Navigator.of(context, rootNavigator: true).pop(),
              child: const Text('关闭'),
            ),
          ),
        ),
      ],
    );
  }
}

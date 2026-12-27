import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import '../../database/database_helper.dart';
import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../providers/group_provider.dart';
import '../../providers/score_item_provider.dart';
import '../../providers/score_provider.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/motion.dart';
import '../../widgets/score_record_tile.dart';
import '../../widgets/student_name_text.dart';

/// 加分语义色：全页统一（数字、图例、饼图首色都用它）。
const Color _positiveColor = Color(0xFF16A34A);

/// 扣分语义色。
const Color _negativeColor = Color(0xFFDC2626);

/// 饼图配色：同侧色相相邻渐变，不再是「绿/浅绿/青/蓝/靛/紫」大杂烩。
const List<Color> _positivePalette = [
  Color(0xFF16A34A),
  Color(0xFF22C55E),
  Color(0xFF10B981),
  Color(0xFF14B8A6),
  Color(0xFF0EA5E9),
  Color(0xFF3B82F6),
  Color(0xFF6366F1),
  Color(0xFF8B5CF6),
];

const List<Color> _negativePalette = [
  Color(0xFFDC2626),
  Color(0xFFEF4444),
  Color(0xFFF97316),
  Color(0xFFF59E0B),
  Color(0xFFEC4899),
  Color(0xFFD946EF),
  Color(0xFF8B5CF6),
  Color(0xFF6366F1),
];

/// 统计卡片用的轻玻璃参数：blur = 0（卡片成排，不各自 push 全窗 BackdropFilter），
/// frost 保留 6（不然玻璃面退化成「描边 + 纯色底」两个图层）。
const LiquidGlassSettings _panelGlassSettings = LiquidGlassSettings(
  glassColor: Color(0x99FFFFFF),
  thickness: 20,
  blur: 0,
  frost: 6,
  frostOpacity: 0.35,
  chromaticAberration: 0.04,
  rimShade: 0.35,
  rimLight: 1.0,
  glowIntensity: 0.4,
  shadowElevation: 0.25,
);

class AnalysisView extends StatefulWidget {
  const AnalysisView({
    super.key,
    this.initialTargetType = 'student',
    this.initialTargetId,
    this.showTargetSelector = true,
  });

  /// 初始目标类型：'student' | 'group'
  final String initialTargetType;

  /// 初始目标 ID；为 null 表示「全部」
  final int? initialTargetId;

  /// 是否显示学生/小组切换与筛选控件。
  /// 从统计报表点击某个学生/小组进入时隐藏，仅展示该目标的图表。
  final bool showTargetSelector;

  @override
  State<AnalysisView> createState() => _AnalysisViewState();
}

class _AnalysisViewState extends State<AnalysisView>
    with LoadableStateMixin<AnalysisView> {
  // 目标类型切换：学生/小组
  late String _targetType; // 'student' | 'group'

  // 筛选器
  int? _filterStudentId;
  int? _filterGroupId;
  String _timeRange = 'all'; // '7d', '30d', 'all'

  /// 仅「小组 + 全部小组」视图可用：
  /// 图表汇总统计（扇形图、总加分/扣分、日均）是否排除"不参与小组总分"的学生。
  /// 「评分变动记录」列表不受此开关影响，始终展示这些学生的记录。
  bool _excludeNotInGroupTotal = true;

  // Data
  List<Map<String, dynamic>> _records = [];
  List<Map<String, dynamic>> _distribution = [];
  Map<String, dynamic> _dailyAverages = {};

  // 加载态（isLoading / hasLoadedOnce）由 LoadableStateMixin 提供：
  // 首次加载显示进度指示，之后切筛选保留已有图表、只在顶部显示细进度条。

  String? _startDate;
  String? _endDate;

  @override
  void initState() {
    super.initState();
    // 按外部指定的目标初始化（点击统计报表中的学生/小组进入时）
    _targetType = widget.initialTargetType;
    if (_targetType == 'group') {
      _filterGroupId = widget.initialTargetId;
    } else {
      _filterStudentId = widget.initialTargetId;
    }
    // 首帧就置为加载中：直接渲染进度指示，避免先闪一下空图表。
    beginLoad();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<StudentProvider>().loadStudents();
      context.read<GroupProvider>().loadGroups();
      // 编辑记录对话框需要评分项预设列表
      context.read<ScoreItemProvider>().loadItems();
      _loadData();
    });
  }

  void _updateTimeRange() {
    final now = DateTime.now();
    switch (_timeRange) {
      case '7d':
        _startDate = now
            .subtract(const Duration(days: 7))
            .toIso8601String()
            .substring(0, 10);
        _endDate = null;
        break;
      case '30d':
        _startDate = now
            .subtract(const Duration(days: 30))
            .toIso8601String()
            .substring(0, 10);
        _endDate = null;
        break;
      default:
        _startDate = null;
        _endDate = null;
    }
  }

  Future<void> _loadData() async {
    final token = beginLoad();
    setState(() {});
    _updateTimeRange();

    final db = DatabaseHelper.instance;

    // 根据 targetType 选择筛选 ID
    final targetId = _targetType == 'student'
        ? _filterStudentId
        : _filterGroupId;

    final currentPeriod = context.read<ScoreProvider>().currentPeriod;

    // 图表汇总统计（扇形图分布、总加分/扣分、日均）：小组维度下排除
    // "不参与小组总分"的学生；选中具体小组时强制排除，
    // 选择「全部小组」时由开关 _excludeNotInGroupTotal 决定。
    // 注意：这不影响下方「评分变动记录」，该列表始终完整展示。
    final excludeNotInGroupTotal =
        _targetType == 'group' &&
        (_filterGroupId != null || _excludeNotInGroupTotal);

    // 「评分变动记录」始终展示完整记录（含不参与小组总分的学生），
    // 因此这里不做排除：他们的分值只是不计入扇形图与总分统计。
    _records = await db.getScoreRecordsAdvanced(
      targetType: _targetType,
      targetId: targetId,
      startDate: _startDate,
      endDate: _endDate,
      period: currentPeriod,
    );

    _distribution = await db.getScoreDistributionByItem(
      targetType: _targetType,
      targetId: targetId,
      startDate: _startDate,
      endDate: _endDate,
      period: currentPeriod,
      excludeNotInGroupTotal: excludeNotInGroupTotal,
    );

    _dailyAverages = await db.getAverageDailyScores(
      targetType: _targetType,
      targetId: targetId,
      period: currentPeriod,
      excludeNotInGroupTotal: excludeNotInGroupTotal,
    );

    if (!mounted || !isLatest(token)) return;
    endLoad();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 仅首次加载显示进度指示；后续筛选切换保留已有图表，只在顶部显示细进度条。
    // 以前每次切筛选都整屏转圈，图表闪一下再回来，观感比等待本身更卡。
    return LoadableContent(
      loading: isLoading,
      hasLoadedOnce: hasLoadedOnce,
      loadingLabel: '正在统计数据…',
      child: _buildLoadedView(context),
    );
  }

  /// 加载完成后的页面主体：筛选区域 + 内容区。
  Widget _buildLoadedView(BuildContext context) {
    final students = context.watch<StudentProvider>().students;
    final groups = context.watch<GroupProvider>().groups;
    // 解锁态只取一次。
    //
    // 以前 context.watch<AuthProvider>() 写在「评分变动记录」的 map 里，
    // 每条记录订阅一次——100 条就是 100 个订阅，AuthProvider 每 10 秒轮询一次
    // 状态就重建 100 个 tile。
    final isUnlocked = context.watch<AuthProvider>().isUnlocked;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 960;
        final distribution = _buildDistributionPanel(context);
        final overview = _buildOverviewColumn(context);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildFilterBar(context, students, groups),
              const SizedBox(height: 14),
              if (wide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: distribution),
                    const SizedBox(width: 14),
                    Expanded(flex: 2, child: overview),
                  ],
                )
              else ...[
                distribution,
                const SizedBox(height: 14),
                overview,
              ],
              const SizedBox(height: 14),
              _buildRecordsPanel(context, isUnlocked),
            ],
          ),
        );
      },
    );
  }

  // ==================== 筛选区 ====================

  Widget _buildFilterBar(
    BuildContext context,
    List<dynamic> students,
    List<dynamic> groups,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: scheme.onSurface.withValues(alpha: 0.6),
    );

    final Widget? dropdown;
    if (!widget.showTargetSelector) {
      dropdown = null;
    } else if (_targetType == 'student') {
      dropdown = SizedBox(
        width: 240,
        child: GlassDropdownField<int?>(
          key: const ValueKey('analysis_student_filter'),
          decoration: const InputDecoration(
            labelText: '筛选学生',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            isDense: true,
          ),
          initialValue: _filterStudentId,
          items: [
            const DropdownMenuItem(value: null, child: Text('全部学生')),
            ...students.map(
              (s) => DropdownMenuItem(
                value: s.id as int,
                // 姓名#学号（学号灰色）
                child: StudentNameText(
                  name: s.name as String,
                  studentNumber: s.studentNumber as String,
                ),
              ),
            ),
          ],
          onChanged: (v) {
            setState(() => _filterStudentId = v);
            _loadData();
          },
        ),
      );
    } else {
      dropdown = SizedBox(
        width: 240,
        child: GlassDropdownField<int?>(
          key: const ValueKey('analysis_group_filter'),
          decoration: const InputDecoration(
            labelText: '筛选小组',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            isDense: true,
          ),
          initialValue: _filterGroupId,
          items: [
            const DropdownMenuItem(value: null, child: Text('全部小组')),
            ...groups.map(
              (g) => DropdownMenuItem(
                value: g.id as int,
                child: Text(g.name as String),
              ),
            ),
          ],
          onChanged: (v) {
            setState(() => _filterGroupId = v);
            _loadData();
          },
        ),
      );
    }

    return _GlassPanel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              if (widget.showTargetSelector)
                GlassSegmentedChoice<String>(
                  selected: _targetType,
                  onChanged: (value) {
                    setState(() {
                      _targetType = value;
                      // 切换时重置筛选
                      if (_targetType == 'student') {
                        _filterStudentId = null;
                      } else {
                        _filterGroupId = null;
                      }
                    });
                    _loadData();
                  },
                  options: const [
                    GlassSegmentedOption(
                      value: 'student',
                      label: '学生',
                      icon: Icons.person,
                    ),
                    GlassSegmentedOption(
                      value: 'group',
                      label: '小组',
                      icon: Icons.groups,
                    ),
                  ],
                ),
              ?dropdown,
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('时间范围', style: labelStyle),
                  const SizedBox(height: 4),
                  GlassSegmentedChoice<String>(
                    selected: _timeRange,
                    onChanged: (value) {
                      _timeRange = value;
                      _loadData();
                    },
                    options: const [
                      GlassSegmentedOption(value: 'all', label: '全部'),
                      GlassSegmentedOption(value: '7d', label: '最近 7 天'),
                      GlassSegmentedOption(value: '30d', label: '最近 30 天'),
                    ],
                  ),
                ],
              ),
            ],
          ),
          // 「全部小组」视图下可选择图表汇总统计是否排除未参加小组评分的学生
          if (widget.showTargetSelector &&
              _targetType == 'group' &&
              _filterGroupId == null) ...[
            const SizedBox(height: 8),
            GlassSwitchTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _excludeNotInGroupTotal,
              title: const Text(
                '图表统计排除未参加小组评分的学生',
                style: TextStyle(fontSize: 13),
              ),
              subtitle: const Text(
                '仅影响扇形图与总分统计；评分变动记录始终完整显示',
                style: TextStyle(fontSize: 11),
              ),
              onChanged: (v) {
                setState(() => _excludeNotInGroupTotal = v);
                _loadData();
              },
            ),
          ],
        ],
      ),
    );
  }

  // ==================== 评分项分布 ====================

  Widget _buildDistributionPanel(BuildContext context) {
    final positive = _getPositiveDistribution();
    final negative = _getNegativeDistribution();
    final hasAny = positive.isNotEmpty || negative.isNotEmpty;
    return _GlassPanel(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeader(
            icon: Icons.donut_large_rounded,
            accent: Theme.of(context).colorScheme.primary,
            title: '评分项分布',
            subtitle: '按分值占比',
          ),
          const SizedBox(height: 14),
          if (!hasAny)
            const _EmptyState(
              icon: Icons.pie_chart_outline_rounded,
              title: '暂无评分数据',
              hint: '当前筛选范围内还没有评分记录',
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final sideBySide = constraints.maxWidth >= 520;
                final positiveSide = _buildDistributionSide(
                  context,
                  isPositive: true,
                );
                final negativeSide = _buildDistributionSide(
                  context,
                  isPositive: false,
                );
                if (sideBySide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: positiveSide),
                      const SizedBox(width: 18),
                      Expanded(child: negativeSide),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    positiveSide,
                    const SizedBox(height: 16),
                    negativeSide,
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  /// 单侧（加分 / 扣分）分布：头部总额 + 环形图 + 纵向图例。
  Widget _buildDistributionSide(
    BuildContext context, {
    required bool isPositive,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final accent = isPositive ? _positiveColor : _negativeColor;
    final data = isPositive
        ? _getPositiveDistribution()
        : _getNegativeDistribution();
    final total = isPositive ? _positiveTotal() : _negativeTotal();

    if (data.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DistributionSideHeader(
            isPositive: isPositive,
            accent: accent,
            total: null,
          ),
          const SizedBox(height: 8),
          _EmptyState(
            icon: isPositive
                ? Icons.add_circle_outline_rounded
                : Icons.remove_circle_outline_rounded,
            title: isPositive ? '暂无加分项' : '暂无扣分项',
            hint: '这一侧还没有评分',
            compact: true,
          ),
        ],
      );
    }

    final sections = isPositive
        ? _buildPositivePieSections()
        : _buildNegativePieSections();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DistributionSideHeader(
          isPositive: isPositive,
          accent: accent,
          total: total,
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 184,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // 饼图是这一页最贵的绘制单元，单独一层重绘边界。
              RepaintBoundary(
                child: PieChart(
                  PieChartData(
                    sections: sections,
                    centerSpaceRadius: 44,
                    sectionsSpace: 2,
                    borderData: FlBorderData(show: false),
                  ),
                  // 数据切换走图表自带的补间动画，
                  // 与应用其它过渡保持同一节奏
                  duration: AppMotion.medium,
                  curve: AppMotion.curve,
                ),
              ),
              // 中心读数：总量 + 项数
              IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _fmtChangeValue(isPositive ? total : -total),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: accent,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${data.length} 项',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        ..._buildDistributionLegend(
          data: data,
          colors: isPositive ? _positivePalette : _negativePalette,
          total: total,
        ),
      ],
    );
  }

  // ==================== 右侧总览 ====================

  Widget _buildOverviewColumn(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalPositive =
        (_dailyAverages['total_positive'] as num?)?.toDouble() ?? 0.0;
    final totalNegative =
        (_dailyAverages['total_negative'] as num?)?.toDouble() ?? 0.0;
    final avgPositive =
        (_dailyAverages['avg_positive'] as num?)?.toDouble() ?? 0.0;
    final avgNegative =
        (_dailyAverages['avg_negative'] as num?)?.toDouble() ?? 0.0;
    final scoredDays = (_dailyAverages['scored_days'] as num?)?.toInt() ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GlassPanel(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PanelHeader(
                icon: Icons.balance_rounded,
                accent: scheme.primary,
                title: '总分统计',
                subtitle: '本筛选范围内的累计分值',
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: _MetricTile(
                      icon: Icons.trending_up_rounded,
                      color: _positiveColor,
                      label: '总加分',
                      value: totalPositive.toStringAsFixed(1),
                    ),
                  ),
                  _MetricDivider(color: scheme.outlineVariant),
                  Expanded(
                    child: _MetricTile(
                      icon: Icons.trending_down_rounded,
                      color: _negativeColor,
                      label: '总扣分',
                      value: totalNegative.toStringAsFixed(1),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _GlassPanel(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PanelHeader(
                icon: Icons.calendar_month_rounded,
                accent: const Color(0xFF0EA5E9),
                title: '日均表现',
                subtitle: '按有评分的天数折算',
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: _MetricTile(
                      icon: Icons.trending_up_rounded,
                      color: _positiveColor,
                      label: '日均加分',
                      value: avgPositive.toStringAsFixed(1),
                    ),
                  ),
                  _MetricDivider(color: scheme.outlineVariant),
                  Expanded(
                    child: _MetricTile(
                      icon: Icons.trending_down_rounded,
                      color: _negativeColor,
                      label: '日均扣分',
                      value: avgNegative.toStringAsFixed(1),
                    ),
                  ),
                  _MetricDivider(color: scheme.outlineVariant),
                  Expanded(
                    child: _MetricTile(
                      icon: Icons.event_available_rounded,
                      color: scheme.primary,
                      label: '有评分天数',
                      value: '$scoredDays',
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

  // ==================== 评分变动记录 ====================

  Widget _buildRecordsPanel(BuildContext context, bool isUnlocked) {
    final scheme = Theme.of(context).colorScheme;
    final records = _records;
    const limit = 100;
    final shown = records.take(limit).toList();
    final subtitle = records.isEmpty
        ? '本筛选范围内暂无记录'
        : records.length > limit
        ? '显示最近 $limit 条 / 共 ${records.length} 条'
        : '共 ${records.length} 条';

    return _GlassPanel(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeader(
            icon: Icons.history_rounded,
            accent: scheme.primary,
            title: '评分变动记录',
            subtitle: subtitle,
          ),
          const SizedBox(height: 8),
          if (records.isEmpty)
            const _EmptyState(
              icon: Icons.receipt_long_rounded,
              title: '暂无记录',
              hint: '调整筛选条件，或先去评分页录入',
            )
          else
            // 条目样式与操作逻辑复用「记录管理」的 ScoreRecordTile
            ...shown.map(
              (r) => ScoreRecordTile(
                record: r,
                isUnlocked: isUnlocked,
                onMutated: _loadData,
              ),
            ),
        ],
      ),
    );
  }

  // 获取加分项分布数据
  List<Map<String, dynamic>> _getPositiveDistribution() {
    return _distribution
        .where((d) => (d['total_score'] as num).toDouble() > 0)
        .take(8)
        .toList();
  }

  // 获取扣分项分布数据
  List<Map<String, dynamic>> _getNegativeDistribution() {
    return _distribution
        .where((d) => (d['total_score'] as num).toDouble() < 0)
        .take(8)
        .toList();
  }

  // 加分项变动值总量（正数合计）
  double _positiveTotal() {
    return _getPositiveDistribution().fold<double>(
      0,
      (sum, item) => sum + ((item['total_score'] as num?)?.toDouble() ?? 0),
    );
  }

  // 扣分项变动值总量（负数取绝对值后合计）
  double _negativeTotal() {
    return _getNegativeDistribution().fold<double>(
      0,
      (sum, item) =>
          sum + ((item['total_score'] as num?)?.toDouble() ?? 0).abs(),
    );
  }

  // 变动值文本：正数带 + 号，保留 1 位小数
  String _fmtChangeValue(double v) {
    if (v > 0) return '+${v.toStringAsFixed(1)}';
    if (v < 0) return v.toStringAsFixed(1);
    return '0.0';
  }

  // 构建加分饼图数据
  List<PieChartSectionData> _buildPositivePieSections() {
    final positiveData = _getPositiveDistribution();
    final total = _positiveTotal();

    return positiveData.asMap().entries.map((entry) {
      final i = entry.key;
      final item = entry.value;
      final score = (item['total_score'] as num).toDouble();
      final pct = total > 0 ? (score / total * 100) : 0.0;
      return PieChartSectionData(
        color: _positivePalette[i % _positivePalette.length],
        value: score,
        // 扇区内两行显示：变动值总量（带 + 号） + 百分比
        title: '${_fmtChangeValue(score)}\n${pct.toStringAsFixed(0)}%',
        titleStyle: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          height: 1.1,
          fontWeight: FontWeight.bold,
        ),
        radius: 58,
      );
    }).toList();
  }

  // 构建扣分饼图数据
  List<PieChartSectionData> _buildNegativePieSections() {
    final negativeData = _getNegativeDistribution();
    final total = _negativeTotal();

    return negativeData.asMap().entries.map((entry) {
      final i = entry.key;
      final item = entry.value;
      // 原始带符号的变动值（用于文字展示），取绝对值用于扇区占比
      final signedScore = (item['total_score'] as num).toDouble();
      final score = signedScore.abs();
      final pct = total > 0 ? (score / total * 100) : 0.0;
      return PieChartSectionData(
        color: _negativePalette[i % _negativePalette.length],
        value: score,
        // 扇区内两行显示：变动值总量（带负号） + 百分比
        title: '${_fmtChangeValue(signedScore)}\n${pct.toStringAsFixed(0)}%',
        titleStyle: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          height: 1.1,
          fontWeight: FontWeight.bold,
        ),
        radius: 58,
      );
    }).toList();
  }

  // 构建分布图例：每项一行（圆点 + 名称 + 变动值 + 百分比）
  List<Widget> _buildDistributionLegend({
    required List<Map<String, dynamic>> data,
    required List<Color> colors,
    required double total,
  }) {
    return [
      for (var i = 0; i < data.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3.5),
          child: _LegendRow(
            color: colors[i % colors.length],
            name: data[i]['item_name'] as String? ?? '未命名',
            pct: total > 0
                ? ((data[i]['total_score'] as num).toDouble().abs() /
                          total *
                          100)
                      .toStringAsFixed(0)
                : '0',
            valueText: _fmtChangeValue(
              (data[i]['total_score'] as num).toDouble(),
            ),
            isPositive: (data[i]['total_score'] as num).toDouble() >= 0,
          ),
        ),
    ];
  }
}

// ==================== 页面私有视觉组件 ====================

/// 统一的轻玻璃面板。
///
/// GlassContainer 不是 Material，不提供 DefaultTextStyle；缺了它，卡片里的
/// Text 会落回 MaterialApp 的调试兜底样式（红色等宽 + 黄线）。这里显式补上。
class _GlassPanel extends StatelessWidget {
  const _GlassPanel({
    required this.child,
    this.padding = const EdgeInsets.all(18),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      padding: padding,
      shape: const LiquidRoundedSuperellipse(borderRadius: 24),
      useOwnLayer: true,
      quality: GlassQuality.standard,
      settings: _panelGlassSettings,
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!,
        child: child,
      ),
    );
  }
}

/// 面板标题：图标底块 + 标题 + 副标题。
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({
    required this.icon,
    required this.accent,
    required this.title,
    this.subtitle,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 18, color: accent),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 1),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 分布单侧的小标题：色点 + 名称 + 右侧总量徽章。
class _DistributionSideHeader extends StatelessWidget {
  const _DistributionSideHeader({
    required this.isPositive,
    required this.accent,
    required this.total,
  });

  final bool isPositive;
  final Color accent;
  final double? total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          isPositive ? '加分项' : '扣分项',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: accent,
          ),
        ),
        const Spacer(),
        if (total != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              isPositive
                  ? '+${total!.toStringAsFixed(1)}'
                  : '-${total!.toStringAsFixed(1)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          )
        else
          Text(
            '暂无',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

/// 图例行：圆点 + 名称 + 变动值 + 百分比。
class _LegendRow extends StatelessWidget {
  const _LegendRow({
    required this.color,
    required this.name,
    required this.valueText,
    required this.pct,
    required this.isPositive,
  });

  final Color color;
  final String name;
  final String valueText;
  final String pct;
  final bool isPositive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurface),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          valueText,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: isPositive ? _positiveColor : _negativeColor,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 36,
          child: Text(
            '$pct%',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// 指标磁贴：图标 + 大数字 + 标签。
class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: color,
              height: 1.1,
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 指标之间的 1px 竖向分隔线（替代 Material 的 VerticalDivider）。
class _MetricDivider extends StatelessWidget {
  const _MetricDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 46,
      color: color.withValues(alpha: 0.5),
    );
  }
}

/// 空状态：图标 + 标题 + 可选说明。
class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    this.hint,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String? hint;

  /// 紧凑模式（分布面板里单侧为空时用，高度更小）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 18 : 30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: compact ? 28 : 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (hint != null) ...[
              const SizedBox(height: 3),
              Text(
                hint!,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

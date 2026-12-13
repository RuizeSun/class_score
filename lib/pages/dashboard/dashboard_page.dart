import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../database/database_helper.dart';
import '../../models/schedule_adjustment.dart';
import '../../providers/auth_provider.dart';
import '../../providers/score_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion.dart';
import '../../widgets/student_name_text.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key, this.onOpenQueryTab, this.visible});

  /// 点击「最近评分」卡片时请求切换到「查询」Tab。
  ///
  /// 查询页本身是底部导航的 Tab（Scaffold 无 AppBar / 返回按钮），
  /// 因此这里不能再 Navigator.push 压成整屏路由，否则用户无法返回；
  /// 改由 HomePage 注入「切 Tab」回调，仪表盘只负责发出通知。
  final VoidCallback? onOpenQueryTab;

  /// 仪表盘当前是否处于可见的 Tab（由 HomePage 注入）。
  ///
  /// 为 null 时按「一直可见」处理——单测与任何独立使用都不会因此失效。
  ///
  /// 这个信号存在的唯一目的，是**不让看不见的页面继续查库**：记一次分会让
  /// [ScoreProvider] 发通知，仪表盘要跑六条查询（含两次按周期扫整张
  /// score_records 的聚合）。用户明明在评分页，这六条查询纯属白跑，却要在
  /// 滑动/淡入动画的同一段帧预算里跟渲染抢时间——这就是「一有动画就卡」的
  /// 一大来源。改成：不可见时只记一个「该刷新」的脏标记，回到本页再补一次。
  final ValueListenable<bool>? visible;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with AutomaticKeepAliveClientMixin<DashboardPage> {
  List<Map<String, dynamic>> _todaySchedules = [];
  List<Map<String, dynamic>> _recentRecords = [];
  List<Map<String, dynamic>> _groupRanking = [];
  List<Map<String, dynamic>> _positiveDistribution = [];
  List<Map<String, dynamic>> _negativeDistribution = [];

  /// 今日调休说明（如「调休：按周三课表」），无调休时为 null。
  String? _todayAdjustmentLabel;

  /// 今日总加分 / 总扣分：在 [_loadDashboardData] 里一次算好。
  ///
  /// 以前在 `build` 里用两次 `where+fold` 现算，等于每次重建（记分、悬停、
  /// 任何 setState）都把今日记录重新遍历一遍。
  double _totalPositive = 0;
  double _totalNegative = 0;

  /// 最近一次加载所用的今日生效星期，用于只在调休变化时重新加载课表。
  int? _loadedEffectiveWeekday;

  bool _loading = true;

  /// 是否已完成过一次加载：首次加载显示进度指示并淡入内容，
  /// 之后的数据刷新直接就地更新（避免每次评分后整屏闪一下）。
  bool _hasLoadedOnce = false;
  ScoreProvider? _scoreProvider;
  AuthProvider? _authProvider;

  /// 「最近评分」卡片展示的条数（下推到 SQL 的 LIMIT）。
  static const int recentRecordCount = 5;

  /// 加载序号：见 [_loadDashboardData] 的并发保护。
  int _loadGeneration = 0;

  /// 当前是否可见（初值取自 [DashboardPage.visible]，见 [initState]）。
  bool _visible = true;

  /// 不可见期间攒下的「内容已过期」标记：回到本页时只补跑一次。
  ///
  /// 用布尔而不是计数器：六条查询无论被通知几次，重跑一次拿到的都是最新状态。
  bool _reloadPending = false;

  @override
  void initState() {
    super.initState();
    _visible = widget.visible?.value ?? true;
    widget.visible?.addListener(_onVisibilityChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scoreProvider = context.read<ScoreProvider>();
      _scoreProvider?.addListener(_onScoreDataChanged);
      // 调休会改变今天实际生效的星期：仅在生效星期变化时重载，
      // 避免 AuthProvider 的定时轮询（每 10 秒）触发重复查库。
      _authProvider = context.read<AuthProvider>();
      _authProvider?.addListener(_onAuthScheduleChanged);
      if (_visible) {
        _loadDashboardData();
      } else {
        _reloadPending = true;
      }
    });
  }

  @override
  void dispose() {
    widget.visible?.removeListener(_onVisibilityChanged);
    _scoreProvider?.removeListener(_onScoreDataChanged);
    _authProvider?.removeListener(_onAuthScheduleChanged);
    super.dispose();
  }

  void _onScoreDataChanged() {
    if (!_visible) {
      _reloadPending = true;
      return;
    }
    _loadDashboardData();
  }

  void _onAuthScheduleChanged() {
    if (_authProvider?.todayEffectiveWeekday == _loadedEffectiveWeekday) return;
    if (!_visible) {
      _reloadPending = true;
      return;
    }
    _loadDashboardData();
  }

  /// 可见态变化：切回来时把离开期间攒下的刷新补跑一次。
  void _onVisibilityChanged() {
    final visible = widget.visible?.value ?? true;
    if (visible == _visible) return;
    _visible = visible;
    if (!visible || !_reloadPending) return;
    _reloadPending = false;
    _loadDashboardData();
  }

  Future<void> _loadDashboardData() async {
    // 并发保护：只有最新一次加载的结果允许写进 UI。评分一次会触发两次通知
    // （ScoreProvider 先重载记录、再重载统计），两次加载并发跑时后返回的旧
    // 结果可能盖掉新结果。
    final generation = ++_loadGeneration;

    final db = DatabaseHelper.instance;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));

    final startTimestamp = today.toIso8601String();
    final endTimestamp = tomorrow.toIso8601String();

    try {
      // 1. 获取今天课表（只显示还未结束的课程）
      //    调休后按「实际生效的星期」取课表；生效星期为 null 表示当天无课
      final auth = _authProvider;
      final effectiveWeekday = auth == null
          ? now.weekday
          : ScheduleAdjustment.effectiveWeekdayFor(
              auth.scheduleAdjustments,
              now,
            );
      _loadedEffectiveWeekday = effectiveWeekday;
      final adjustment = auth?.adjustmentFor(now);
      final schedules = effectiveWeekday == null
          ? <Map<String, dynamic>>[]
          : await db.getCourseSchedulesByWeekday(effectiveWeekday);

      // 根据当前时间过滤，只显示还未结束的课程
      final currentTime =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      final todaySchedules = schedules.where((s) {
        final endTime = _normalizeTime(s['end_time'] as String);
        return endTime.compareTo(currentTime) >= 0;
      }).toList();

      final adjustmentLabel = adjustment == null
          ? null
          : '调休：${ScheduleAdjustment.describeWeekday(adjustment['weekday'] as int)}';

      final currentPeriod = _scoreProvider?.currentPeriod;

      // 2. 今日评分记录：日期条件下推到 SQL。
      //    以前是「把整个周期的记录全读进内存，再在 Dart 里按日期前缀过滤」。
      final todayRecords = await db.getScoreRecords(
        period: currentPeriod,
        startDate: startTimestamp,
        endDate: endTimestamp,
      );

      // 3. 最近 5 条评分记录（不限今天）：排序与截断都交给 SQL。
      //    以前这里把「整个周期的记录」又查了一遍（与上面完全重复）。
      final recentRecords = await db.getScoreRecords(
        period: currentPeriod,
        limit: recentRecordCount,
      );

      // 4. 今日小组排名：成员今日分数在内存里按「学生 → 小组」汇总。
      //    以前这里用 getGroupTotalScores()（带聚合子查询）只是为了拿小组 id/name，
      //    分数其实是从今日记录自己算的，因此换成直接读 groups 表。
      final groups = await db.getGroups();
      final studentTodayScores = <int, double>{};
      for (final r in todayRecords) {
        if (r['target_type'] == 'student' && r['target_id'] != null) {
          final studentId = r['target_id'] as int;
          final score = (r['score'] as num?)?.toDouble() ?? 0;
          studentTodayScores[studentId] =
              (studentTodayScores[studentId] ?? 0) + score;
        }
      }
      // 获取学生-小组映射（仅统计参与小组总分的学生）
      final allStudents = await db.getStudents();
      final studentGroupMap = <int, int>{};
      for (final s in allStudents) {
        if (((s['include_in_group_total'] as int?) ?? 1) == 0) continue;
        studentGroupMap[s['id'] as int] = s['group_id'] as int;
      }
      // 获取每个小组的成员数量
      final groupMemberCount = <int, int>{};
      for (final s in allStudents) {
        final groupId = s['group_id'] as int;
        groupMemberCount[groupId] = (groupMemberCount[groupId] ?? 0) + 1;
      }
      // 计算每个小组今日总分（成员今日分数之和）
      final groupTodayScores = <int, double>{};
      for (final g in groups) {
        groupTodayScores[g['id'] as int] = 0;
      }
      for (final entry in studentTodayScores.entries) {
        final studentId = entry.key;
        final score = entry.value;
        final groupId = studentGroupMap[studentId];
        if (groupId != null) {
          groupTodayScores[groupId] = (groupTodayScores[groupId] ?? 0) + score;
        }
      }
      final groupRanking =
          groups.map((g) {
            final groupId = g['id'] as int;
            return {
              'id': groupId,
              'name': g['name'],
              'total_score': groupTodayScores[groupId] ?? 0,
            };
          }).toList()..sort(
            (a, b) => (b['total_score'] as double).compareTo(
              a['total_score'] as double,
            ),
          );

      // 过滤：如果"未分组"中没有成员，则隐藏该组
      final filteredGroupRanking = groupRanking.where((group) {
        final groupName = group['name'] as String;
        final groupId = group['id'] as int;
        if (groupName == '未分组') {
          final memberCount = groupMemberCount[groupId] ?? 0;
          return memberCount > 0;
        }
        return true;
      }).toList();

      // 5. 全班加分 / 扣分分布：一次聚合查询同时喂两张饼图
      final distribution = await db.getScoreDistributionByItem(
        targetType: 'student',
        startDate: startTimestamp,
        endDate: endTimestamp,
        period: currentPeriod,
      );
      final positiveData = distribution
          .where((d) => (d['total_score'] as num).toDouble() > 0)
          .take(6)
          .toList();
      final negativeData = distribution
          .where((d) => (d['total_score'] as num).toDouble() < 0)
          .take(6)
          .toList();

      // 一次性写进 UI：以前这里分了 5 次 setState，每轮查询都要重建一次整页
      // （并发保护同样在写之前再确认一次）。
      //
      // 今日总分也在这里算好：原来放在 build 里做两次 where+fold，等于每次重建
      // （含每次记分、每次悬停）都重新遍历一遍今日记录。
      final totalPositive = todayRecords
          .where((r) => (r['score'] as num).toDouble() > 0)
          .fold<double>(0, (sum, r) => sum + (r['score'] as num).toDouble());
      final totalNegative = todayRecords
          .where((r) => (r['score'] as num).toDouble() < 0)
          .fold<double>(
            0,
            (sum, r) => sum + (r['score'] as num).toDouble().abs(),
          );

      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _todaySchedules = todaySchedules;
        _todayAdjustmentLabel = adjustmentLabel;
        _recentRecords = recentRecords;
        _groupRanking = filteredGroupRanking;
        _positiveDistribution = positiveData;
        _negativeDistribution = negativeData;
        _totalPositive = totalPositive;
        _totalNegative = totalNegative;
        _loading = false;
        _hasLoadedOnce = true;
      });
    } catch (e) {
      debugPrint('Dashboard load error: $e');
      if (!mounted || generation != _loadGeneration) return;
      // 出错也要收掉加载态，否则首屏会一直停在转圈上。
      setState(() {
        _loading = false;
        _hasLoadedOnce = true;
      });
    }
  }

  /// 切走再切回本 Tab 时保留 State。
  ///
  /// 仪表盘在 PageView 里，默认离开视口就会被销毁，切回来 initState 重跑
  /// 六条查询——用户感受到的就是「切回主页先空白一下再填内容」。
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 仅首次加载显示进度指示：之后的数据刷新保留已有内容，避免整屏闪烁
    final showInitialLoading = _loading && !_hasLoadedOnce;

    // 首次加载与仪表盘内容交叉淡入淡出，替代过去的硬切
    return FadeThroughSwitcher(
      expand: true,
      switchKey: showInitialLoading ? 'loading' : 'content',
      child: showInitialLoading
          ? const Center(child: CircularProgressIndicator())
          : _buildLoadedView(context),
    );
  }

  /// 加载完成后的仪表盘内容：卡片网格。
  Widget _buildLoadedView(BuildContext context) {
    final now = DateTime.now();
    final weekDays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
    final weekDayName = weekDays[now.weekday - 1];

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _loadDashboardData,
        child: CustomScrollView(
          slivers: [
            // 卡片网格 — 磁贴设计系统
            SliverPadding(
              // 顶部留白走全站统一值（见 [appPageTopPadding]），左右/底部仍是
              // 本页栅格的 24：三列宽度按 (宽-48-40)/3 算，改水平边距会换列数。
              padding: const EdgeInsets.fromLTRB(
                24,
                appPageTopPadding,
                24,
                24,
              ),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  // 1280x960 固定尺寸下实现 3 列: (1280-48-40)/3 ≈ 397
                  maxCrossAxisExtent: 397,
                  mainAxisSpacing: 20,
                  crossAxisSpacing: 20,
                  childAspectRatio: 1.6,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  switch (index) {
                    case 0:
                      return _DateScheduleCard(
                        date: now,
                        weekDayName: weekDayName,
                        schedules: _todaySchedules,
                        adjustmentLabel: _todayAdjustmentLabel,
                      );
                    case 1:
                      return _RecentScoresCard(
                        records: _recentRecords,
                        onTap: widget.onOpenQueryTab,
                      );
                    case 2:
                      return _TotalScoresCard(
                        positive: _totalPositive,
                        negative: _totalNegative,
                      );
                    case 3:
                      return _GroupRankingCard(ranking: _groupRanking);
                    case 4:
                      return _PieChartCard(
                        title: '今日加分分布',
                        distribution: _positiveDistribution,
                        isPositive: true,
                      );
                    case 5:
                      return _PieChartCard(
                        title: '今日扣分分布',
                        distribution: _negativeDistribution,
                        isPositive: false,
                      );
                    default:
                      return const SizedBox();
                  }
                }, childCount: 6),
              ),
            ),
            // 底部占位
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        ),
      ),
    );
  }
}

// ========== 卡片1: 日期与课表 ==========
class _DateScheduleCard extends StatelessWidget {
  final DateTime date;
  final String weekDayName;
  final List<Map<String, dynamic>> schedules;

  /// 今日调休说明（如「调休：按周三课表」），无调休时为 null。
  final String? adjustmentLabel;

  const _DateScheduleCard({
    required this.date,
    required this.weekDayName,
    required this.schedules,
    this.adjustmentLabel,
  });

  @override
  Widget build(BuildContext context) {
    final dateStr = '${date.year}年${date.month}月${date.day}日';
    final adjustmentLabel = this.adjustmentLabel;

    return _CardWidget(
      icon: Icons.calendar_today,
      iconColor: Colors.blue,
      title: '日期与课表',
      surfaceColor: Colors.blue.shade50,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            dateStr,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          Text(
            weekDayName,
            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
          if (adjustmentLabel != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  const Icon(
                    Icons.event_repeat,
                    size: 14,
                    color: Colors.deepOrange,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      adjustmentLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.deepOrange,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (schedules.isEmpty)
            adjustmentLabel != null
                ? Text(
                    '今日调休，无课程安排',
                    style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                  )
                : _EmptyStateWidget()
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 显示前N节课程，如果超过3节则显示滚动区域
                ...schedules.take(3).map((s) {
                  final courseName = s['course_name'] as String;
                  final startTime = s['start_time'] as String;
                  final endTime = s['end_time'] as String;
                  return Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 4,
                          height: 4,
                          decoration: const BoxDecoration(
                            color: Colors.blue,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '$courseName $startTime-$endTime',
                            style: const TextStyle(fontSize: 11),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
                // 如果课程超过3节，显示"查看更多"提示
                if (schedules.length > 3)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '共${schedules.length}节课，上拉查看全部',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.grey[500],
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

// ========== 卡片2: 最近评分 ==========
class _RecentScoresCard extends StatefulWidget {
  final List<Map<String, dynamic>> records;

  /// 点击卡片：切换到「查询」Tab 查看全部记录；为空时卡片不可点击。
  final VoidCallback? onTap;

  const _RecentScoresCard({required this.records, this.onTap});

  @override
  State<_RecentScoresCard> createState() => _RecentScoresCardState();
}

class _RecentScoresCardState extends State<_RecentScoresCard> {
  /// 桌面端悬停反馈：可点击磁贴稍微浮起，配合手型光标提示「可以点」。
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final records = widget.records;
    final onTap = widget.onTap;

    final card = _CardWidget(
      icon: Icons.history,
      iconColor: Colors.purple,
      title: '最近评分',
      surfaceColor: Colors.purple.shade50,
      // 可点击时在标题行右侧给出「查看全部」的入口提示
      trailing: onTap == null
          ? null
          : Icon(Icons.chevron_right, size: 18, color: Colors.grey.shade600),
      child: records.isEmpty
          ? _EmptyStateWidget()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: records.map((r) {
                final score = (r['score'] as num).toDouble();
                final targetName = r['target_name'] as String? ?? '未知';
                final reason = r['reason'] as String? ?? '';
                final scoreItemName =
                    r['score_item_name'] as String? ??
                    r['custom_name'] as String? ??
                    '-';

                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          color: score >= 0 ? Colors.green : Colors.red,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 姓名#学号（学号灰色）· 评分项
                            Text.rich(
                              TextSpan(
                                children: [
                                  StudentDisplay.span(
                                    name: targetName,
                                    studentNumber:
                                        r['target_student_number'] as String? ??
                                        '',
                                  ),
                                  TextSpan(text: ' · $scoreItemName'),
                                ],
                              ),
                              style: const TextStyle(fontSize: 12),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (reason.isNotEmpty)
                              Text(
                                reason,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey[600],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                      Text(
                        score >= 0
                            ? '+${score.toInt()}'
                            : score.toStringAsFixed(1),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: score >= 0 ? Colors.green : Colors.red,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );

    if (onTap == null) {
      return card;
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedScale(
          scale: _hovered ? 1.02 : 1.0,
          duration: AppMotion.resolve(context, AppMotion.fast),
          curve: AppMotion.curve,
          child: card,
        ),
      ),
    );
  }
}

// ========== 卡片3: 今日总加分/总扣分 ==========
class _TotalScoresCard extends StatelessWidget {
  final double positive;
  final double negative;

  const _TotalScoresCard({required this.positive, required this.negative});

  @override
  Widget build(BuildContext context) {
    return _CardWidget(
      icon: Icons.analytics,
      iconColor: Colors.orange,
      title: '今日总分',
      surfaceColor: Colors.green.shade50,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _ScoreItem(
              label: '总加分',
              value: positive,
              color: Colors.green,
              icon: Icons.arrow_upward,
            ),
            const SizedBox(width: 16),
            Container(width: 1, height: 50, color: Colors.grey[300]),
            const SizedBox(width: 16),
            _ScoreItem(
              label: '总扣分',
              value: negative,
              color: Colors.red,
              icon: Icons.arrow_downward,
            ),
          ],
        ),
      ),
    );
  }
}

class _ScoreItem extends StatelessWidget {
  final String label;
  final double value;
  final Color color;
  final IconData icon;

  const _ScoreItem({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(height: 4),
        Text(
          '$value',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        Text(label, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
      ],
    );
  }
}

// ========== 卡片4: 小组排名 ==========
class _GroupRankingCard extends StatelessWidget {
  final List<Map<String, dynamic>> ranking;

  const _GroupRankingCard({required this.ranking});

  @override
  Widget build(BuildContext context) {
    return _CardWidget(
      icon: Icons.groups,
      iconColor: Colors.teal,
      title: '今日小组排名',
      surfaceColor: Colors.orange.shade50,
      child: ranking.isEmpty
          ? _EmptyStateWidget()
          : ListView.builder(
              shrinkWrap: true,
              // 如果希望卡片内部能上下滚动查看超出的小组，可以删除下面这一行
              // physics: const NeverScrollableScrollPhysics(),
              itemCount: ranking.take(5).length,
              itemBuilder: (context, index) {
                final group = ranking[index];
                final name = group['name'] as String;
                final score = (group['total_score'] as num).toDouble();
                final isTop = index == 0;
                final isSecond = index == 1;
                final isThird = index == 2;

                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: isTop
                              ? Colors.amber
                              : isSecond
                              ? Colors.grey[300]
                              : isThird
                              ? Colors.orange[300]
                              : Colors.grey[200],
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: Text(
                            '${index + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: isTop || isSecond || isThird
                                  ? Colors.white
                                  : Colors.grey[700],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          name,
                          style: const TextStyle(fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        score.toStringAsFixed(1),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: score >= 0 ? Colors.green : Colors.red,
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

// ========== 卡片5&6: 饼形图 ==========
class _PieChartCard extends StatelessWidget {
  final String title;
  final List<Map<String, dynamic>> distribution;
  final bool isPositive;

  const _PieChartCard({
    required this.title,
    required this.distribution,
    this.isPositive = false,
  });

  @override
  Widget build(BuildContext context) {
    return _CardWidget(
      icon: isPositive ? Icons.add_circle : Icons.remove_circle,
      iconColor: isPositive ? Colors.green : Colors.red,
      title: title,
      surfaceColor: isPositive ? Colors.teal.shade50 : Colors.amber.shade50,
      child: distribution.isEmpty
          ? _EmptyStateWidget()
          : Row(
              // 改变为左右布局
              children: [
                // 左侧饼图
                Expanded(
                  flex: 4,
                  child: AspectRatio(
                    aspectRatio: 1,
                    // 每次记分仪表盘都会整页重建；饼图是这一页最贵的绘制单元，
                    // 单独封一层 RepaintBoundary，其它卡片重绘时不连带重算它。
                    child: RepaintBoundary(
                      child: PieChart(
                        PieChartData(
                          sections: _buildPieSections(),
                          centerSpaceRadius: 20, // 缩小中心圆半径以适应紧凑空间
                          sectionsSpace: 0.5,
                          borderData: FlBorderData(show: false),
                        ),
                        // 数据切换走图表自带的补间动画，与应用其它过渡同一节奏
                        duration: AppMotion.medium,
                        curve: AppMotion.curve,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 右侧图例
                Expanded(
                  flex: 5,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: _buildLegend(),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  List<PieChartSectionData> _buildPieSections() {
    final colors = isPositive
        ? [
            Colors.green,
            Colors.lightGreen,
            Colors.teal,
            Colors.cyan,
            Colors.blue,
            Colors.indigo,
          ]
        : [
            Colors.red,
            Colors.redAccent,
            Colors.orange,
            Colors.deepOrange,
            Colors.pink,
            Colors.purple,
          ];

    // 这里原本在 map 回调里对整个分布做 fold 求 total（O(n²)），但算出来的占比
    // 并没有用上——饼图不显示百分比，fl_chart 自己按 value 求比例，故整段删除。
    return distribution.asMap().entries.map((entry) {
      final i = entry.key;
      final item = entry.value;
      final score = (item['total_score'] as num).toDouble().abs();
      return PieChartSectionData(
        color: colors[i % colors.length],
        value: score,
        title: '',
        titleStyle: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
        radius: 50,
      );
    }).toList();
  }

  List<Widget> _buildLegend() {
    return distribution.map((item) {
      final itemName = item['item_name'] as String;
      final count = item['count'] as int? ?? 0;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                itemName,
                style: const TextStyle(fontSize: 11),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                '$count次',
                style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }).toList();
  }
}

// ========== 空状态组件 — 磁贴设计系统 ==========
class _EmptyStateWidget extends StatelessWidget {
  const _EmptyStateWidget();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.bar_chart, size: 40, color: Colors.grey.shade400),
          const SizedBox(height: 8),
          Text(
            '暂无数据',
            style: TextStyle(fontSize: 14, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
  }
}

// ========== 通用卡片组件 — 磁贴设计系统 ==========
class _CardWidget extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final Widget child;
  final Color surfaceColor;

  /// 标题行右侧的附加控件（如「查看全部」箭头）；为空时不占位。
  final Widget? trailing;

  const _CardWidget({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.child,
    this.surfaceColor = Colors.white,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: iconColor),
                const SizedBox(width: 6),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (trailing != null) ...[const Spacer(), trailing!],
              ],
            ),
            const SizedBox(height: 12),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

/// Normalize a time string to HH:MM format (with leading zeros).
/// E.g. "8:0" -> "08:00", "9:30" -> "09:30"
String _normalizeTime(String time) {
  final parts = time.split(':');
  final hour = int.tryParse(parts[0]) ?? 0;
  final minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
  return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

// ========== 工具函数 ==========
String _formatTime(String isoTime) {
  try {
    final dt = DateTime.parse(isoTime);
    final now = DateTime.now();
    final diff = now.difference(dt);

    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes}分钟前';
    if (diff.inDays < 1) return '${diff.inHours}小时前';
    return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  } catch (_) {
    return isoTime.substring(5); // 显示 MM-DD
  }
}

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../providers/group_provider.dart';
import '../../providers/student_provider.dart';
import '../../providers/score_item_provider.dart';
import 'pin_dialogs.dart';
import 'group_management.dart';
import 'student_management.dart';
import 'score_items_management.dart';
import 'course_schedule_management.dart';
import 'desktop_schedule_settings.dart';
import 'usb_key_management.dart';
import 'system_settings.dart';
import 'period_management.dart';
import 'personalization_view.dart';
import 'scoring_rules_view.dart';
import 'ai_provider_settings.dart';
import 'sync_conflict_view.dart';
import 'sync_settings_view.dart';
import 'settings_common.dart';
import 'settings_glass.dart';
import '../../theme/app_theme.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/motion.dart';
import '../../models/group.dart';
import '../../models/student.dart';
import '../../models/score_item.dart';

class SettingsHubPage extends StatefulWidget {
  const SettingsHubPage({super.key});

  @override
  State<SettingsHubPage> createState() => _SettingsHubPageState();
}

enum SettingsSection {
  personalization,
  group,
  student,
  scoreItems,
  scoringRules,
  courseSchedule,
  desktopSchedule,
  period,
  usbKey,
  aiProvider,
  sync,
  syncConflicts,
  system,
}

class _SettingsHubPageState extends State<SettingsHubPage>
    with AutomaticKeepAliveClientMixin<SettingsHubPage> {
  static const double _breakpoint = 800;
  static const double _sidebarWidth = 260;

  SettingsSection _current = SettingsSection.personalization;

  @override
  void initState() {
    super.initState();
    // 同步页里的「逐条查看并处理」跳到这里；分项切换是这一页的内部状态，
    // 所以跳转钩子必须由 Hub 提供，而不是让同步页去 push 一个整屏页
    //（设置 Tab 内的二级页不能用 Navigator.push）。
    SyncSettingsView.openConflicts = () {
      if (!mounted) return;
      setState(() => _current = SettingsSection.syncConflicts);
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<GroupProvider>().loadGroups();
      context.read<StudentProvider>().loadStudents();
      context.read<ScoreItemProvider>().loadItems();
    });
  }

  /// 切走再切回「设置」Tab 时保留 State：当前分项、滚动位置与输入框内容都不该丢。
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= _breakpoint;
        final sidebar = _buildSidebar(isWide);

        // 没有 AppBar：Material 的 AppBar 会自带 surfaceTint 染色与 Material
        // 阴影排版，跟整页玻璃不是一个语言；标题本来就由 SettingsSectionScaffold
        // 的页头给出，AppBar 只是重复一遍。窄屏需要的「打开侧边栏」入口改成
        // 一条自制玻璃栏（见下面的 Row）。
        return Scaffold(
          // 底色跟着全站走：浅色用主题 surface（随种子色，默认偏冷白、粉色
          // 种子下偏暖），深色纯黑。以前这里写死 iOS grouped 的 #F2F2F7，
          // 从主页或侧边栏切进来会明显「换了一层底色」。
          backgroundColor: appPageBackground(scheme),
          drawer: isWide ? null : Drawer(child: sidebar),
          body: Column(
            children: [
              if (!isWide) _buildCompactHeader(),
              Expanded(
                child: isWide
                    ? Row(
                        children: [
                          sidebar,
                          const GlassDivider.vertical(),
                          Expanded(child: _buildContent(context)),
                        ],
                      )
                    : _buildContent(context),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 窄屏顶部：玻璃菜单栏 + 当前分项名。
  ///
  /// `Scaffold.drawer` 本身保留（它是路由骨架，不是内容表面）；这里只是把
  /// 「打开菜单」的入口和标题做成一条玻璃条。
  Widget _buildCompactHeader() {
    final scheme = Theme.of(context).colorScheme;
    return GlassContainer(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      shape: LiquidRoundedSuperellipse(borderRadius: 18),
      useOwnLayer: true,
      settings: denseGlassButtonSettings,
      child: Row(
        children: [
          Builder(
            builder: (ctx) => GlassIconAction(
              icon: const Icon(Icons.menu, size: 20),
              tooltip: '打开设置菜单',
              size: 36,
              onPressed: () => Scaffold.of(ctx).openDrawer(),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _titleOf(_current),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar(bool isWide) {
    final scheme = Theme.of(context).colorScheme;

    Widget item(IconData icon, String text, SettingsSection section) {
      final selected = _current == section;
      // GlassListTile.isSelected 只在编辑模式下才画高亮，所以选中态自己补一层
      // 底色——侧边栏的「当前在哪一项」必须一眼看出来。
      //
      // ## 过渡看不见，真正的原因是「幅度」，不是「时长」
      //
      // 拿实机录屏逐帧量过：选中态底色 RGB 与未选中只差 **14**（255 → 241，
      // 约 5.5%）。这个量级下，无论把动画拉多长，眼睛都只会读到「闪了一下」。
      // 反证：把时长临时放大到 2 秒，录屏里依然是「看不出渐变」——因为它本来
      // 就不是速度问题。
      //
      // 所以高亮底色要**足够重**：alpha 取 0.28，白底上的平均差约 39，
      // 与原生 iOS 侧边栏的 #D1D1D6（与白底差约 42）同量级。低于这个量级，
      // 加多少动画都是白费。
      //
      // 同时**三样东西必须一起动**：底板、标题字色、图标色。以前标题走
      // `titleStyle: selected ? ... : null`、图标走 `leadingIconColor`，
      // 都是一帧换值——即便底板有过渡，读者的注意力也会被文字那一跳抓走。
      //
      // 另外两点：
      // 1. **每行都挂这层**（没选中就是完全透明）。只在选中行挂的话，切分项时
      //    旧行是瞬间消失、新行是凭空出现，连插值的机会都没有。
      // 2. **圆角用 RoundedSuperellipseBorder**：卡片是 26px 连续圆角
      //    （LiquidRoundedSuperellipse），行内高亮用普通圆角矩形会露出硬边，
      //    像贴了一张方片。取 20 = 卡片的 26 减去四边的 6，内外同心。
      final duration = AppMotion.resolve(context, AppMotion.medium);
      // 高亮底色的浓度：0.28 让白底上的差达到约 39，和原生侧边栏同量级。
      const selectedFillAlpha = 0.28;
      final targetColor = selected ? scheme.primary : scheme.onSurface;

      return AnimatedContainer(
        duration: duration,
        curve: AppMotion.curve,
        // **四边统一 6**。以前写的是 horizontal 6 / vertical 1——左右有让位、
        // 上下几乎贴着卡片边，高亮看着像被卡片裁掉了上下两截。圆角 20 是
        // 卡片的 26 减这 6，四边等距之后内外两个连续圆角才是同心的。
        margin: const EdgeInsets.all(6),
        // **必须裁切**：`GlassListTile` 自带一层「按下高亮」——一个 alpha 0.08、
        // **没有圆角**的 AnimatedContainer，铺满整行。按住鼠标时它会露出四个
        // 直角，在 26px 连续圆角的卡片里就是一个灰色方块。Container 设了
        // decoration 后 clipBehavior 会把子树裁到该形状，正好把这层高亮连同
        // 它一起收进 20px 连续圆角里，和选中胶囊同一个形状。
        clipBehavior: Clip.antiAlias,
        decoration: ShapeDecoration(
          color: scheme.primary.withValues(alpha: selected ? selectedFillAlpha : 0),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
        child: GlassListTile(
          // 垂直内边距 11：行内容（图标 22）上下各 11 → **胶囊本体 44pt**，
          // 和 iOS 侧边栏的行高同档。注意 `margin` 是加在 decoration **外侧**的，
          // 它只决定胶囊离卡片边多远、不增高胶囊；胶囊的高度全靠这个
          // contentPadding——上一版把它压到 6，胶囊就只剩 34pt，明显太矮。
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          // 图标颜色也走补间：GlassListTile 的 leadingIconColor 是直接换值的，
          // 传进来就是瞬变；改成自己包一层 TweenAnimationBuilder。
          leading: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: targetColor),
            duration: duration,
            curve: AppMotion.curve,
            builder: (context, color, _) => Icon(icon, color: color),
          ),
          title: AnimatedDefaultTextStyle(
            duration: duration,
            curve: AppMotion.curve,
            // 字号两种状态都写 16：改成 15 会让文字宽度变化，观感上又是一次跳。
            style: TextStyle(
              fontSize: 16,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: targetColor,
            ),
            child: Text(text),
          ),
          onTap: () {
            setState(() => _current = section);
            if (!isWide && mounted) Navigator.of(context).pop();
          },
        ),
      );
    }

    return SizedBox(
      width: _sidebarWidth,
      child: ListView(
        // 顶部与右侧内容区的页头对齐（见 SettingsLayout.headerPadding），
        // 否则左栏第一张卡片比右边标题高一截，整页看着是歪的。
        padding: const EdgeInsets.fromLTRB(8, appPageTopPadding - 4, 8, 12),
        children: [
          SettingsGroupCard(
            // 行被 AnimatedContainer 包了一层，组件就推断不出「前一行有
            // leading」了（会退化成 16，分隔线横穿到图标下面），显式给 56。
            dividerIndent: 56,
            children: [
              item(Icons.palette, '个性化', SettingsSection.personalization),
            ],
          ),
          SettingsGroupCard(
            header: '数据',
            dividerIndent: 56,
            children: [
              item(Icons.group, '分组管理', SettingsSection.group),
              item(Icons.person, '学生管理', SettingsSection.student),
              item(Icons.list_alt, '预设评分项', SettingsSection.scoreItems),
              item(Icons.rule, '计分规则', SettingsSection.scoringRules),
              item(Icons.calendar_month, '课程表管理', SettingsSection.courseSchedule),
              item(Icons.desktop_windows, '桌面课表', SettingsSection.desktopSchedule),
              item(Icons.calendar_today, '评分周期', SettingsSection.period),
            ],
          ),
          SettingsGroupCard(
            header: '系统',
            dividerIndent: 56,
            children: [
              item(Icons.usb, '物理密钥管理', SettingsSection.usbKey),
              item(Icons.smart_toy_outlined, 'AI 服务商', SettingsSection.aiProvider),
              item(Icons.cloud_sync, '多端同步', SettingsSection.sync),
              item(Icons.settings, '系统设置', SettingsSection.system),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final section = _current;
    // 分项切换（页头 + 内容）整体淡入上移：过去是硬切，且各分项高度不同，
    // 切换时会突兀地跳一下
    return FadeThroughSwitcher(
      switchKey: section,
      expand: true,
      child: SettingsSectionScaffold(
        title: _titleOf(section),
        subtitle: _subtitleOf(section),
        scrollable: _isScrollable(section),
        child: _buildSectionActions(context),
      ),
    );
  }

  /// 表单型分项由骨架提供滚动；列表型分项由自身 ListView 滚动。
  bool _isScrollable(SettingsSection section) {
    switch (section) {
      case SettingsSection.personalization:
      case SettingsSection.scoringRules:
      case SettingsSection.period:
      case SettingsSection.aiProvider:
      case SettingsSection.sync:
      case SettingsSection.system:
        return true;
      // 冲突页自己用 ListView 滚动（条目可能很多）。
      case SettingsSection.syncConflicts:
        return false;
      case SettingsSection.group:
      case SettingsSection.student:
      case SettingsSection.scoreItems:
      case SettingsSection.courseSchedule:
      case SettingsSection.usbKey:
        return false;
      case SettingsSection.desktopSchedule:
        return true;
    }
  }

  /// 各分项统一页头说明。
  String _subtitleOf(SettingsSection section) {
    switch (section) {
      case SettingsSection.personalization:
        return '选择主题色、玻璃质感档位，并控制锁定状态下的窗口行为。';
      case SettingsSection.group:
        return '维护小组，支持查看成员与批量调整分组。';
      case SettingsSection.student:
        return '维护学生信息与所属小组，支持从 CSV / Excel 批量导入。';
      case SettingsSection.scoreItems:
        return '维护评分页可快速使用的预设评分项。';
      case SettingsSection.scoringRules:
        return '统一设置初始分、小组总分计算方式与允许分值范围。';
      case SettingsSection.courseSchedule:
        return '维护课程表，支持网格 / 表格编辑与批量导入。';
      case SettingsSection.desktopSchedule:
        return '在桌面上常驻显示今日课程、课间与上课倒计时。';
      case SettingsSection.period:
        return '查看当前评分周期，并可切换到上一 / 下一周期。';
      case SettingsSection.usbKey:
        return '管理用于解锁应用的 U 盘物理密钥。';
      case SettingsSection.aiProvider:
        return '配置用于花名册识别的视觉大模型接口（OpenAI 兼容协议）。';
      case SettingsSection.sync:
        return '用你自己的对象存储，在多台电脑之间同步班级数据。';
      case SettingsSection.syncConflicts:
        return '两端都改过同一条内容时先留在这里。逐条看清差在哪，再选保留哪一份。';
      case SettingsSection.system:
        return '密码解锁、数据备份导出与重置操作。';
    }
  }

  Widget _buildSectionActions(BuildContext context) {
    switch (_current) {
      case SettingsSection.group:
        return GroupManagementView(
          onShowGroupDialog: ({Group? group}) =>
              showGroupDialog(context, group: group),
          onShowGroupMembers: (Group group) => showGroupMembers(context, group),
        );
      case SettingsSection.student:
        return StudentManagementView(
          onShowStudentDialog: ({Student? student}) =>
              showStudentDialog(context, student: student),
        );
      case SettingsSection.scoreItems:
        return ScoreItemsManagementView(
          onShowItemDialog: ({ScoreItem? item}) =>
              showScoreItemDialog(context, item: item),
        );
      case SettingsSection.scoringRules:
        return const ScoringRulesView();
      case SettingsSection.courseSchedule:
        return CourseScheduleManagementView(
          onShowCourseDialog: ({Map<String, dynamic>? schedule}) =>
              showCourseScheduleDialog(context, schedule: schedule),
          onShowAdjustmentDialog: ({DateTime? date}) =>
              showScheduleAdjustmentDialog(context, date: date),
        );
      case SettingsSection.desktopSchedule:
        return const DesktopScheduleSettingsView();
      case SettingsSection.sync:
        return const SyncSettingsView();
      case SettingsSection.syncConflicts:
        return const SyncConflictView();
      case SettingsSection.period:
        return const PeriodManagementView();
      case SettingsSection.usbKey:
        return UsbKeyManagementView(
          onWriteKey: () => showWriteKeyDialog(context),
          onRenameKey: (int id, String label) =>
              showRenameKeyDialog(context, id, label),
          onDeleteKey: (int id) => confirmDeleteKey(context, id),
          onVerifyPinForUsbActions: () async => verifyPinForUsbActions(context),
        );
      case SettingsSection.personalization:
        return const PersonalizationView();
      case SettingsSection.aiProvider:
        return const AiProviderSettingsView();
      case SettingsSection.system:
        return const SystemSettingsView();
    }
  }

  String _titleOf(SettingsSection section) {
    switch (section) {
      case SettingsSection.group:
        return '分组管理';
      case SettingsSection.student:
        return '学生管理';
      case SettingsSection.scoreItems:
        return '预设评分项';
      case SettingsSection.scoringRules:
        return '计分规则';
      case SettingsSection.courseSchedule:
        return '课程表管理';
      case SettingsSection.desktopSchedule:
        return '桌面课表';
      case SettingsSection.period:
        return '评分周期';
      case SettingsSection.usbKey:
        return '物理密钥管理';
      case SettingsSection.aiProvider:
        return 'AI 服务商';
      case SettingsSection.personalization:
        return '个性化';
      case SettingsSection.sync:
        return '多端同步';
      case SettingsSection.syncConflicts:
        return '同步冲突';
      case SettingsSection.system:
        return '系统设置';
    }
  }
}

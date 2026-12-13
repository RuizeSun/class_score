import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import '../../models/window_close_action.dart';
import '../../providers/auth_provider.dart';
import '../../providers/personalization_provider.dart';
import '../../providers/score_provider.dart';
import '../../services/app_shell_service.dart';
import '../../services/sync/sync_service.dart';
import '../../services/tray_service.dart';
import '../../services/window_service.dart';
import '../score/score_input_page.dart';
import '../analysis/statistics_page.dart';
import 'bar_icon_action.dart';
import 'home_bottom_bar.dart';
import 'home_nav_rail.dart';
import 'home_status_bar.dart';
import 'sync_status_button.dart';
import 'unlock_page.dart';
import 'usb_key_page.dart';
import '../settings/settings_hub_page.dart';
import '../dashboard/dashboard_page.dart';

/// 主界面导航布局：合并底部栏（导航 + 状态栏同一条胶囊）。
///
/// 两种形态都保留在代码里，便于对比后再定稿：
/// * 关闭 —— 左侧竖向玻璃栏（收起只有图标、悬停展开），顶部保留状态栏；
/// * 开启 —— 导航与状态栏合并成底部一条玻璃胶囊（HomeBottomBar）。
///
/// 定稿后应当删掉另一套，而不是长期留一个开关。
const bool _useMergedBottomBar = true;

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with WidgetsBindingObserver, WindowListener {
  /// 「查询」Tab 在 [_pages] / NavigationBar destinations 中的下标。
  ///
  /// 主页仪表盘的「最近评分」卡片需要跳到查询页，显式命名避免魔法数字。
  static const int _queryTabIndex = 2;

  /// 「设置」Tab 的下标：状态栏的同步面板要跳到「多端同步」分项。
  static const int _settingsTabIndex = 3;

  /// 导航/状态栏胶囊的 key：解锁浮层要用它的实测矩形来挖空与定位。
  final GlobalKey _navBarKey = GlobalKey();

  int _currentIndex = 0;

  late final PageController _pageController;

  /// [AuthProvider] 的引用（在 [initState] 取出，供 [dispose] 使用）。
  late final AuthProvider _auth;

  late final List<Widget> _pages;

  /// 仪表盘是否处在可见 Tab：注入给 [DashboardPage]，让它别在背后白查六条。
  ///
  /// 切走时**立刻**置 false（动画 300ms 期间攒下的记分不再触发重查）；
  /// 切回时等切换动画真正结束才置 true（避免六条查询和滑动动画抢帧）。
  final ValueNotifier<bool> _dashboardVisible = ValueNotifier<bool>(true);

  /// 「查询」Tab 是否可见：注入给 [StatisticsAnalysisPage]。
  ///
  /// 与 [_dashboardVisible] 同理——榜单与记录列表只有这个 Tab 会读，用户在
  /// 评分页记分时不该顺手把整期记录再扫一遍。
  final ValueNotifier<bool> _queryVisible = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _pages = [
      // 点击「最近评分」时切到「查询」Tab：查询页本身是底部导航的 Tab
      // （Scaffold 无 AppBar / 返回按钮），不能再被 push 成整屏路由。
      DashboardPage(
        onOpenQueryTab: () => _switchTab(_queryTabIndex),
        visible: _dashboardVisible,
      ),
      const ScoreInputPage(),
      StatisticsAnalysisPage(visible: _queryVisible),
      const SettingsHubPage(),
    ];
    _pageController = PageController(initialPage: _currentIndex);

    // Disable maximize button since window size is fixed
    WindowService.applyFixedSize();

    // Listen to auth state changes to toggle prevent close
    _updatePreventClose();
    // 记下引用：dispose() 里不能再 context.read（那时元素已失活，读取祖先
    // 会抛 "Looking up a deactivated widget's ancestor is unsafe"）。主窗口
    // 平时不会 dispose，但测试与将来「重新挂载主页」都会走到。
    _auth = context.read<AuthProvider>();
    _auth.addListener(_onAuthStateChanged);
    // 起始停在「主页」，而「查询」Tab 这一帧还没被创建。先把可见性同步给
    // ScoreProvider：它默认认为查询页可见，不同步的话每次记分都会白跑一次
    // 整期记录扫描 + 两份榜单聚合。
    context.read<ScoreProvider>().setAnalysisVisible(
      _currentIndex == _queryTabIndex,
    );
    windowManager.addListener(this);

    // 状态栏同步面板里的「设置」：设置中心是底部导航的一个 Tab，
    // 不能被 push 成整屏，所以这里把「切 Tab」的回调寄存给按钮。
    SyncStatusButton.openSettings = () {
      if (mounted) _switchTab(_settingsTabIndex);
    };
  }

  void _onAuthStateChanged() {
    _updatePreventClose();
  }

  /// 关闭动作统一在 [onWindowClose] 里分流（锁定提示 / 收进托盘 / 真正退出），
  /// 因此这里始终拦截原生的关闭消息，由 Dart 决定走哪条路。
  void _updatePreventClose() {
    windowManager.setPreventClose(true);
  }

  @override
  void onWindowClose() {
    final auth = context.read<AuthProvider>();
    final personalization = context.read<PersonalizationProvider>();
    switch (pickWindowCloseAction(
      locked: !auth.isUnlocked,
      allowCloseWhenLocked: personalization.allowCloseWhenLocked,
      closeToTray: personalization.closeToTray,
    )) {
      case WindowCloseAction.blocked:
        // 锁定态下不允许关闭：只提示，窗口原样保留。
        _showLockMessage();
        return;
      case WindowCloseAction.hideToTray:
        // 收进托盘：窗口只是隐藏，程序继续在后台跑——桌面课表胶囊与悬浮球
        // 都保持显示；真正退出走托盘 / 悬浮球菜单里的「退出程序」。
        unawaited(AppShellService.hideMainWindow());
        unawaited(TrayService.showFirstCloseHint());
        return;
      case WindowCloseAction.quit:
        // 允许真正退出：主窗口退出前把桌面上的子窗口一起关掉，否则会留下一个
        // 再也收不到状态的「孤条 / 孤球」停在桌面上。
        unawaited(AppShellService.quitApplication());
        return;
    }
  }

  @override
  void onWindowMinimize() {
    final auth = context.read<AuthProvider>();
    final personalization = context.read<PersonalizationProvider>();
    if (!auth.isUnlocked && !personalization.allowMinimizeWhenLocked) {
      // Show lock message and restore window only if minimize is not allowed
      _showLockMessage();
      windowManager.show();
    }
    // If unlocked or minimize allowed when locked, allow minimize
  }

  void _showLockMessage() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.lock_outline, color: Colors.white),
            SizedBox(width: 12),
            Text('需要先解锁才能操作程序'),
          ],
        ),
        backgroundColor: Colors.red,
        duration: Duration(seconds: 3),
      ),
    );
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthStateChanged);
    _pageController.dispose();
    _dashboardVisible.dispose();
    _queryVisible.dispose();
    super.dispose();
  }

  void _switchTab(int newIndex) {
    if (newIndex == _currentIndex) return;
    final arrival = _pageController.animateToPage(
      newIndex,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
    // 离开哪一页就立刻把它标记为不可见：切换动画要跑 300ms，这期间用户可能
    // 正好在评分页点了记分，没必要让看不见的页面跟着查库。
    if (_currentIndex == 0) _dashboardVisible.value = false;
    if (_currentIndex == _queryTabIndex) _queryVisible.value = false;
    setState(() {
      _currentIndex = newIndex;
    });
    // 切回：等切换动画结束再放行刷新，别让查库和滑动动画抢帧。
    if (newIndex == 0 || newIndex == _queryTabIndex) {
      unawaited(
        arrival.then((_) {
          if (!mounted || _currentIndex != newIndex) return;
          if (newIndex == 0) {
            _dashboardVisible.value = true;
          } else {
            _queryVisible.value = true;
          }
        }),
      );
    }
  }

  Future<void> _showUnlockPage() async {
    // 把胶囊的实测矩形交给解锁浮层：模糊层要挖空它、卡片要贴着它挂。
    // 合并底部栏方案里胶囊在底部，写死「顶部 40 高」的挖空会落空。
    //
    // **必须是胶囊本身的矩形，不是 HomeBottomBar 组件的矩形**：那个组件
    // 在 Positioned(left:0, right:0) 里宽度撑满整窗，而它的胶囊被
    // inset=16 内缩着。拿组件矩形去算，卡片会被判定为「贴着胶囊」而实际
    // 直接压在胶囊上（实测卡片底边 759、胶囊顶边 760，重叠）。
    final box = _navBarKey.currentContext?.findRenderObject();
    Rect? barRect;
    if (box is RenderBox && box.hasSize) {
      final origin = box.localToGlobal(Offset.zero);
      final rect = origin & box.size;
      barRect = Rect.fromLTRB(
        rect.left + HomeBottomBar.inset,
        rect.bottom - HomeBottomBar.inset - HomeBottomBar.barHeight,
        rect.right - HomeBottomBar.inset,
        rect.bottom - HomeBottomBar.inset,
      );
    }
    await showUnlockOverlay(context, barRect: barRect);
  }
  void _showUsbKeyPage() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const UsbKeyPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final glassQuality = context.watch<PersonalizationProvider>().glassQuality;
    final currentCourse = auth.currentCourseName;
    // 只在「配好同步」之后才显示状态栏图标：没配时那里不该有个点了没反应的按钮。
    //
    // 用单例自己的状态，**不**走 context.select<SyncService>：SyncService 没有
    // 注册进 MultiProvider（它是单例服务，不是页面级状态），用 Provider 取会抛
    // ProviderNotFoundException 并炸掉整个主页。状态变化由状态栏内部的
    // ListenableBuilder 驱动，这里只需要读一次当前值。
    final syncConfigured = SyncService.instance.configured;

    // 如果未解锁且当前在设置tab，自动跳转到主页
    if (!auth.isUnlocked && _currentIndex >= 3) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _currentIndex >= 3) {
          _switchTab(0);
        }
      });
    }

    // 动态构建导航栏：未解锁时不显示设置tab。
    //
    // 竖向放在左侧（理由见 HomeNavRail 类注释）：窗口固定 1280×800，
    // 横向富余、竖向紧张；底部导航条既占掉 96px 高，又只在左边铺 480px 宽。
    final navItems = <HomeNavItem>[
      const HomeNavItem(
        icon: Icons.space_dashboard_outlined,
        selectedIcon: Icons.space_dashboard_rounded,
        label: '主页',
      ),
      const HomeNavItem(
        icon: Icons.add_circle_outline,
        selectedIcon: Icons.add_circle_rounded,
        label: '评分',
      ),
      const HomeNavItem(
        icon: Icons.bar_chart_outlined,
        selectedIcon: Icons.bar_chart_rounded,
        label: '查询',
      ),
      if (auth.isUnlocked)
        const HomeNavItem(
          icon: Icons.settings_outlined,
          selectedIcon: Icons.settings_rounded,
          label: '设置',
        ),
    ];

    // 确保 selectedIndex 在有效范围内
    final effectiveIndex = _currentIndex >= navItems.length
        ? 0
        : _currentIndex;

    if (_useMergedBottomBar) {
      // 左侧状态图标：**只有锁状态**（纯指示，不可点）+ 同步。
      //
      // 锁状态只在这里出现一次：它是「当前是什么状态」的指示，右侧那枚是
      // 「动作按钮」（解锁 / 上锁）。早先两边都画锁，用户指出「两边锁的图标
      // 重复了」——所以左边这枚改成不可点的状态指示，点解锁请用右侧。
      final leftActions = <Widget>[
        BarStatusIcon(
          icon: auth.isUnlocked ? Icons.lock_open_rounded : Icons.lock_rounded,
          color: auth.isUnlocked
              ? Colors.green.shade700
              : Colors.red.shade600,
          tooltip: auth.isUnlocked ? '已解锁' : '已锁定',
        ),
        if (syncConfigured)
          const Padding(
            padding: EdgeInsets.only(left: 2),
            child: SyncStatusButton(size: BarIconAction.extent),
          ),
      ];

      // 右侧操作图标：密钥 + 上锁。
      //
      // **锁状态只在左侧出现一次**（用户 2026-12-13 指出两边锁图标重复）：
      // 左侧那枚是「当前状态」的指示（红=已锁/绿=已解锁），右侧这枚是
      // 「动作」——已锁时是解锁、已解锁时是上锁。两边都叫「锁」看着像重复，
      // 所以右侧在未解锁时用**钥匙孔**图标（同一个「打开」的语义，形状不同），
      // 避免两枚锁并排。
      final rightActions = <Widget>[
        if (auth.isUnlocked)
          BarIconAction(
            icon: Icons.usb_rounded,
            color: Colors.indigo,
            tooltip: 'USB 密钥',
            onTap: _showUsbKeyPage,
          ),
        BarIconAction(
          icon: auth.isUnlocked
              ? Icons.power_settings_new_rounded
              : Icons.lock_open_rounded,
          color: auth.isUnlocked ? Colors.orange : Colors.red.shade600,
          tooltip: auth.isUnlocked ? '立即上锁' : '解锁',
          onTap: auth.isUnlocked ? () => auth.lock() : _showUnlockPage,
        ),
      ];

      return Scaffold(
        body: Stack(
          children: [
            // 内容铺满整屏，底部栏**浮在它上面**。
            //
            // 这一步是「玻璃」成立的前提：早先底部栏是 Column 的一个子项，
            // 它背后只有纯色页面——玻璃没有任何东西可折射，无论怎么调参数
            // 都只是一块白板。原生浮动栏（iOS 的 tab bar、工具条）都是压在
            // 滚动内容之上的，内容从它下面滑过才有那层通透感。
            //
            // 代价是内容底部会被栏盖住一截，所以给它补一个 railSpace 的
            // 下内边距——滚动到底时最后一行内容刚好停在栏上方。
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.only(
                  bottom: HomeBottomBar.railSpace,
                ),
                child: _buildPageContent(),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: HomeBottomBar(
                key: _navBarKey,
                items: navItems,
                selectedIndex: effectiveIndex,
                onSelected: _switchTab,
                quality: glassQuality,
                leftActions: leftActions,
                rightActions: rightActions,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: Column(
        children: [
          // Combined status bar — 胶囊样式
          HomeStatusBar(
            key: _navBarKey,
            isUnlocked: auth.isUnlocked,
            currentCourseName: currentCourse,
            onUnlock: _showUnlockPage,
            onShowUsbKey: _showUsbKeyPage,
            onLock: () => auth.lock(),
            // 未配置对象存储时状态栏不出现同步图标。
            showSyncButton: syncConfigured,
          ),
          // 左侧竖向导航 + 右侧内容（PageView 保留切换动画）。
          //
          // 用 Stack 而不是 Row：侧栏收起时只为内容让出固定 76pt，展开后的
          // 面板更宽，是**浮在内容之上**的（见 HomeNavRail 类注释）。Row 会把
          // 展开的宽度算进布局，页面跟着横移——那正是参考实现刻意避免的观感。
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.only(
                      left: HomeNavRail.railSpace,
                    ),
                    child: _buildPageContent(),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: HomeNavRail(
                    items: navItems,
                    selectedIndex: effectiveIndex,
                    onSelected: _switchTab,
                    quality: glassQuality,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPageContent() {
    return PageView(
      controller: _pageController,
      physics: const NeverScrollableScrollPhysics(),
      children: _pages,
    );
  }
}
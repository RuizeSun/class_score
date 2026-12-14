
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_repository.dart';
import '../../services/sync/sync_service.dart';
import '../../widgets/motion.dart';
import '../../widgets/sync_progress.dart';

/// 状态栏上的同步小按钮。
///
/// 设计取舍（按用户的「不点就是图标，点了才展开」）：
/// - 收起时只占一个图标，不占文字：状态栏本来就窄，再塞一行说明会把课程名挤掉。
/// - 图标形状就是状态的唯一表达：环状进度 = 正在同步且知道进度，旋转 = 同步中
///   但暂时不知道总量，感叹号 = 出错，灰色 = 已配好但没开，正常色 = 已开启。
/// - 展开面板用 OverlayPortal 挂在胶囊下方，而不是 showMenu：
///   菜单在点击外部时会立刻消失，这里用户可能想一边看进度一边记分。
///
/// 展开后的浮窗用液态玻璃（GlassContainer）：它和下拉菜单浮层属于同一档
/// 「真的压在内容之上」的界面，值得一层背景模糊。面板里只有进度条会逐帧
/// 刷新，其余文字只在状态变化时重建。
class SyncStatusButton extends StatefulWidget {
  const SyncStatusButton({super.key, this.size = 32});

  final double size;

  /// 面板里「设置」的跳转钩子：由 HomePage 在构建时接上
  /// （设置页是底部导航的一个 Tab，不能被 push 成整屏）。
  /// 不接也不影响其它功能，只是那一个按钮点不动。
  static void Function()? openSettings;

  @override
  State<SyncStatusButton> createState() => _SyncStatusButtonState();
}

class _SyncStatusButtonState extends State<SyncStatusButton>
    with TickerProviderStateMixin {
  final _controller = OverlayPortalController();
  final _link = LayerLink();
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  /// 浮窗展开/收起的过渡（淡入 + 从靠近按钮的那个角略微放大）。
  late final AnimationController _panelAnim = AnimationController(
    vsync: this,
    duration: AppMotion.medium,
    reverseDuration: AppMotion.fast,
  );
  late final CurvedAnimation _panelCurve = CurvedAnimation(
    parent: _panelAnim,
    curve: AppMotion.curve,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _panelScale = Tween<double>(
    begin: 0.92,
    end: 1,
  ).animate(_panelCurve);

  /// 浮窗是否应该处于展开状态（收起动画播放期间仍为 false，但 Overlay 还
  /// 挂着面板，等反向动画播完再真正摘掉）。
  bool _panelOpen = false;

  /// 上一次的「图标外观指纹」，用来避免无意义的重建。
  String _iconKey = '';

  SyncService get _service => SyncService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onChanged);
    _iconKey = _fingerprint();
    _syncSpin();
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    _spin.dispose();
    _panelCurve.dispose();
    _panelAnim.dispose();
    super.dispose();
  }

  /// 展开/收起浮窗。
  ///
  /// OverlayPortal 自身没有过渡：`show()` 立即挂上、`hide()` 立即摘掉，
  /// 之前点开就是硬生生出现。这里改成：展开先显示再播 forward；收起先播
  /// reverse，播完才 hide。中途反悔（收起动画还没结束又点开）只把 _panelOpen
  /// 改回 true，whenComplete 看到它已变 true 就不会误摘面板。
  void _setPanelOpen(bool open) {
    if (open == _panelOpen) return;
    _panelOpen = open;
    if (open) {
      _panelAnim.duration = AppMotion.resolve(context, AppMotion.medium);
      setState(() {
        if (!_controller.isShowing) _controller.show();
      });
      _panelAnim.forward();
    } else {
      _panelAnim.reverseDuration = AppMotion.resolve(context, AppMotion.fast);
      _panelAnim.reverse().whenComplete(() {
        if (!mounted || _panelOpen) return;
        setState(() {
          if (_controller.isShowing) _controller.hide();
        });
      });
    }
  }

  /// 图标只依赖这几件事：阶段、是否开启了同步、有没有已知进度。
  /// 同步中每报一次进度都会 notify（一次同步十几到几十次），若每次都重建，
  /// 状态栏会跟着一次 1.5 万条的首同步抖几十下。
  String _fingerprint() {
    final state = _service.state;
    final fraction = state.progress?.fraction;
    // 进度环要跟着百分比走，所以把「百分比取整」也算进指纹；取整等于
    // 把同一格内的多次上报折成一次重建（一次同步最多几十次，开销可忽略）。
    final percent = fraction == null ? -1 : (fraction * 100).round();
    return '${state.phase}|${_service.enabled}|$percent';
  }

  void _onChanged() {
    if (!mounted) return;
    final fingerprint = _fingerprint();
    if (fingerprint == _iconKey) return;
    _iconKey = fingerprint;
    setState(() {});
    _syncSpin();
  }

  /// 旋转动画只在「同步中但还没有百分比」时跑。
  ///
  /// 有了百分比之后图标换成进度环，那是静态绘制、不需要逐帧调度；
  /// 若让旋转控制器继续 repeat，等于白跑一个每帧重建的动画。
  void _syncSpin() {
    final state = _service.state;
    final busy = state.phase == SyncPhase.syncing &&
        state.progress?.fraction == null;
    if (busy) {
      if (!_spin.isAnimating) _spin.repeat();
    } else if (_spin.isAnimating) {
      _spin
        ..stop()
        ..value = 0;
    }
  }

  Color _iconColor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = _service.state;
    if (state.phase == SyncPhase.error) return scheme.error;
    if (state.phase == SyncPhase.needsAttention) return Colors.orange.shade700;
    if (!_service.enabled) {
      return scheme.onSurfaceVariant.withValues(alpha: 0.55);
    }
    return scheme.primary;
  }

  Widget _icon(BuildContext context) {
    final state = _service.state;
    final color = _iconColor(context);
    if (state.phase == SyncPhase.syncing) {
      final fraction = state.progress?.fraction;
      // 已知进度：图标外面套一圈细进度环。不点开面板也能看出「在往前走」
      // 还是「停在这一格」——这正是「分不清卡没卡」的核心诉求。
      if (fraction != null) {
        return SizedBox(
          width: 22,
          height: 22,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: CircularProgressIndicator(
                  value: fraction,
                  strokeWidth: 1.6,
                  color: color.withValues(alpha: 0.85),
                  backgroundColor: color.withValues(alpha: 0.16),
                ),
              ),
              Icon(Icons.cloud_upload_outlined, size: 12, color: color),
            ],
          ),
        );
      }
      return RotationTransition(
        turns: _spin,
        child: Icon(Icons.sync, size: 16, color: color),
      );
    }
    if (state.phase == SyncPhase.error) {
      return Icon(Icons.sync_problem, size: 16, color: color);
    }
    if (state.phase == SyncPhase.needsAttention) {
      return Icon(Icons.cloud_sync, size: 16, color: color);
    }
    if (!_service.enabled) {
      return Icon(Icons.cloud_off, size: 16, color: color);
    }
    return Icon(Icons.cloud_done, size: 16, color: color);
  }

  String _tooltip() {
    final state = _service.state;
    if (!_service.enabled) return '多端同步（未开启）· 点击查看';
    final progress = state.progress;
    if (progress == null) return '${state.summary} · 点击查看';
    return '${state.summary} · ${progress.percentLabel} · 点击查看';
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _controller,
        overlayChildBuilder: _buildPanel,
        child: Tooltip(
          message: _tooltip(),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              // 点图标只负责「展开面板」，不顺手触发一次同步。
              // 以前这里会连带发起同步：用户只是想看一眼状态，却在点开的
              // 瞬间把一次几十秒的首同步顶上来了（校园网下尤其明显）。
              // 要同步请用面板里的「立即同步」。
              //
              _setPanelOpen(!_panelOpen);
            },
            child: SizedBox(
              width: widget.size,
              height: double.infinity,
              child: Center(child: _icon(context)),
            ),
          ),
        ),
      ),
    );
  }

  /// 浮窗与按钮、窗口边缘的间距。
  static const double _panelGap = 8;
  static const double _edgeMargin = 8;

  /// 按按钮在窗口里的实际位置选择展开方向。
  ///
  /// 早先写死「锚在按钮右下、向右展开」，那在上方状态栏的右端是成立的；
  /// 底部合并栏把按钮挪到了窗口**左下角**之后，面板会向下方和左方越出
  /// 窗口——展开区域几乎完全落在可视区外，看起来就是「点了没反应」。
  ///
  /// 现在：竖直方向朝空间更大的一侧展开（底部栏默认向上），水平方向优先
  /// 让面板左缘对齐按钮左缘并钳在窗口内。偏移量用按钮实测矩形算，不依赖
  /// 按钮在哪个栏、哪个角落。
  Widget _buildPanel(BuildContext overlayContext) {
    var targetAnchor = Alignment.bottomRight;
    var followerAnchor = Alignment.topRight;
    var offset = const Offset(0, _panelGap);

    final target = context.findRenderObject();
    // 不能用 overlayContext.findRenderObject()：overlay child 的 Builder 还在
    // 构建中，此时 nearest render object 是尚未布局的 deferred box（size 为空），
    // 会静默退回旧的固定锚点。要取真正已布局的 Overlay 本体。
    final overlay = Overlay.maybeOf(overlayContext)?.context.findRenderObject();
    if (target is RenderBox &&
        target.hasSize &&
        overlay is RenderBox &&
        overlay.hasSize) {
      final origin = overlay.localToGlobal(Offset.zero);
      final rect = (target.localToGlobal(Offset.zero) & target.size).shift(
        -origin,
      );
      final screen = overlay.size;
      // 竖直方向朝空间更大的一侧展开：按钮在下半屏就向上翻。
      final above = rect.top > screen.height - rect.bottom;
      // 水平方向：按钮在窗口左半就左缘对齐，在右半就右缘对齐（保持旧状态栏
      // 右端的观感）；两种情况都钳在窗口内。
      final alignRight = rect.center.dx > screen.width / 2;
      final minLeft = _edgeMargin.toDouble();
      final maxLeft = math.max(
        minLeft,
        screen.width - _SyncPanel.width - _edgeMargin,
      );
      final double desiredLeft;
      final double anchorX;
      if (alignRight) {
        final minRight = _SyncPanel.width + _edgeMargin;
        final maxRight = math.max(minRight, screen.width - _edgeMargin);
        final desiredRight = rect.right.clamp(minRight, maxRight).toDouble();
        desiredLeft = desiredRight - _SyncPanel.width;
        anchorX = 1;
      } else {
        desiredLeft = rect.left.clamp(minLeft, maxLeft).toDouble();
        anchorX = -1;
      }

      targetAnchor = Alignment(anchorX, above ? -1 : 1);
      followerAnchor = Alignment(anchorX, above ? 1 : -1);
      final targetX = rect.left + (anchorX > 0 ? rect.width : 0);
      final followerX = anchorX > 0 ? _SyncPanel.width : 0;
      offset = Offset(
        desiredLeft - targetX + followerX,
        above ? -_panelGap : _panelGap,
      );
    }

    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: targetAnchor,
      followerAnchor: followerAnchor,
      offset: offset,
      // Overlay 给 overlay child 的是整屏紧约束：必须用 Align 让面板保持
      // 292 宽的自有尺寸，并把面板摆到与 followerAnchor 对应的那个角，
      // 锚点换算出来的偏移才落在面板本身上（直接放面板会被撑满整屏）。
      child: Align(
        alignment: followerAnchor,
        child: FadeTransition(
          key: const ValueKey<String>('sync-panel-fade'),
          opacity: _panelCurve,
          child: ScaleTransition(
            key: const ValueKey<String>('sync-panel-scale'),
            scale: _panelScale,
            // 从面板靠近按钮的那个角放大出来，视觉上像从按钮边上「长」出来。
            alignment: followerAnchor,
            child: IgnorePointer(
              // 收起动画播放期间面板还在画，但不再接收点击。
              ignoring: !_panelOpen,
              child: _SyncPanel(
                onClose: () => _setPanelOpen(false),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 展开后的液态玻璃浮窗：一行状态 + 进度条 + 几个动作。
class _SyncPanel extends StatefulWidget {
  const _SyncPanel({required this.onClose});

  /// 面板固定宽度（定位时需要用它算水平钳制）。
  static const double width = 292;

  final VoidCallback onClose;

  @override
  State<_SyncPanel> createState() => _SyncPanelState();
}

class _SyncPanelState extends State<_SyncPanel> {
  int _pending = 0;
  DateTime? _lastSyncAt;
  bool _wasSyncing = false;

  @override
  void initState() {
    super.initState();
    SyncService.instance.addListener(_onServiceChanged);
    _wasSyncing = SyncService.instance.state.phase == SyncPhase.syncing;
    _refreshPending();
  }

  @override
  void dispose() {
    SyncService.instance.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    // 面板只有二十来个部件、且只在展开时存在：整体重建几十次的开销远小于
    // 一次 SQL；但「待上传条数」是数据库查询，只在进出同步态时补一次。
    final syncing = SyncService.instance.state.phase == SyncPhase.syncing;
    final phaseChanged = syncing != _wasSyncing;
    _wasSyncing = syncing;
    setState(() {});
    if (phaseChanged && !syncing) _refreshPending();
  }

  Future<void> _refreshPending() async {
    if (!mounted) return;
    try {
      final count = await SyncRepository.instance.pendingCount();
      if (!mounted) return;
      setState(() {
        _pending = count;
        _lastSyncAt = SyncService.instance.state.lastSyncAt;
      });
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  String _timeLabel() {
    final at = _lastSyncAt ?? SyncService.instance.state.lastSyncAt;
    if (at == null) return '还没同步过';
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return '刚刚同步';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前同步';
    if (diff.inDays < 1) return '${diff.inHours} 小时前同步';
    return '${diff.inDays} 天前同步';
  }

  @override
  Widget build(BuildContext context) {
    final service = SyncService.instance;
    final state = service.state;
    final scheme = Theme.of(context).colorScheme;
    final syncing = state.phase == SyncPhase.syncing;
    final progress = state.progress;

    return Material(
      color: Colors.transparent,
      // 浮窗压在页面内容之上（少数真正值得付背景模糊的控件），用完整的
      // 液态玻璃层；玻璃档位由 GlassTheme 统一，低配一体机会自动降档。
      child: GlassContainer(
        width: _SyncPanel.width,
        useOwnLayer: true,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        shape: const LiquidRoundedSuperellipse(borderRadius: 18),
        settings: syncPanelGlassSettings,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  service.enabled ? Icons.cloud_done : Icons.cloud_off,
                  size: 14,
                  color: service.enabled
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  service.enabled ? '多端同步' : '多端同步（未开启）',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Icons.close,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              syncing && progress != null ? progress.label : state.summary,
              style: const TextStyle(fontSize: 12),
            ),
            // 进度条只在同步期间挂载：不在同步时既不占位，也不会有
            // （未知进度那种）每帧调度动画的开销。
            if (syncing && progress != null) ...[
              const SizedBox(height: 8),
              SyncProgressBar(progress: progress),
              const SizedBox(height: 4),
              Text(
                progress.fraction == null
                    ? '这一步无法预估剩余量，稍等就好'
                    : '${progress.percentLabel} · '
                          '${progress.done}/${progress.total}',
                style: TextStyle(
                  fontSize: 10.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (service.enabled && !syncing) ...[
              const SizedBox(height: 4),
              Text(
                _pending > 0
                    ? '${_timeLabel()} · 待上传 $_pending 条'
                    : _timeLabel(),
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (state.lastError != null) ...[
              const SizedBox(height: 6),
              Text(
                state.lastError!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: scheme.error),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                if (service.enabled)
                  _PanelAction(
                    icon: Icons.sync,
                    label: syncing ? '同步中' : '立即同步',
                    onTap: syncing ? null : () => service.syncNow(),
                  )
                else
                  _PanelAction(
                    icon: Icons.cloud_sync,
                    label: '开启同步',
                    onTap: () => service.enable(),
                  ),
                const SizedBox(width: 8),
                if (service.enabled)
                  _PanelAction(
                    icon: Icons.pause_circle_outline,
                    label: '暂停',
                    onTap: () => service.disable(),
                  ),
                const Spacer(),
                _PanelAction(
                  icon: Icons.tune,
                  label: '设置',
                  onTap: () {
                    widget.onClose();
                    SyncStatusButton.openSettings?.call();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 面板里的小动作按钮。
class _PanelAction extends StatelessWidget {
  const _PanelAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final color = enabled
        ? scheme.primary
        : scheme.onSurfaceVariant.withValues(alpha: 0.5);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

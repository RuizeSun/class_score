import 'package:flutter/material.dart';

import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_repository.dart';
import '../../services/sync/sync_service.dart';

/// 状态栏上的同步小按钮。
///
/// 设计取舍（按用户的「不点就是图标，点了才展开」）：
/// - 收起时只占一个图标，不占文字：状态栏本来就窄，再塞一行说明会把课程名挤掉。
/// - 图标形状就是状态的唯一表达：旋转 = 正在同步，感叹号 = 出错，
///   灰色 = 已配好但没开，正常色 = 已开启。
/// - 展开面板用 OverlayPortal 挂在胶囊下方，而不是 showMenu：
///   菜单在点击外部时会立刻消失，这里用户可能想一边看进度一边记分。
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
    with SingleTickerProviderStateMixin {
  final _controller = OverlayPortalController();
  final _link = LayerLink();
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  SyncService get _service => SyncService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onChanged);
    _syncSpin(_service.state.phase);
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    _spin.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _syncSpin(_service.state.phase);
  }

  void _syncSpin(SyncPhase phase) {
    if (phase == SyncPhase.syncing) {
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
    if (!_service.enabled) return '多端同步（未开启）· 点击查看';
    return '@@_service.state.summary · 点击查看';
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
              if (_service.enabled) _service.syncNow();
              setState(() {
                if (_controller.isShowing) {
                  _controller.hide();
                } else {
                  _controller.show();
                }
              });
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

  Widget _buildPanel(BuildContext context) {
    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: Alignment.bottomRight,
      followerAnchor: Alignment.topRight,
      offset: const Offset(0, 8),
      child: Align(
        alignment: Alignment.topRight,
        child: _SyncPanel(
          onClose: () {
            if (_controller.isShowing) _controller.hide();
          },
        ),
      ),
    );
  }
}
/// 展开后的详情面板：一行状态 + 几个动作。
class _SyncPanel extends StatefulWidget {
  const _SyncPanel({required this.onClose});

  final VoidCallback onClose;

  @override
  State<_SyncPanel> createState() => _SyncPanelState();
}

class _SyncPanelState extends State<_SyncPanel> {
  int _pending = 0;
  DateTime? _lastSyncAt;

  @override
  void initState() {
    super.initState();
    SyncService.instance.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    SyncService.instance.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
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
    final at = _lastSyncAt;
    if (at == null) return '还没同步过';
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return '刚刚同步';
    if (diff.inHours < 1) return '@@{diff.inMinutes} 分钟前同步';
    if (diff.inDays < 1) return '@@{diff.inHours} 小时前同步';
    return '@@{diff.inDays} 天前同步';
  }

  @override
  Widget build(BuildContext context) {
    final service = SyncService.instance;
    final state = service.state;
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: Colors.transparent,
      child: Container(
        width: 288,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: scheme.surface.withValues(alpha: 0.98),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.16),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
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
            Text(state.summary, style: const TextStyle(fontSize: 12)),
            if (service.enabled) ...[
              const SizedBox(height: 4),
              Text(
                _pending > 0
                    ? '@@{_timeLabel()} · 待上传 @@_pending 条'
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
                    label: state.phase == SyncPhase.syncing ? '同步中' : '立即同步',
                    onTap: state.phase == SyncPhase.syncing
                        ? null
                        : () => service.syncNow(),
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

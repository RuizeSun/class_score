// 液态玻璃性能基线（P0）自动场景驱动。
//
// 只在 `--dart-define=GLASS_PERF_PROBE=true` 的 profile 构建里运行：由 [AppEntry]
// 在主界面淡入结束后调用，自动走一遍固定场景序列，并在场景边界调用
// [GlassPerfProbe.mark] 打标记，最后退出进程。
//
// 为什么不用外部桌面自动化：CUA 对新建应用的访问审批未通过。这里改用
// 应用内合成的指针事件（与 flutter_test 的 TestGesture 同一路径：
// `WidgetsBinding.handlePointerEvent`）驱动真实的点击 / 拖动 / 滚动逻辑，
// 仍然走完整的 hit-test、手势识别、setState、布局、着色与合成。
//
// 场景序列（标记名 → 内容）：
//   idle_locked_home     锁定态主页静置
//   unlock_overlay_idle  点开解锁浮层后静置
//   idle_home_unlocked   解锁后的主页静置
//   score_idle / score_scroll        评分页静置 / 垂直滚动
//   query_idle / query_scroll        查询页静置 / 垂直滚动
//   settings_idle / settings_scroll  设置页静置 / 垂直滚动
//   drag_bar             底栏胶囊上从「主页」拖到「查询」再松手
//   idle_after_drag      拖动结束后的静置
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import 'glass_perf_probe.dart';

/// 演示库里的临时解锁码（仅存在于 build 输出目录的隔离数据库）。
const String _demoPin = '000000';

/// 底栏尺寸常量：与 [HomeBottomBar] 保持一致（inset 16 / barHeight 56 /
/// itemWidth 76）。这里不直接 import 页面文件，避免把 UI 层依赖带进探针。
const double _barInset = 16;
const double _barHeight = 56;
const double _itemWidth = 76;

class GlassPerfAutopilot {
  GlassPerfAutopilot._();

  static bool _started = false;
  static int _pointer = 500;

  static Future<void> runIfEnabled(BuildContext context) async {
    if (!kGlassPerfProbeEnabled || _started) return;
    _started = true;
    // 兜底：无论场景序列是否走完，120 秒后强制退出，避免留下测试进程。
    Timer(const Duration(seconds: 120), () => exit(0));
    // 只在这里读一次 Provider；之后不再碰 context（有 await，避免
    // use_build_context_synchronously）。
    final auth = context.read<AuthProvider>();
    try {
      await _run(auth);
    } catch (error, stack) {
      debugPrint('[GlassPerfAutopilot] failed: $error\n$stack');
    } finally {
      GlassPerfProbe.mark('autopilot_finished');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      exit(0);
    }
  }

  static Future<void> _run(AuthProvider auth) async {
    // 等首帧后的 shader 预热与过渡彻底安定。
    await _wait(const Duration(milliseconds: 2500));

    GlassPerfProbe.mark('idle_locked_home');
    await _wait(const Duration(milliseconds: 3000));

    // 1. 点开解锁浮层（底栏最右侧的锁按钮），测整窗 BackdropFilter 浮层。
    await _tap(Offset(_viewW - 24, _viewH - 44));
    await _wait(const Duration(milliseconds: 800));
    GlassPerfProbe.mark('unlock_overlay_idle');
    await _wait(const Duration(milliseconds: 2500));

    // 2. 关掉浮层，再程序化解锁，进入 4 个 Tab 的主页。
    _findNavigator()?.maybePop(false);
    await _wait(const Duration(milliseconds: 600));
    final unlocked = await auth.unlock(_demoPin);
    debugPrint('[GlassPerfAutopilot] unlock=$unlocked');
    await _wait(const Duration(milliseconds: 1800));
    GlassPerfProbe.mark('idle_home_unlocked');
    await _wait(const Duration(milliseconds: 3000));

    // 3. 评分页：点击底栏第 2 项（下标 1）→ 静置 → 垂直滚动。
    await _tap(_tabCenter(1));
    await _wait(const Duration(milliseconds: 1300));
    GlassPerfProbe.mark('score_idle');
    await _wait(const Duration(milliseconds: 2000));
    GlassPerfProbe.mark('score_scroll');
    await _scrollVertical();
    GlassPerfProbe.mark('score_scroll_end');
    await _wait(const Duration(milliseconds: 400));

    // 4. 查询页：底栏第 3 项（下标 2）。
    await _tap(_tabCenter(2));
    await _wait(const Duration(milliseconds: 1400));
    GlassPerfProbe.mark('query_idle');
    await _wait(const Duration(milliseconds: 2000));
    GlassPerfProbe.mark('query_scroll');
    await _scrollVertical();
    GlassPerfProbe.mark('query_scroll_end');
    await _wait(const Duration(milliseconds: 400));

    // 5. 设置页：底栏第 4 项（下标 3）。
    await _tap(_tabCenter(3));
    await _wait(const Duration(milliseconds: 1400));
    GlassPerfProbe.mark('settings_idle');
    await _wait(const Duration(milliseconds: 2000));
    GlassPerfProbe.mark('settings_scroll');
    await _scrollVertical();
    GlassPerfProbe.mark('settings_scroll_end');
    await _wait(const Duration(milliseconds: 400));

    // 6. 回主页，再在底栏胶囊上做一次真实拖动：主页 → 查询，松手。
    await _tap(_tabCenter(0));
    await _wait(const Duration(milliseconds: 1300));
    GlassPerfProbe.mark('drag_bar');
    await _drag(_tabCenter(0), _tabCenter(2), const Duration(milliseconds: 1200));
    GlassPerfProbe.mark('drag_bar_end');
    await _wait(const Duration(milliseconds: 1400));
    GlassPerfProbe.mark('idle_after_drag');
    await _wait(const Duration(milliseconds: 3000));
  }

  // ── 视图与坐标 ──────────────────────────────────────────────────────────

  static double get _viewW => _viewSize.width;
  static double get _viewH => _viewSize.height;

  static Size get _viewSize {
    final view = WidgetsBinding.instance.renderViews.first;
    return view.size;
  }

  /// 底栏第 [index] 项的中心（解锁后共 4 项，整条轨道水平居中）。
  static Offset _tabCenter(int index) {
    const count = 4;
    final startX = (_viewW - count * _itemWidth) / 2;
    return Offset(startX + _itemWidth * (index + 0.5), _viewH - _barInset - _barHeight / 2);
  }

  // ── 合成指针 ────────────────────────────────────────────────────────────

  static int _nextPointer() => ++_pointer;

  static Future<void> _tap(Offset position) async {
    final binding = WidgetsBinding.instance;
    final id = _nextPointer();
    binding.handlePointerEvent(
      PointerDownEvent(
        pointer: id,
        position: position,
        kind: PointerDeviceKind.touch,
      ),
    );
    await _wait(const Duration(milliseconds: 70));
    binding.handlePointerEvent(
      PointerUpEvent(
        pointer: id,
        position: position,
        kind: PointerDeviceKind.touch,
      ),
    );
  }

  static Future<void> _drag(
    Offset from,
    Offset to,
    Duration duration, {
    int steps = 75,
  }) async {
    final binding = WidgetsBinding.instance;
    final id = _nextPointer();
    var previous = from;
    binding.handlePointerEvent(
      PointerDownEvent(
        pointer: id,
        position: from,
        kind: PointerDeviceKind.touch,
      ),
    );
    await _wait(const Duration(milliseconds: 70));
    for (var i = 1; i <= steps; i++) {
      final current = Offset.lerp(from, to, i / steps)!;
      binding.handlePointerEvent(
        PointerMoveEvent(
          pointer: id,
          position: current,
          delta: current - previous,
          kind: PointerDeviceKind.touch,
          buttons: kPrimaryButton,
        ),
      );
      previous = current;
      await _wait(
        Duration(microseconds: duration.inMicroseconds ~/ steps),
      );
    }
    await _wait(const Duration(milliseconds: 70));
    binding.handlePointerEvent(
      PointerUpEvent(
        pointer: id,
        position: to,
        kind: PointerDeviceKind.touch,
      ),
    );
  }

  // ── 滚动 ────────────────────────────────────────────────────────────────

  /// 找到当前页面上 maxScrollExtent 最大的垂直 Scrollable，逐帧 jumpTo 模拟
  /// 匀速滚动（约 900 逻辑像素/秒，持续 3 秒）。
  static Future<void> _scrollVertical() async {
    final position = _findMainVerticalScroll();
    if (position == null) {
      debugPrint('[GlassPerfAutopilot] no vertical scrollable found');
      return;
    }
    final maxExtent = position.maxScrollExtent;
    if (maxExtent <= 0) return;
    // 若已在底部附近，先回到顶部再滚。
    if (maxExtent - position.pixels < 100) position.jumpTo(0);
    final start = position.pixels;
    const duration = Duration(milliseconds: 3000);
    final distance = math.min(maxExtent - start, 900 * 3.0);
    if (distance <= 1) return;
    final completer = Completer<void>();
    late Ticker ticker;
    ticker = Ticker((elapsed) {
      final t = (elapsed.inMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0);
      final target = (start + distance * t).clamp(0.0, maxExtent);
      if (target != position.pixels) position.jumpTo(target);
      if (t >= 1) {
        ticker.stop();
        ticker.dispose();
        if (!completer.isCompleted) completer.complete();
      }
    });
    ticker.start();
    await completer.future;
  }

  static ScrollPosition? _findMainVerticalScroll() {
    ScrollPosition? best;
    void visit(Element element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final position = (element.state as ScrollableState).position;
        if (position.axis == Axis.vertical &&
            position.hasContentDimensions &&
            position.hasViewportDimension &&
            position.maxScrollExtent > 0 &&
            (best == null || position.maxScrollExtent > best!.maxScrollExtent)) {
          best = position;
        }
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return best;
  }

  // ── 路由与计时 ──────────────────────────────────────────────────────────

  static NavigatorState? _findNavigator() {
    NavigatorState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is NavigatorState) {
        found = element.state as NavigatorState;
        return;
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  static Future<void> _wait(Duration duration) => Future<void>.delayed(duration);
}

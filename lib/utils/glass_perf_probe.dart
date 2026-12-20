// 液态玻璃性能基线探针（P0）。
//
// 只在显式传入 `--dart-define=GLASS_PERF_PROBE=true` 的 profile 构建里启用：
// [kGlassPerfProbeEnabled] 是编译期常量，默认 false 时整段代码（包括计时器与
// 文件写入）会被编译器裁掉，正式包零开销、零输出。
//
// 采集两路数据，按行写进 exe 同级 `data/glass_perf_<时间戳>.csv`：
//
// 1. `frame` 行：每帧一条，来自 [SchedulerBinding.addTimingsCallback] 的
//    [FrameTiming]——UI 线程 build 耗时、raster 线程耗时、整帧跨度与 vsync
//    开销。超预算帧（> 16.7ms）出现在 UI 还是 raster 一眼可辨。
// 2. `layer` 行：每 250ms 一次，遍历当前 Layer 树统计各类层数量——重点是
//    [BackdropFilterLayer]（每出现一个，合成器就要为它拷贝/模糊一次画面）。
//
// 行格式（CSV，首字段为行类型）：
//   frame,ts_ms,frame_index,build_us,raster_us,total_us,vsync_us
//   layer,ts_ms,total,backdrop,picture,offset,width,height,dpr
// 其中 ts_ms 为相对探针启动的毫秒数。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show Element, WidgetsBinding;
import 'package:liquid_glass_widgets/widgets/shared/adaptive_glass.dart';
import 'package:liquid_glass_widgets/widgets/shared/lightweight_liquid_glass.dart';

/// 编译期开关：`--dart-define=GLASS_PERF_PROBE=true` 时为 true。
const bool kGlassPerfProbeEnabled = bool.fromEnvironment('GLASS_PERF_PROBE');

/// 探针入口。[main] 在确认不是桌面浮窗引擎之后调用一次即可。
class GlassPerfProbe {
  GlassPerfProbe._();

  static bool _started = false;
  static RandomAccessFile? _raf;
  static final List<String> _buffer = <String>[];
  static int _frameIndex = 0;
  static late int _startEpochMs;

  /// 若编译期开关打开且不是 release，则开始采样；重复调用无效。
  static void startIfEnabled() {
    if (!kGlassPerfProbeEnabled || kReleaseMode || _started) return;
    _started = true;
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final dataDir = Directory(
        '$exeDir${Platform.pathSeparator}data',
      );
      if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[^0-9]'), '')
          .substring(0, 14);
      final file = File(
        '${dataDir.path}${Platform.pathSeparator}glass_perf_$stamp.csv',
      );
      _startEpochMs = DateTime.now().millisecondsSinceEpoch;
      // 同步写：每 250ms 一次（或场景 mark 时），每次只有几 KB；比 IOSink
      // 的异步缓冲可靠，profile 下也能确保进程退出前数据已落盘。
      _raf = file.openSync(mode: FileMode.writeOnly);
      _buffer.add(
        // 日志头只留时间基准：不写 pid / exe 路径，归档日志里不含本机路径信息。
        '#glass_perf_probe v1 start=${DateTime.now().toIso8601String()} '
        'start_ms=$_startEpochMs',
      );
      _flush(sampleLayers: false);
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
      Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _flush(sampleLayers: true),
      );
      debugPrint('[GlassPerfProbe] logging to ${file.path}');
    } catch (error) {
      debugPrint('[GlassPerfProbe] failed to start: $error');
      _raf = null;
    }
  }

  static int get _nowMs =>
      DateTime.now().millisecondsSinceEpoch - _startEpochMs;

  /// 写入一条场景标记行 `mark,<ts_ms>,<name>` 并立即落盘。
  ///
  /// 场景窗口 = 某个 mark 到下一个 mark 之间；分析脚本按此切分。
  static void mark(String name) {
    if (!_started || _raf == null) return;
    _buffer.add('mark,$_nowMs,$name');
    _flush(sampleLayers: false);
  }

  static void _onFrameTimings(List<FrameTiming> timings) {
    final now = _nowMs;
    for (final t in timings) {
      _frameIndex++;
      _buffer.add(
        'frame,$now,$_frameIndex,'
        '${t.buildDuration.inMicroseconds},'
        '${t.rasterDuration.inMicroseconds},'
        '${t.totalSpan.inMicroseconds},'
        '${t.vsyncOverhead.inMicroseconds}',
      );
    }
  }

  static void _flush({required bool sampleLayers}) {
    final raf = _raf;
    if (raf == null) return;
    if (sampleLayers) _sampleLayers();
    if (_buffer.isEmpty) return;
    final chunk = '${_buffer.join('\n')}\n';
    _buffer.clear();
    try {
      raf.writeStringSync(chunk);
      raf.flushSync();
    } catch (_) {
      // 写盘失败不打断采样；下一拍再试。
    }
  }

  static void _sampleLayers() {
    try {
      final views = RendererBinding.instance.renderViews;
      if (views.isEmpty) return;
      final view = views.first;
      // ignore: invalid_use_of_protected_member
      final ContainerLayer? root = view.layer;
      if (root == null) return;
      final stats = _LayerStats();
      _walk(root, stats);
      final size = view.size;
      final uiViews = ui.PlatformDispatcher.instance.views;
      final dpr = uiViews.isEmpty ? 0.0 : uiViews.first.devicePixelRatio;
      _buffer.add(
        'layer,$_nowMs,${stats.total},${stats.backdrop},${stats.picture},'
        '${stats.offset},${size.width.toStringAsFixed(1)},'
        '${size.height.toStringAsFixed(1)},$dpr',
      );
      // 每个 BackdropFilterLayer 的滤镜参数直方图（用于定位是哪种 blur 在产生层）。
      for (final entry in stats.filters.entries) {
        _buffer.add(
          'bfl,$_nowMs,${entry.value},${entry.key.replaceAll(',', ';')}',
        );
      }
      _sampleGlassWidgets();
    } catch (_) {
      // 采样失败不影响帧数据；下一拍再试。
    }
  }

  static void _walk(Layer? layer, _LayerStats stats) {
    var current = layer;
    while (current != null) {
      stats.total++;
      if (current is BackdropFilterLayer) {
        stats.backdrop++;
        final key = current.filter.toString();
        stats.filters[key] = (stats.filters[key] ?? 0) + 1;
      } else if (current is PictureLayer) {
        stats.picture++;
      } else if (current is OffsetLayer) {
        stats.offset++;
      }
      if (current is ContainerLayer) {
        _walk(current.firstChild, stats);
      }
      current = current.nextSibling;
    }
  }

  /// 统计 Element 树里玻璃控件实例的 blur 分布，和 layer 数对照定位来源。
  /// 行格式：wgt,ts,lwTotal,lwBlurPositive,adaptiveTotal,adaptiveBlurPositive,hist
  /// hist 形如 `b8x1;b5x3`（b=LightweightLiquidGlass，a=AdaptiveGlass，-1=继承层设置）。
  static void _sampleGlassWidgets() {
    try {
      var lwTotal = 0;
      var lwBlurPositive = 0;
      var adaptiveTotal = 0;
      var adaptiveBlurPositive = 0;
      final hist = <String, int>{};
      void count(Element element) {
        final w = element.widget;
        if (w is LightweightLiquidGlass) {
          lwTotal++;
          final blur = w.settings?.blur ?? -1;
          if (blur > 0) lwBlurPositive++;
          final key = blur < 0 ? 'inherit' : 'b${blur.round()}';
          hist[key] = (hist[key] ?? 0) + 1;
        } else if (w is AdaptiveGlass) {
          adaptiveTotal++;
          final blur = w.settings.blur;
          if (blur > 0) adaptiveBlurPositive++;
          final key = 'a${blur.round()}';
          hist[key] = (hist[key] ?? 0) + 1;
        }
        element.visitChildren(count);
      }

      final root = WidgetsBinding.instance.rootElement;
      if (root != null) count(root);
      final histText = hist.entries.map((e) => '${e.key}x${e.value}').join(';');
      _buffer.add(
        'wgt,$_nowMs,$lwTotal,$lwBlurPositive,$adaptiveTotal,'
        '$adaptiveBlurPositive,$histText',
      );
    } catch (_) {
      // 统计失败不影响其它采样。
    }
  }
}

class _LayerStats {
  int total = 0;
  int backdrop = 0;
  int picture = 0;
  int offset = 0;
  final Map<String, int> filters = <String, int>{};
}

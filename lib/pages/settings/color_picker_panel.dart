import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/glass_buttons.dart';
import 'settings_glass.dart';

/// 打开「调色盘」：在液态玻璃面板里拖动色相条与饱和度/明度方块选择任意主题色。
///
/// 返回 null 表示取消；返回的颜色永远是不透明的（alpha = 1）。
Future<Color?> showSeedColorPicker(
  BuildContext context, {
  required Color initial,
}) {
  return showGlassPanel<Color>(
    context,
    maxWidth: 380,
    maxHeight: 560,
    builder: (panelContext) => _SeedColorPickerPanel(initial: initial),
  );
}

class _SeedColorPickerPanel extends StatefulWidget {
  const _SeedColorPickerPanel({required this.initial});

  final Color initial;

  @override
  State<_SeedColorPickerPanel> createState() => _SeedColorPickerPanelState();
}

class _SeedColorPickerPanelState extends State<_SeedColorPickerPanel> {
  late HSVColor _hsv;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initial.withValues(alpha: 1));
  }

  Color get _color => _hsv.toColor();

  String get _hex =>
      '#${(_color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  void _setHue(double hue) {
    setState(() => _hsv = _hsv.withHue(hue.clamp(0, 360)));
  }

  void _setSaturationValue(double saturation, double value) {
    setState(
      () => _hsv = _hsv
          .withSaturation(saturation.clamp(0, 1))
          .withValue(value.clamp(0, 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
          child: Row(
            children: [
              Text(
                '自定义主题色',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              Text(
                _hex,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ---- 饱和度 / 明度方块 ----
              SizedBox(
                height: 168,
                width: double.infinity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = Size(
                        constraints.maxWidth,
                        constraints.maxHeight,
                      );
                      void pick(Offset local) {
                        final s = (local.dx / size.width).clamp(0.0, 1.0);
                        final v = 1 - (local.dy / size.height).clamp(0.0, 1.0);
                        _setSaturationValue(s, v);
                      }

                      return GestureDetector(
                        key: const ValueKey('seed-picker-sv'),
                        behavior: HitTestBehavior.opaque,
                        onPanDown: (d) => pick(d.localPosition),
                        onPanUpdate: (d) => pick(d.localPosition),
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _SaturationValuePainter(
                                  hue: _hsv.hue,
                                ),
                              ),
                            ),
                            Positioned(
                              left: _hsv.saturation * size.width - 10,
                              top: (1 - _hsv.value) * size.height - 10,
                              child: IgnorePointer(
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _color,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2.5,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x55000000),
                                        blurRadius: 4,
                                        offset: Offset(0, 1),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // ---- 色相条 ----
              SizedBox(
                height: 26,
                width: double.infinity,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    void pick(Offset local) {
                      _setHue((local.dx / width).clamp(0.0, 1.0) * 360);
                    }

                    return GestureDetector(
                      key: const ValueKey('seed-picker-hue'),
                     behavior: HitTestBehavior.opaque,
                     onPanDown: (d) => pick(d.localPosition),
                      onPanUpdate: (d) => pick(d.localPosition),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned(
                            left: 0,
                            right: 0,
                            top: 7,
                            bottom: 7,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: const CustomPaint(
                                painter: _HueBarPainter(),
                              ),
                            ),
                          ),
                          Positioned(
                            left: _hsv.hue / 360 * width - 9,
                            top: 3,
                            child: IgnorePointer(
                              child: Container(
                                width: 18,
                                height: 20,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  color: Colors.white,
                                  border: Border.all(
                                    color: Color(0x33000000),
                                    width: 1,
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x40000000),
                                      blurRadius: 4,
                                      offset: Offset(0, 1),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '拖动方块调整饱和度与明度，拖动色相条切换颜色',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withValues(alpha: 0.55),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              GlassOnSolid(
                child: GlassActionButton(
                  onPressed: () =>
                      Navigator.of(context, rootNavigator: true).pop(),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 8),
              GlassOnSolid(
                child: GlassActionButton(
                  variant: GlassActionVariant.prominent,
                  onPressed: () => Navigator.of(
                    context,
                    rootNavigator: true,
                  ).pop(_color),
                  child: const Text('使用此颜色'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 横向：白 → 纯色相；纵向：透明 → 黑，叠出「饱和度 × 明度」的选色方块。
class _SaturationValuePainter extends CustomPainter {
  const _SaturationValuePainter({required this.hue});

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final pure = HSVColor.fromAHSV(1, hue, 1, 1).toColor();
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Colors.white, pure],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_SaturationValuePainter oldDelegate) =>
      oldDelegate.hue != hue;
}

/// 0°~360° 的色相渐变条。
class _HueBarPainter extends CustomPainter {
  const _HueBarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final colors = [
      for (var i = 0; i <= 6; i++)
        HSVColor.fromAHSV(1, math.min(i * 60.0, 359.999), 1, 1).toColor(),
    ];
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: colors,
          stops: const [0, 1 / 6, 2 / 6, 3 / 6, 4 / 6, 5 / 6, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_HueBarPainter oldDelegate) => false;
}

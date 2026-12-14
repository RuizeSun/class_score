// 液态玻璃按钮按压动画不抖动的回归守卫（2026-12-14）。
//
// 本地修补版 liquid_glass_widgets 把 GlassButton 原生尺寸按压路径的
// 按下/松手弹簧从 bouncy（欠阻尼）换成了临界阻尼：放大仍是固定的 17pt，
// 但松手后不再缩到静止尺寸以下、也不再二次回弹。
// 这里直接对真实 PinPad 圆键逐帧取 RawLiquidStretch 的值做断言，
// 防止以后升级依赖或改回本地覆盖时把过冲带回来。
import 'package:class_score/widgets/pin_pad.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/src/engine/stretch.dart';

typedef _Frame = ({double growth, double stretch});

/// 按住 64ms（典型快速点击）后松手，记录松手后 900ms 的逐帧状态。
Future<List<_Frame>> _tapAndSample(WidgetTester tester, {bool drag = false}) async {
  var pin = '';
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => PinPad(
            currentPin: pin,
            onPinChanged: (v) => setState(() => pin = v),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  final label = find.text('5');
  final stretchFinder = find.ancestor(
    of: label,
    matching: find.byType(RawLiquidStretch),
  );
  RenderRawLiquidStretch render() =>
      tester.renderObject<RenderRawLiquidStretch>(stretchFinder);
  _Frame frame() => (
    growth: render().pressGrowthPixels,
    stretch: render().stretchPixels.dx,
  );

  final gesture = await tester.startGesture(tester.getCenter(label));
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(const Duration(milliseconds: 48));
  if (drag) {
    // 越过 3px 拖动死区，触发 anchor stretch（现实点击时手会轻轻漂移）。
    await gesture.moveBy(const Offset(4, 0));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }
  final pressed = frame();
  expect(pressed.growth, greaterThan(1), reason: '按下时应仍在放大（17pt 原生放大量）');
  if (drag) {
    expect(pressed.stretch, greaterThan(0), reason: '移动超过死区后应产生拉伸');
  }

  await gesture.up();
  final frames = <_Frame>[];
  for (var i = 0; i < 90; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    frames.add(frame());
  }
  return frames;
}

void _expectNoRebound(List<_Frame> frames, String what) {
  // 松手时保留着向上速度，临界阻尼下会再往前一点才达到峰值；那不算回弹。
  // 真正的判据是：全过程中从不小于 0（不缩到静止尺寸以下），
  // 且一旦落回 0 附近，就不会再涨起来。
  final minValue = frames.map((f) => f.growth).reduce((a, b) => a < b ? a : b);
  expect(minValue, greaterThanOrEqualTo(-0.0001), reason: '$what：松手后不得反向过冲（原库为 -2.17pt）');

  var peakReached = false;
  var peak = double.negativeInfinity;
  for (final f in frames) {
    if (f.growth >= peak) {
      peak = f.growth;
      if (peakReached) {
        fail('$what：到达峰值后再次回弹（${f.growth.toStringAsFixed(3)}pt）');
      }
    } else {
      peakReached = true;
    }
    if (peakReached) {
      expect(f.growth, lessThanOrEqualTo(peak + 0.0001), reason: '$what：峰值后应单调回落');
    }
  }
  expect(frames.last.growth.abs(), lessThan(0.01), reason: '$what：900ms 内应完全静止');
  expect(peak, lessThanOrEqualTo(17.5), reason: '$what：峰值的微小过冲不应超过按压期间的幅度');
}

void main() {
  testWidgets('PinPad 快速点击：松手后不缩过头、不二次回弹', (tester) async {
    final frames = await _tapAndSample(tester);
    _expectNoRebound(frames, '快速点击');
  });

  testWidgets('PinPad 按下时轻微拖动：拉伸与放大都临界阻尼回落', (tester) async {
    final frames = await _tapAndSample(tester, drag: true);
    _expectNoRebound(frames, '轻微拖动');
    final minStretch = frames.map((f) => f.stretch).reduce((a, b) => a < b ? a : b);
    expect(minStretch, greaterThanOrEqualTo(-0.0001), reason: '拉伸量不得反向穿过 0（原库会弹过头）');
    var prevStretch = frames.first.stretch;
    // 越过峰值后允许单调回落；峰值前因保留速度可短暂上升。
    var stretchPeakReached = false;
    for (final f in frames) {
      if (f.stretch > prevStretch + 0.0001) {
        if (stretchPeakReached) fail('拉伸量在回落途中再次上涨（${f.stretch}）');
      } else {
        stretchPeakReached = true;
      }
      prevStretch = f.stretch;
    }
  });
}
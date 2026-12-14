// 「关闭」× 图标必须几何居中（2026-12-14）。
//
// 背景：GlassIconAction 里原来用 Icons.close 字形，真实 Windows 窗口里
// 落墨中心比圆钮中心偏左约 2px。GlassCloseIcon 改为两条对称线段画在
// 尺寸盒正中心，这里直接渲染像素验证落墨质心与盒子中心重合。
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('GlassCloseIcon 落墨质心在盒子正中心', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: key,
              child: Container(
                width: 40,
                height: 40,
                color: Colors.white,
                alignment: Alignment.center,
                child: const IconTheme(
                  data: IconThemeData(color: Colors.black, size: 20),
                  child: GlassCloseIcon(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    late ByteData data;
    late int width;
    late int height;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 4);
      width = image.width;
      height = image.height;
      data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    });

    var total = 0.0;
    var sumX = 0.0;
    var sumY = 0.0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final offset = (y * width + x) * 4;
        final luminance =
            (data.getUint8(offset) +
                    data.getUint8(offset + 1) +
                    data.getUint8(offset + 2)) /
                3;
        if (luminance < 250) {
          final weight = 255 - luminance;
          total += weight;
          sumX += x * weight;
          sumY += y * weight;
        }
      }
    }
    expect(total, greaterThan(0), reason: '应确实画出了 X');
    final centerX = (width - 1) / 2;
    final centerY = (height - 1) / 2;
    expect((sumX / total - centerX).abs(), lessThan(0.25), reason: 'X 横向应居中');
    expect((sumY / total - centerY).abs(), lessThan(0.25), reason: 'X 纵向应居中');
  });
}
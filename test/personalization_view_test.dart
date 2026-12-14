import 'package:class_score/pages/settings/personalization_view.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _RecordingPersonalization extends PersonalizationProvider {
  Color? picked;

  @override
  Future<void> setSeedColor(Color color) async {
    picked = color;
    // 不落库：widget 测试里不碰真实数据库。
  }
}

Widget _host(PersonalizationProvider provider) {
  return ChangeNotifierProvider<PersonalizationProvider>.value(
    value: provider,
    child: const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          padding: EdgeInsets.all(16),
          child: PersonalizationView(),
        ),
      ),
    ),
  );
}

void _desktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('个性化页：多余描述已移除', (tester) async {
    _desktopViewport(tester);
    final provider = PersonalizationProvider();
    await tester.pumpWidget(_host(provider));
    await tester.pumpAndSettle();

    expect(find.textContaining('选择一个种子色'), findsNothing);
    expect(find.textContaining('控制应用在锁定状态下的窗口操作行为'), findsNothing);
    expect(find.text('主题色'), findsOneWidget);
    expect(find.text('窗口行为'), findsOneWidget);
  });

  testWidgets('界面质感：只有一个可选档位时整块隐藏', (tester) async {
    _desktopViewport(tester);
    final provider = PersonalizationProvider();
    await tester.pumpWidget(_host(provider));
    await tester.pumpAndSettle();

    if (PersonalizationProvider.availableGlassQualities.length <= 1) {
      expect(find.text('界面质感'), findsNothing);
    } else {
      expect(find.text('界面质感'), findsOneWidget);
    }
  });

  test('预设主题色扩充到 16 个以上且名称不重复', () {
    final presets = PersonalizationProvider.availableColors;
    expect(presets.length, greaterThanOrEqualTo(16));
    final names = presets.map((e) => e['name']).toList();
    expect(names.toSet().length, names.length, reason: '预设名称不能重名');
    final colors = presets
        .map((e) => (e['color'] as Color).toARGB32())
        .toList();
    expect(colors.toSet().length, colors.length, reason: '预设颜色不能重复');
  });

  testWidgets('调色盘：打开自定义选色面板并应用所选颜色', (tester) async {
    _desktopViewport(tester);
    final provider = _RecordingPersonalization();
    await tester.pumpWidget(_host(provider));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('自定义主题色'));
    await tester.pumpAndSettle();
    expect(find.text('自定义主题色'), findsOneWidget);

    // 在饱和度/明度方块上点一下，选一个与默认靛蓝不同的颜色
    final sv = find.byKey(const ValueKey('seed-picker-sv'));
    final rect = tester.getRect(sv);
    await tester.tapAt(
      rect.topLeft + Offset(rect.width * 0.8, rect.height * 0.7),
    );
    await tester.pump();

    await tester.tap(find.text('使用此颜色'));
    await tester.pumpAndSettle();
    expect(provider.picked, isNotNull);
    expect(provider.picked!.toARGB32(), isNot(Colors.indigo.toARGB32()));
  });
}

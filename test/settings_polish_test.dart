import 'dart:io';

import 'package:class_score/models/group.dart';
import 'package:class_score/models/score_item.dart';
import 'package:class_score/pages/settings/settings_glass.dart';
import 'package:class_score/pages/settings/settings_hub_page.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/providers/desktop_schedule_provider.dart';
import 'package:class_score/providers/group_provider.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:class_score/providers/score_item_provider.dart';
import 'package:class_score/providers/score_provider.dart';
import 'package:class_score/providers/student_provider.dart';
import 'package:class_score/theme/app_theme.dart';
import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';

/// 三个「看起来生硬 / 有杂色」问题的回归守卫。
///
/// 这些都不是编译期能发现的问题，全是渲染细节，只能靠断言把它们钉住：
/// 1. 侧边栏选中没有过渡、且圆角是普通圆角矩形，压在 26px 连续圆角的卡上；
/// 2. 提示条继承了 `MaterialApp` 的调试兜底文本样式（黄色双下划线），
///    同时语义词条又在胶囊外沿描了一圈绿边；
/// 3. 设置页写死 iOS grouped 的 `#F2F2F7`，和全站主题 surface 不统一。

Widget _hub({ThemeData? theme}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PersonalizationProvider>(
        create: (_) => PersonalizationProvider(),
      ),
      ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuthProvider()),
      ChangeNotifierProvider<GroupProvider>(
        create: (_) => _FakeGroupProvider(),
      ),
      ChangeNotifierProvider<StudentProvider>(
        create: (_) => _FakeStudentProvider(),
      ),
      ChangeNotifierProvider<ScoreProvider>(
        create: (_) => _FakeScoreProvider(),
      ),
      ChangeNotifierProvider<ScoreItemProvider>(
        create: (_) => _FakeScoreItemProvider(),
      ),
      ChangeNotifierProvider<DesktopScheduleProvider>(
        create: (_) => DesktopScheduleProvider(),
      ),
    ],
    child: MaterialApp(theme: theme, home: const SettingsHubPage()),
  );
}

void _desktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// 找提示条胶囊（圆角 24 + 1px 描边）的边框颜色。
Color? _toastRimColor(WidgetTester tester) {
  for (final c in tester.widgetList<Container>(find.byType(Container))) {
    final decoration = c.decoration;
    if (decoration is BoxDecoration &&
        decoration.borderRadius == BorderRadius.circular(24) &&
        decoration.border != null) {
      final border = decoration.border;
      if (border is Border) return border.top.color;
    }
  }
  return null;
}

void main() {
  testWidgets('appTextFallback 换掉了 MaterialApp 的「黄色双下划线」兜底样式', (
    tester,
  ) async {
    late TextStyle captured;
    await tester.pumpWidget(
      MaterialApp(
        builder: appTextFallback,
        home: Builder(
          builder: (context) {
            captured = DefaultTextStyle.of(context).style;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    // 没有这一层时，context 拿到的是 MaterialApp 的 _errorTextStyle：
    // 红色 / monospace / 48pt / 黄色 double underline。
    expect(captured.decoration, TextDecoration.none);
    expect(captured.fontFamily, isNot(contains('monospace')));
  });

  testWidgets('提示条外沿是中性色：语义只靠图标，不描绿边', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: appTextFallback,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: GlassActionButton(
                onPressed: () => showSettingsMessage(context, message: '已保存'),
                child: const Text('保存'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final rim = _toastRimColor(tester);
    expect(rim, isNotNull, reason: '没找到提示条胶囊的描边');
    // 绿（#34C759）在 HSL 上饱和度很高；中性的灰接近 0。
    expect(
      HSLColor.fromColor(rim!).saturation,
      lessThan(0.1),
      reason: '提示条外沿不该带语义色（用户看到的就是「绿边」）——实际 $rim',
    );
  });

  testWidgets('设置页底色跟主题 surface 走，不再是写死的 #F2F2F7', (tester) async {
    _desktopViewport(tester);
    final scheme = ColorScheme.fromSeed(seedColor: Colors.pink);
    await tester.pumpWidget(
      _hub(theme: ThemeData(colorScheme: scheme, useMaterial3: true)),
    );
    await tester.pumpAndSettle();

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, scheme.surface);
    expect(scaffold.backgroundColor, isNot(const Color(0xFFF2F2F7)));
    // 工具函数本身也必须是「跟随主题」而不是某个常量。
    expect(appPageBackground(scheme), scheme.surface);
  });

  testWidgets('侧边栏选中高亮有过渡、并且用连续圆角', (tester) async {
    _desktopViewport(tester);
    await tester.pumpWidget(_hub());
    await tester.pumpAndSettle();

    // 每行都挂着一层 AnimatedContainer——只有常驻才能插值出「旧行淡出、
    // 新行淡入」；只在选中行挂的话，切换就是瞬移。
    final highlights = find.descendant(
      of: find.byType(SettingsHubPage),
      matching: find.byType(AnimatedContainer),
    );
    expect(highlights, findsWidgets);

    final shapes = tester
        .widgetList<AnimatedContainer>(highlights)
        .map((c) => c.decoration)
        .whereType<ShapeDecoration>()
        .map((d) => d.shape)
        .whereType<RoundedSuperellipseBorder>()
        .toList();
    expect(
      shapes,
      isNotEmpty,
      reason: '侧边栏高亮要用连续圆角，跟卡片的 LiquidRoundedSuperellipse 同族；'
          '普通 BorderRadius 的方片压上去就是用户说的「圆角不匹配」',
    );
    for (final s in shapes) {
      expect(s.borderRadius, isNot(BorderRadius.circular(10)));
    }

    // 关键指标：高亮底色的**对比度**。
    //
    // 这是从实机录屏里量出来的坑：alpha 0.12 时，选中态与未选中态的 RGB 只差
    // 14（255 → 241，约 5.5%）。这个量级下无论动画多长，眼睛都只读到「闪了
    // 一下」——用户把时长临时放到 2 秒仍说「看不出渐变」，就是证据。
    // 原生 iOS 侧边栏选中底色 #D1D1D6 与白底差约 42，所以这里要 ≥ 0.24。
    final fills = tester
        .widgetList<AnimatedContainer>(highlights)
        .map((c) => c.decoration)
        .whereType<ShapeDecoration>()
        .map((d) => d.color)
        .whereType<Color>()
        .toList();
    final strongest = fills
        .map((c) => c.a)
        .reduce((a, b) => a > b ? a : b);
    expect(
      strongest,
      greaterThanOrEqualTo(0.24),
      reason: '选中底色的对比度太低时，过渡再长也看不出来（实测 alpha 0.12 '
          '只差 14/255）。原生侧边栏的量级是 0.28 左右。',
    );
  });

  testWidgets('选中胶囊与卡片四边等距（上下别再贴边）', (tester) async {
    _desktopViewport(tester);
    await tester.pumpWidget(_hub());
    await tester.pumpAndSettle();

    // 以前 margin 是 `horizontal: 6, vertical: 1`：左右让出 6、上下几乎贴着
    // 卡片边，高亮看着像被卡片裁掉了上下两截（用户原话「上下间距和左右间距
    // 不统一」）。四边等距之后，内外两个连续圆角才是同心的。
    final card = tester.getRect(find.byType(GlassContainer).first);
    final row = tester.getRect(
      find.widgetWithText(GlassListTile, '个性化'),
    );
    final left = row.left - card.left;
    final right = card.right - row.right;
    final top = row.top - card.top;
    final bottom = card.bottom - row.bottom;

    expect(left, closeTo(right, 0.5), reason: '左右要等距');
    expect(top, closeTo(bottom, 0.5), reason: '上下要等距');
    expect(
      top,
      closeTo(left, 0.5),
      reason:
          '上下间距必须和左右间距一致：'
          'L=${left.toStringAsFixed(1)} R=${right.toStringAsFixed(1)} '
          'T=${top.toStringAsFixed(1)} B=${bottom.toStringAsFixed(1)}',
    );

    // 高度也不能塌。`margin` 加在 decoration 外侧，只决定胶囊离卡片边多远、
    // **不增高胶囊本身**——曾经把 contentPadding 垂直压到 6 去凑间距，
    // 胶囊只剩 34pt，肉眼就是「被压扁的一条」。44 与 iOS 侧边栏行高同档。
    expect(
      row.height,
      greaterThanOrEqualTo(40),
      reason: '选中胶囊太矮会显得被压扁，实际 rowH=${row.height.toStringAsFixed(1)}',
    );
  });

  testWidgets('按下高亮被裁进圆角，不会露出方角灰块', (tester) async {
    _desktopViewport(tester);
    await tester.pumpWidget(_hub());
    await tester.pumpAndSettle();

    // GlassListTile 内部有一层「按下高亮」：alpha 0.08、**没有圆角**的
    // AnimatedContainer，铺满整行。按住鼠标时它就是四个直角的灰方块，
    // 压在 26px 连续圆角的卡片里非常扎眼。外面那层 AnimatedContainer
    // 必须开 clipBehavior，把这层高亮裁成同一个胶囊形状。
    final tiles = find.descendant(
      of: find.byType(SettingsHubPage),
      matching: find.byType(GlassListTile),
    );
    expect(tiles, findsWidgets);

    final wrappers = tester.widgetList<AnimatedContainer>(
      find.descendant(
        of: find.byType(SettingsHubPage),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final clippers = wrappers.where((c) => c.clipBehavior != Clip.none);
    expect(
      clippers.length,
      tiles.evaluate().length,
      reason: '每个侧边栏行的包层都要裁切，否则按住时露出方角高亮',
    );
  });

  testWidgets('切换分项时选中行是渐变过去，不是一帧跳变', (tester) async {
    _desktopViewport(tester);
    await tester.pumpWidget(_hub());
    await tester.pumpAndSettle();

    // 关键点：**文字颜色也要补间**。只给底板做 AnimatedContainer 是不够的
    // ——底板只有 12% 的色差，easeOutCubic 下两帧就到 10%，肉眼等于瞬间出现；
    // 而标题原本是 `titleStyle: selected ? ... : null`，一帧内从黑变主色，
    // 那才是被看见的「生硬」。这里直接盯渲染出来的字色。
    Color? titleColor(String label) {
      final rich = find.descendant(
        of: find.widgetWithText(GlassListTile, label),
        matching: find.byType(RichText),
      );
      return tester.widget<RichText>(rich.first).text.style?.color;
    }

    final before = titleColor('个性化');
    await tester.tap(find.widgetWithText(GlassListTile, '分组管理'));

    // 动画中段：旧行的字色既不是起点色、也不是终点色 → 说明真的在插值。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final midOld = titleColor('个性化');
    final midNew = titleColor('分组管理');

    await tester.pumpAndSettle();
    final endOld = titleColor('个性化');
    final endNew = titleColor('分组管理');

    expect(midOld, isNot(before), reason: '旧行字色应该正在离开起点色');
    expect(midOld, isNot(endOld), reason: '旧行字色不该在一帧内就跳到终点色');
    expect(midNew, isNot(endNew), reason: '新行字色不该一帧到位');
  });

  test('全局不再写死 iOS grouped 的 #F2F2F7', () {
    final offenders = <String>[];
    for (final entity in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()) {
      if (!entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('0xFFF2F2F7')) {
          offenders.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '页面底色只能走 appPageBackground(colorScheme)，'
          '写死 iOS grouped 的灰会让设置页和全站主题 surface 对不上：$offenders',
    );
  });
}

// ---- 仅内存的 Provider 假实现（避免测试里访问数据库） ----

class _FakeAuthProvider extends AuthProvider {
  @override
  List<Map<String, dynamic>> get courseSchedules => const [];
}

class _FakeGroupProvider extends GroupProvider {
  @override
  List<Group> get groups => const [];

  @override
  Future<void> loadGroups() async {}
}

class _FakeStudentProvider extends StudentProvider {
  @override
  List<Map<String, dynamic>> get studentsWithGroup => const [];

  @override
  Future<void> loadStudents({int? groupId}) async {}
}

class _FakeScoreProvider extends ScoreProvider {
  @override
  Future<void> loadScoreConfig() async {}
}

class _FakeScoreItemProvider extends ScoreItemProvider {
  @override
  List<ScoreItem> get items => const [];

  @override
  Future<void> loadItems() async {}
}

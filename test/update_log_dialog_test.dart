import 'package:class_score/pages/settings/update_log_dialog.dart';
import 'package:class_score/services/update_guide_service.dart';
import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _changelog = '''
# 更新日志

## 1.8.0 · 2026-12-28

### Feat · 新功能
- 设置页新增「查看更新日志」入口

## 1.7.10 · 2026-12-22

### Fix · 修复
- 评分提交失败时复位按钮
''';

Widget _host() => MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: GlassActionButton(
              onPressed: () => showUpdateLogDialog(context),
              child: const Text('打开日志'),
            ),
          ),
        ),
      ),
    );

void main() {
  setUp(() {
    UpdateGuideService.instance.changelogLoader = () async => _changelog;
  });

  tearDown(() {
    UpdateGuideService.instance.changelogLoader = null;
  });

  testWidgets('查看更新日志展示全部版本、日期与条目，点「关闭」关闭', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开日志'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('更新日志'), findsOneWidget);
    expect(find.text('共 2 个版本'), findsOneWidget);
    expect(find.text('1.8.0'), findsOneWidget);
    expect(find.text('1.7.10'), findsOneWidget);
    expect(find.text('2026-12-28'), findsOneWidget);
    expect(find.text('2026-12-22'), findsOneWidget);
    expect(find.text('设置页新增「查看更新日志」入口'), findsOneWidget);
    expect(find.text('评分提交失败时复位按钮'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('共 2 个版本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读取不到更新日志时显示空状态', (tester) async {
    UpdateGuideService.instance.changelogLoader = () async => '';
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开日志'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('暂无更新日志'), findsNWidgets(2));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });
}

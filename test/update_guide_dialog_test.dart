import 'package:class_score/pages/settings/update_guide_dialog.dart';
import 'package:class_score/services/update_guide_service.dart';
import 'package:class_score/services/update_log.dart';
import 'package:class_score/widgets/glass_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

UpdateGuideInfo _guide({String? fromVersion = '1.7.8'}) => UpdateGuideInfo(
      currentVersion: '1.8.0',
      fromVersion: fromVersion,
      entries: const [
        UpdateLogEntry(
          version: '1.8.0',
          date: '2026-12-28',
          groups: [
            UpdateLogGroup(
              title: 'Feat · 新功能',
              items: ['更新后首次启动新增更新导览'],
            ),
            UpdateLogGroup(
              title: 'Fix · 修复',
              items: ['修复某个问题'],
            ),
          ],
        ),
        UpdateLogEntry(
          version: '1.7.10',
          date: '2026-12-22',
          groups: [
            UpdateLogGroup(
              title: 'Fix · 修复',
              items: ['评分提交失败时复位按钮'],
            ),
          ],
        ),
      ],
    );

Widget _host(UpdateGuideInfo guide) => MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: GlassActionButton(
              onPressed: () => showUpdateGuideDialog(context, guide),
              child: const Text('打开导览'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('更新导览展示来源、欢迎标题、版本号与分组条目，点「知道了」关闭', (tester) async {
    await tester.pumpWidget(_host(_guide()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开导览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('从 1.7.8 更新'), findsOneWidget);
    expect(find.text('欢迎使用 1.8.0'), findsOneWidget);
    expect(find.text('1.8.0'), findsOneWidget);
    expect(find.text('1.7.10'), findsOneWidget);
    expect(find.text('Feat · 新功能'), findsOneWidget);
    expect(find.text('Fix · 修复'), findsNWidgets(2));
    expect(find.text('更新后首次启动新增更新导览'), findsOneWidget);
    expect(find.text('评分提交失败时复位按钮'), findsOneWidget);

    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('欢迎使用 1.8.0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源版本未知时不显示「从 X 更新」', (tester) async {
    await tester.pumpWidget(_host(_guide(fromVersion: null)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开导览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.textContaining('从 '), findsNothing);
    expect(find.text('版本更新'), findsOneWidget);
    expect(find.text('欢迎使用 1.8.0'), findsOneWidget);
    expect(find.text('知道了'), findsOneWidget);
  });
}

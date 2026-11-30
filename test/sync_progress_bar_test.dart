import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/widgets/sync_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 进度条本身的行为（纯 UI，不碰数据库、不联网）。
void main() {
  Future<void> pumpBar(WidgetTester tester, SyncProgress progress) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 240, child: SyncProgressBar(progress: progress)),
          ),
        ),
      ),
    );
  }

  testWidgets('已知进度：正常绘制且不留持续动画', (tester) async {
    await pumpBar(
      tester,
      const SyncProgress(label: '正在上传第 2/4 批', done: 1, total: 4),
    );
    expect(tester.takeException(), isNull);
    // 确定进度不该有循环动画：pumpAndSettle 必须能在有限时间内收敛。
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
  });

  testWidgets('未知进度：只跑一个低频循环动画，不报错', (tester) async {
    await pumpBar(
      tester,
      const SyncProgress(label: '正在生成整库快照…', done: 0, total: 0),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // 不确定进度是无限循环，pumpAndSettle 会超时——这里只验证不抛异常。
    expect(tester.takeException(), isNull);
  });

  testWidgets('从不确定切到确定会停掉循环动画', (tester) async {
    await pumpBar(
      tester,
      const SyncProgress(label: '整理中…', done: 0, total: 0),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await pumpBar(
      tester,
      const SyncProgress(label: '正在上传 1/2 批', done: 0, total: 2),
    );
    // 停止后必须能 settle：否则说明控制器还在 repeat。
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
  });
}

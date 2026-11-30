import 'package:class_score/pages/core/sync_status_button.dart';
import 'package:class_score/widgets/sync_progress.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 同步浮窗的进度呈现（不联网、不读库；用 debugSetState 直接摆状态）。
void main() {
  tearDown(() => SyncService.instance.debugSetState(const SyncState()));

  Future<void> pumpPanel(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Center(child: SyncStatusButton()))),
    );
    await tester.tap(find.byType(SyncStatusButton));
    await tester.pumpAndSettle();
  }

  testWidgets('同步中展开浮窗：显示进度条与百分比', (tester) async {
    await pumpPanel(tester);
    expect(find.byType(SyncProgressBar), findsNothing, reason: '没同步时不该有进度条');

    SyncService.instance.debugSetState(
      const SyncState(
        phase: SyncPhase.syncing,
        message: '正在上传第 3/8 批',
        progress: SyncProgress(label: '正在上传第 3/8 批', done: 2, total: 8),
      ),
    );
    await tester.pump();

    expect(find.byType(SyncProgressBar), findsOneWidget);
    expect(find.text('正在上传第 3/8 批'), findsWidgets);
    expect(find.textContaining('25%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未知总量：进度条在，但没有百分比', (tester) async {
    // 先按「空闲」展开面板，再切进同步态：不确定进度是无限循环动画，
    // 一边展开一边 pumpAndSettle 会一直等不到「稳定」。
    await pumpPanel(tester);
    SyncService.instance.debugSetState(
      const SyncState(
        phase: SyncPhase.syncing,
        progress: SyncProgress(label: '正在生成整库快照…', done: 0, total: 0),
      ),
    );
    await tester.pump();

    expect(find.byType(SyncProgressBar), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('无法预估'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步结束后进度条立刻消失', (tester) async {
    await pumpPanel(tester);
    SyncService.instance.debugSetState(
      const SyncState(
        phase: SyncPhase.syncing,
        progress: SyncProgress(label: '正在上传 1/2 批', done: 0, total: 2),
      ),
    );
    await tester.pump();
    expect(find.byType(SyncProgressBar), findsOneWidget);

    SyncService.instance.debugSetState(
      const SyncState(phase: SyncPhase.idle, message: '已同步'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SyncProgressBar), findsNothing);
  });
}

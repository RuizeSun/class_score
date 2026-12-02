// 同步冲突页：能看清、能操作。
//
// 数据语义的正确性在 sync_conflict_test.dart 里；这里只管界面这一层：
// 说清楚是哪条、差异展开得出来、按钮点了会真的调用处理逻辑。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/pages/settings/sync_conflict_view.dart';
import 'package:class_score/services/sync/sync_conflict.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cs_conflict_ui_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> settle(WidgetTester tester, {int rounds = 20}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 把界面推起来并等它的异步加载真正落地。
  ///
  /// 两个坑：
  /// 1. 页面读库是**真实异步 I/O**，testWidgets 默认运行在 FakeAsync 区域里，
  ///    光 pump 时间不会让这些 Future 完成——必须在 runAsync 里让出真实时间。
  /// 2. 加载态是 CircularProgressIndicator（无限动画），pumpAndSettle 会一直
  ///    等下去，表现为测试进程挂死。所以一律用有限次 pump。
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SyncConflictView())),
    );
    await settle(tester);
  }

  /// 造一条冲突。
  ///
  /// **必须包在 runAsync 里**：testWidgets 默认跑在 FakeAsync 区域，
  /// 真实文件 IO（sqflite）在这里不会自行推进，直接 await 会永久挂住。
  Future<void> seedConflict(WidgetTester tester) async {
    await tester.runAsync(() async {
      final groupId = await DatabaseHelper.instance.insertGroup({
        'name': '原名',
      });
      final uid =
          (await DatabaseHelper.instance.entityUidOf('groups', groupId))!;
      await DatabaseHelper.instance.updateGroup(groupId, {'name': '本机改的'});
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devOther',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'groups',
              uid: uid,
              op: SyncOp.update,
              row: {'id': 1, 'name': '云端改的'},
            ),
          ],
        ),
      );
    });
  }

  testWidgets('没有冲突时给出明确的空状态，而不是一片空白', (tester) async {
    await pump(tester);
    expect(find.text('没有需要处理的同步冲突'), findsOneWidget);
  });

  testWidgets('一条冲突：说清是哪条、差在哪，并摆出每个出口', (tester) async {
    await seedConflict(tester);
    await pump(tester);

    // 是哪条：用名字，不是 uid 或行号。
    expect(find.textContaining('小组'), findsWidgets);
    expect(find.textContaining('本机改的'), findsWidgets);

    // 差在哪：默认收起，点开才展开（几十条时不能全部铺开）。
    expect(find.textContaining('看差在哪里'), findsOneWidget);
    await tester.tap(find.textContaining('看差在哪里'));
    await settle(tester);
    expect(find.text('小组名称'), findsOneWidget);
    expect(find.text('本机改的'), findsWidgets);
    expect(find.text('云端改的'), findsWidgets);

    // 每个出口都在。
    expect(find.text('保留本机'), findsOneWidget);
    expect(find.text('采用云端'), findsOneWidget);
    expect(find.text('两份都留'), findsOneWidget);
    expect(find.text('先放着'), findsOneWidget);
  });

  testWidgets('点「采用云端」会真的改数据，并从列表里消失', (tester) async {
    await seedConflict(tester);
    await pump(tester);

    await tester.tap(find.text('采用云端'));
    await settle(tester);

    expect(find.text('没有需要处理的同步冲突'), findsOneWidget);
    await tester.runAsync(() async {
      expect(await SyncRepository.instance.conflictCount(), 0);
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('groups');
      expect(rows.single['name'], '云端改的');
    });
  });

  testWidgets('云端是删除时，出口写成「跟随云端删除」而不是「采用云端」', (tester) async {
    await tester.runAsync(() async {
      final groupId = await DatabaseHelper.instance.insertGroup({
        'name': '要删的',
      });
      final uid =
          (await DatabaseHelper.instance.entityUidOf('groups', groupId))!;
      await DatabaseHelper.instance.updateGroup(groupId, {'name': '刚改过'});
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devOther',
          originTime: 1,
          events: [SyncEvent(table: 'groups', uid: uid, op: SyncOp.delete)],
        ),
      );
    });
    await pump(tester);

    expect(find.text('跟随云端删除'), findsOneWidget);
    // 一边是删除时没有第二份可留，这个按钮不该出现（点了必然失败）。
    expect(find.text('两份都留'), findsNothing);
  });

  testWidgets('未能自动落库的冲突会标出来，并给出可读的解释', (tester) async {
    // 造一条「跳过的」冲突：同一天两份不同的调休。
    await tester.runAsync(() async {
      for (final day in [1, 2]) {
        await SyncRepository.instance.applyBatch(
          SyncBatch(
            seq: day,
            sourceDevice: 'devA',
            originTime: day,
            events: [
              SyncEvent(
                table: 'schedule_adjustment',
                uid: 'adj-$day',
                op: SyncOp.insert,
                row: {
                  'id': day,
                  'date': '2026-12-01',
                  'weekday': day,
                  'created_at': '2026-12-01T00:00:00',
                },
              ),
            ],
          ),
        );
      }
    });
    await pump(tester);

    expect(find.text('未能自动落库'), findsOneWidget);
    expect(find.textContaining('调休'), findsWidgets);
    // 这类冲突没有「两份都留」可言，出口里不该出现它。
    expect(find.text('两份都留'), findsNothing);
  });

  testWidgets('差异渲染成人话：不出现 group_id / student_number 这种列名', (tester) async {
    await tester.runAsync(() async {
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devA',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'students',
              uid: 'stu-1',
              op: SyncOp.insert,
              row: {
                'id': 1,
                'name': '张三',
                'student_number': '7',
                'group_uid': 'g-1',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );
      // 让本机对这位学生有一次未发布改动，再被云端覆盖一次 → 产生冲突。
      final db = await DatabaseHelper.instance.database;
      final local = await db.query('students', limit: 1);
      final localId = local.first['id'] as int;
      await DatabaseHelper.instance.updateStudent(localId, {
        'name': '张三（本机）',
      });
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 2,
          sourceDevice: 'devA',
          originTime: 2,
          events: [
            SyncEvent(
              table: 'students',
              uid: 'stu-1',
              op: SyncOp.update,
              row: {
                'id': 1,
                'name': '张三（云端）',
                'student_number': '7',
                'group_uid': 'g-1',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );
    });
    await pump(tester);
    await tester.tap(find.textContaining('看差在哪里'));
    await settle(tester);

    expect(find.text('姓名'), findsOneWidget, reason: '列名必须翻成中文');
    expect(find.textContaining('group_id'), findsNothing);
    expect(find.textContaining('student_number'), findsNothing);
  });
}

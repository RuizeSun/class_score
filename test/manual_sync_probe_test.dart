// 用真实 S3 桶跑的端到端验证。
//
// 这个文件**故意不进仓库的常规测试集**：它需要真实凭据，而凭据不该写进代码。
// 用法：
//   1. 在本机放一个 sync_probe.json（内容同 SyncConfig.encodeSecret 的字段），
//      或设置环境变量 CLASS_SCORE_S3_PROBE 指向该文件；
//   2. fvm flutter test test/manual_sync_probe_test.dart
// 文件不存在时用例整个跳过，不会让 CI 变红。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_config_store.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String? _probePath() {
  final fromEnv = Platform.environment['CLASS_SCORE_S3_PROBE'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final local = File('sync_probe.json');
  return local.existsSync() ? local.path : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  final probe = _probePath();
  final skipReason = probe == null
      ? '未提供 sync_probe.json（或 CLASS_SCORE_S3_PROBE），跳过真实桶验证'
      : null;

  late Directory dirA;
  late Directory dirB;

  Future<void> useDevice(Directory dir) async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    SyncService.instance.invalidateConfig();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  }

  // 同一个桶可能被上一次运行写过：每次用独立的 spaceId，保证用例可重复。
  final spaceId = 'probe_${DateTime.now().millisecondsSinceEpoch}';

  Future<void> prepareConfig() async {
    final base = (await SyncConfigStore.instance.load())!;
    await SyncConfigStore.instance.save(base.copyWith(spaceId: spaceId));
  }

  setUp(() async {
    // flutter_test 会把所有 HttpClient 拦成 400，这个用例是刻意要打真实网络。
    HttpOverrides.global = null;
    // 没给探针配置时（例如 CI）整个用例跳过，不要让红叉挂在别人的机器上。
    if (probe == null) return;
    SyncConfigStore.useDpapi = false;
    SyncConfigStore.fileOverride = probe;
    dirA = await Directory.systemTemp.createTemp('class_score_probeA_');
    dirB = await Directory.systemTemp.createTemp('class_score_probeB_');
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    SyncConfigStore.fileOverride = null;
    try {
      await dirA.delete(recursive: true);
      await dirB.delete(recursive: true);
    } catch (_) {}
  });

  test('A 写入 → 上传 → B 拉取 → B 回写 → A 拉回', () async {
    // ---------- 设备 A ----------
    await useDevice(dirA);
    await prepareConfig();
    await SyncConfigStore.instance.setEnabled(true);

    final groupId = await DatabaseHelper.instance.insertGroup({
      'name': '一年一班',
    });
    final studentId = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '1',
      'group_id': groupId,
      'include_in_group_total': 1,
    });
    await DatabaseHelper.instance.insertScoreRecord({
      'target_type': 'student',
      'target_id': studentId,
      'score': 2.0,
      'reason': '上课发言',
      'score_item_id': null,
      'custom_name': null,
      'create_time': '2026-11-29T10:00:00.000',
      'period': 1,
      'is_quick': 0,
    });

    await SyncService.instance.syncNow();
    expect(
      SyncService.instance.state.phase,
      SyncPhase.idle,
      reason: 'A 上传失败：${SyncService.instance.state.lastError}',
    );

    // ---------- 设备 B ----------
    await useDevice(dirB);
    await prepareConfig();
    await SyncConfigStore.instance.setEnabled(true);
    // 首次接入：用户选择「用云端数据开始」。
    expect(await SyncService.instance.adoptRemote(), isNull);

    final dbB = await DatabaseHelper.instance.database;
    final groupsB = await dbB.query('groups');
    final studentsB = await dbB.query('students');
    expect(groupsB, hasLength(1));
    expect(studentsB, hasLength(1));
    expect(studentsB.first['name'], '张三');
    expect(studentsB.first['group_id'], groupsB.first['id'],
        reason: '外键必须落在 B 本地的行上');
    expect(await dbB.query('score_records'), hasLength(1));

    // ---------- B 回写 ----------
    await DatabaseHelper.instance.insertScoreRecord({
      'target_type': 'student',
      'target_id': studentsB.first['id'] as int,
      'score': -1.0,
      'reason': 'B 机记的扣分',
      'score_item_id': null,
      'custom_name': null,
      'create_time': '2026-11-29T11:00:00.000',
      'period': 1,
      'is_quick': 0,
    });
    await SyncService.instance.syncNow();
    expect(SyncService.instance.state.phase, SyncPhase.idle,
        reason: 'B 回写失败：${SyncService.instance.state.lastError}');

    // ---------- A 拉回 ----------
    await useDevice(dirA);
    await SyncConfigStore.instance.setEnabled(true);
    await SyncService.instance.syncNow();

    final dbA = await DatabaseHelper.instance.database;
    final records = await dbA.query('score_records', orderBy: 'id');
    expect(records, hasLength(2));
    expect(
      records.map((r) => r['reason']),
      containsAll(['上课发言', 'B 机记的扣分']),
    );
    expect(await dbA.query('students'), hasLength(1), reason: '学生不能翻倍');
    expect(await SyncRepository.instance.pendingCount(), 0);
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 5)));
}
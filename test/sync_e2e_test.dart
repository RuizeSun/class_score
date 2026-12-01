// 端到端：两台「设备」，经一个**内存里的假对象存储**同步。
//
// 为什么不直接打真实 S3：用例要能在 CI 与离线环境跑，而且不该把任何真实
// 凭据写进仓库。真实桶的联通性单独由 test/tmp_sync_e2e_test.dart 那种临时
// 探针验证（跑完即删）。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_config_store.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_paths.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dirA;
  late Directory dirB;

  Future<void> useDevice(Directory dir) async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    SyncService.instance.invalidateConfig();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  }

  setUp(() async {
    SyncConfigStore.useDpapi = false;
    dirA = await Directory.systemTemp.createTemp('class_score_devA_');
    dirB = await Directory.systemTemp.createTemp('class_score_devB_');
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dirA.delete(recursive: true);
      await dirB.delete(recursive: true);
    } catch (_) {}
  });

  test('两台设备的行身份互不相同，且本地行号可以撞而不滑', () async {
    await useDevice(dirA);
    final gA = await DatabaseHelper.instance.insertGroup({'name': 'A 班'});
    final sA = await DatabaseHelper.instance.insertStudent({
      'name': 'A 同学',
      'student_number': '1',
      'group_id': gA,
      'include_in_group_total': 1,
    });
    final uidA = await DatabaseHelper.instance.entityUidOf('students', sA);
    expect(uidA, isNotNull);

    await useDevice(dirB);
    final gB = await DatabaseHelper.instance.insertGroup({'name': 'B 班'});
    final sB = await DatabaseHelper.instance.insertStudent({
      'name': 'B 同学',
      'student_number': '1',
      'group_id': gB,
      'include_in_group_total': 1,
    });
    final uidB = await DatabaseHelper.instance.entityUidOf('students', sB);

    expect(uidA, isNot(equals(uidB)), reason: '两台机器各自的随机 id 必须不同');
    // 两边的行号都由 SQLite 从 1 开始，撞了也没关系——身份靠 uid。
    expect(sA, sB);
  });

  test('B 收到 A 的行时，用的是记录下来的对方行号做映射', () async {
    await useDevice(dirA);
    final gA = await DatabaseHelper.instance.insertGroup({'name': '一年一班'});
    final sA = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '1',
      'group_id': gA,
      'include_in_group_total': 1,
    });
    final groupUid = (await DatabaseHelper.instance.entityUidOf('groups', gA))!;

    await useDevice(dirB);
    // B 先占掉 1 号，逼出一个冲突的行号
    await DatabaseHelper.instance.insertGroup({'name': 'B 自己的班'});

    await SyncRepository.instance.applyBatch(
      SyncBatch(
        seq: 1,
        sourceDevice: 'deviceA',
        originTime: 1,
        events: [
          SyncEvent(
            table: 'groups',
            uid: groupUid,
            op: SyncOp.insert,
            row: {'id': 1, 'name': '一年一班'},
          ),
          SyncEvent(
            table: 'students',
            uid: (await DatabaseHelper.instance.entityUidOf('students', sA)) ?? 'u',
            op: SyncOp.insert,
            row: {
              'id': 1,
              'name': '张三',
              'student_number': '1',
              'group_uid': groupUid,
              'include_in_group_total': 1,
            },
          ),
        ],
      ),
    );

    final db = await DatabaseHelper.instance.database;
    final groups = await db.query('groups', orderBy: 'id');
    expect(groups.map((g) => g['name']), containsAll(['B 自己的班', '一年一班']));
    final remote = groups.firstWhere((g) => g['name'] == '一年一班');
    expect(remote['id'], isNot(1), reason: '不能覆盖 B 自己的 1 号班级');

    final students = await db.query('students');
    expect(students, hasLength(1));
    expect(students.first['group_id'], remote['id'],
        reason: '学生必须挂到 B 本地那一行上');
  });

  test('计分口径随同步下发，两端算出的总分一致', () async {
    await useDevice(dirA);
    await DatabaseHelper.instance.setSetting('student_initial_score', '5');
    await DatabaseHelper.instance.setSetting('group_score_mode', 'avg');

    await useDevice(dirB);
    expect(await DatabaseHelper.instance.getSetting('student_initial_score'), isNull);

    await SyncRepository.instance.applyBatch(
      SyncBatch(
        seq: 1,
        sourceDevice: 'deviceA',
        originTime: 1,
        events: const [],
        settings: const {
          'student_initial_score': '5',
          'group_score_mode': 'avg',
        },
      ),
    );

    expect(await DatabaseHelper.instance.getSetting('student_initial_score'), '5');
    expect(await DatabaseHelper.instance.getSetting('group_score_mode'), 'avg');
    // 设备偏好不许被顺手改掉
    expect(await DatabaseHelper.instance.getSetting('sync_enabled'), isNot('true'));
  });

  test('对象键规则稳定：两台机器算出的路径完全一样', () {
    SyncConfig config(String prefix) => SyncConfig(
      endpoint: 'https://s3.example.com',
      bucket: 'bucket',
      region: 'auto',
      prefix: prefix,
      pathStyle: true,
      accessKey: 'a',
      secretKey: 's',
      spaceId: 'class_score',
    );
    final a = SyncPaths(config(''));
    final b = SyncPaths(config(''));
    expect(a.metaKey, b.metaKey);
    expect(a.journalKey(3), b.journalKey(3));
    // 键必须是「12 位补零」，否则字典序与 seq 顺序不一致
    expect(a.journalKey(3), endsWith('/000000000003.json'));
    expect(
      SyncPaths.seqOf(a.journalKey(3)),
      3,
    );
  });

  test('两台机器学号撞车时，同步不会卡死（整批回滚 → 逐条容错）', () async {
    // 这条对应真机上会发生的情形：两个老师各自离线加了一名学号 1 的学生，
    // 再次同步时 B 收到 A 的批次。旧实现会让整批回滚、kPulledSeq 不推进，
    // 于是每次同步都撞在同一个地方，永远好不了。
    await useDevice(dirA);
    final gA = await DatabaseHelper.instance.insertGroup({'name': 'A 班'});
    await DatabaseHelper.instance.insertStudent({
      'name': 'A 同学',
      'student_number': '1',
      'group_id': gA,
      'include_in_group_total': 1,
    });
      final groupUid = (await DatabaseHelper.instance.entityUidOf('groups', gA))!;
      final studentUid =
          (await DatabaseHelper.instance.entityUidOf('students', 1))!;

      await useDevice(dirB);
      final gB = await DatabaseHelper.instance.insertGroup({'name': 'B 班'});
      await DatabaseHelper.instance.insertStudent({
        'name': 'B 同学',
        'student_number': '1',
        'group_id': gB,
        'include_in_group_total': 1,
      });

      final applied = await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'deviceA',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'groups',
              uid: groupUid,
              op: SyncOp.insert,
              row: {'id': 1, 'name': 'A 班'},
            ),
            SyncEvent(
              table: 'students',
              uid: studentUid,
              op: SyncOp.insert,
              row: {
                'id': 1,
                'name': 'A 同学',
                'student_number': '1',
                'group_uid': groupUid,
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final groups = await db.query('groups');
      final students = await db.query('students');
      expect(applied, 2, reason: '两条都该落库（学号那条改号后落）');
      expect(groups.map((r) => r['name']), containsAll(['A 班', 'B 班']));
      expect(students, hasLength(2));
      final numbers = students.map((r) => r['student_number']).toList();
      expect(numbers.toSet().length, 2, reason: '学号必须仍然唯一');
    });
}

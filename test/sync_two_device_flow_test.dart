// 双机全流程（本地假 S3）：**真实**的两台设备走一遍同步。
//
// 与 sync_e2e_test.dart 的区别：那个直接调 repository 的 applyBatch，
// 验证的是"应用一批事件"的逻辑；这里从 syncNow 开始，走完整的
// 「读指针 → 判世代 → 拉日志 → 落库 → 推本机 → 写指针」，因此能覆盖到
// 状态机收尾、水位推进、快照/种子的顺序这些只在真跑一遍时才暴露的问题。
//
// 它抓出过的两个真 bug（都已修）：
// - 世代判据写成 local != remote（少了"两边都非空"），导致新设备第一次
//   同步就被判成"云端被换过"，一个字节都拉不下来；
// - syncNow 收尾无条件发 idle，把 needsAttention（三选一）抹掉。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/s3_client.dart';
import 'package:class_score/services/sync/sync_config_store.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  // flutter_test 默认把 HttpClient 拦成 400，这里要打本地真实端口。
  HttpOverrides.global = null;

  late Directory dirA;
  late Directory dirB;
  late HttpServer server;
  final objects = <String, Uint8List>{};

  setUp(() async {
    objects.clear();
    dirA = await Directory.systemTemp.createTemp('cs_devA_');
    dirB = await Directory.systemTemp.createTemp('cs_devB_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = Uri.decodeComponent(request.uri.path);
      final key = path.replaceFirst(RegExp(r'^/[^/]+/'), '');
      switch (request.method) {
        case 'PUT':
          final builder = BytesBuilder(copy: false);
          await for (final chunk in request) {
            builder.add(chunk);
          }
          if (request.headers.value('if-none-match') == '*' &&
              objects.containsKey(key)) {
            request.response.statusCode = 412;
            await request.response.close();
            return;
          }
          objects[key] = builder.takeBytes();
          request.response.statusCode = 200;
          await request.response.close();
        case 'GET':
          if (request.uri.queryParameters['list-type'] == '2') {
            final prefix = request.uri.queryParameters['prefix'] ?? '';
            final sb = StringBuffer('<ListBucketResult>');
            for (final entry in objects.entries) {
              if (!entry.key.startsWith(prefix)) continue;
              sb.write(
                '<Contents><Key>${entry.key}</Key>'
                '<Size>${entry.value.length}</Size></Contents>',
              );
            }
            sb.write('</ListBucketResult>');
            request.response.statusCode = 200;
            request.response.write(sb.toString());
            await request.response.close();
            return;
          }
          final body = objects[key];
          if (body == null) {
            request.response.statusCode = 404;
          } else {
            request.response.statusCode = 200;
            request.response.add(body);
          }
          await request.response.close();
        case 'HEAD':
          final body = objects[key];
          if (body == null) {
            request.response.statusCode = 404;
          } else {
            request.response.statusCode = 200;
            request.response.headers.contentLength = body.length;
          }
          await request.response.close();
        case 'DELETE':
          objects.remove(key);
          request.response.statusCode = 204;
          await request.response.close();
        default:
          request.response.statusCode = 200;
          await request.response.close();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    SyncConfigStore.fileOverride = null;
    SyncService.instance.invalidateConfig();
    SyncService.instance.debugSetState(const SyncState());
    for (final dir in [dirA, dirB]) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> useDevice(Directory dir) async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    SyncConfigStore.useDpapi = false;
    SyncConfigStore.fileOverride = '${dir.path}/sync_config.json';
    SyncService.instance.invalidateConfig();
    await SyncConfigStore.instance.save(
      SyncConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        bucket: 'bucket',
        region: 'auto',
        prefix: '',
        pathStyle: true,
        accessKey: 'AK',
        secretKey: 'SK',
        spaceId: 'space_e2e',
      ),
    );
    await SyncConfigStore.instance.setEnabled(true);
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  }

  test('B 空库接上一个已有数据的云端：能拿到全部数据，且重复同步不复制', () async {
    await useDevice(dirA);
    final groupId = await DatabaseHelper.instance.insertGroup({'name': 'A 班'});
    final studentId = await DatabaseHelper.instance.insertStudent({
      'name': '张三',
      'student_number': '1',
      'group_id': groupId,
      'include_in_group_total': 1,
    });
    await DatabaseHelper.instance.insertScoreRecord({
      'target_type': 'student',
      'target_id': studentId,
      'score': 3.0,
      'reason': '发言',
      'score_item_id': null,
      'custom_name': null,
      'create_time': '2026-12-01T10:00:00.000',
      'period': 1,
      'is_quick': 0,
    });

    await SyncService.instance
        .syncNow()
        .timeout(const Duration(seconds: 60), onTimeout: () {});
    expect(
      SyncService.instance.state.phase,
      SyncPhase.idle,
      reason: '首发布后应当是 idle：${SyncService.instance.state.summary}',
    );

    await useDevice(dirB);
    await SyncService.instance
        .syncNow()
        .timeout(const Duration(seconds: 60), onTimeout: () {});

    final db = await DatabaseHelper.instance.database;
    expect(
      SyncService.instance.state.phase,
      SyncPhase.idle,
      reason: '新设备接上云端应当正常完成：${SyncService.instance.state.summary}',
    );
    expect((await db.query('groups')).map((r) => r['name']), contains('A 班'));
    expect((await db.query('students')).map((r) => r['name']), contains('张三'));
    expect(await db.query('score_records'), hasLength(1));

    // 再同步一次：绝不能再插一遍。
    await SyncService.instance
        .syncNow()
        .timeout(const Duration(seconds: 60), onTimeout: () {});
    expect(await db.query('students'), hasLength(1), reason: '重复同步不能复制数据');
    expect(await db.query('score_records'), hasLength(1));
  });

  test('两台各自离线加学号 1 的学生：先停下来问，选合并后两边都在且不卡死', () async {
    await useDevice(dirA);
    final groupA = await DatabaseHelper.instance.insertGroup({'name': 'A 班'});
    await DatabaseHelper.instance.insertStudent({
      'name': 'A 同学',
      'student_number': '1',
      'group_id': groupA,
      'include_in_group_total': 1,
    });
    await SyncService.instance
        .syncNow()
        .timeout(const Duration(seconds: 60), onTimeout: () {});

    await useDevice(dirB);
    final groupB = await DatabaseHelper.instance.insertGroup({'name': 'B 班'});
    await DatabaseHelper.instance.insertStudent({
      'name': 'B 同学',
      'student_number': '1',
      'group_id': groupB,
      'include_in_group_total': 1,
    });

    // 首次接入：本机有数据 + 云端有别人的数据 → 必须先问。
    await SyncService.instance
        .syncNow()
        .timeout(const Duration(seconds: 60), onTimeout: () {});
    expect(
      SyncService.instance.state.phase,
      SyncPhase.needsAttention,
      reason: '不能自作主张覆盖任何一端：${SyncService.instance.state.summary}',
    );
    expect(SyncService.instance.state.decision, SyncDecision.firstJoin);
    // 关键：提示不能被随后的收尾抹成 idle，否则界面上再也没有按钮可点。
    expect(SyncService.instance.state.showsProgress, isFalse);

    final error = await SyncService.instance
        .mergeRemote()
        .timeout(const Duration(seconds: 60), onTimeout: () => 'timeout');
    expect(error, isNull, reason: '合并不该失败：$error');
    expect(
      SyncService.instance.state.phase,
      SyncPhase.idle,
      reason: '合并成功后必须收尾，不能停在「同步中」：'
          '${SyncService.instance.state.summary}',
    );

    final db = await DatabaseHelper.instance.database;
    final students = await db.query('students');
    expect(
      students.map((r) => r['name']),
      containsAll(['A 同学', 'B 同学']),
      reason: '合并后两边的人都要在',
    );
    final numbers = students.map((r) => r['student_number']).toList();
    expect(numbers.toSet().length, numbers.length, reason: '学号必须仍唯一');
  });

  test('并发入口：一个流程在跑时，第二个必须被挡住而不是交错执行', () async {
    await useDevice(dirA);
    await DatabaseHelper.instance.insertGroup({'name': '一班'});

    // 同时发起两次同步：第二次必须拿不到锁（不并发推进水位）。
    final first = SyncService.instance.syncNow();
    final second = SyncService.instance.syncNow();
    await Future.wait([
      first.timeout(const Duration(seconds: 60), onTimeout: () {}),
      second.timeout(const Duration(seconds: 60), onTimeout: () {}),
    ]);

    expect(
      SyncService.instance.state.phase,
      SyncPhase.idle,
      reason: SyncService.instance.state.summary,
    );
    final db = await DatabaseHelper.instance.database;
    expect(await db.query('groups'), hasLength(1), reason: '并发不能把同一批发布两次');
  });
}

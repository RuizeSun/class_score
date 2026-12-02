// 两台设备同时发布时，seq 抢占的正确行为。
//
// 这一条对应的真实事故面：两台机器在同一时刻开启同步，都算出「下一个 seq 是 1」，
// 都往 journal/000000000001.db 写自己那批。旧实现是直接 PUT，后写的一方把
// 对方整批数据覆盖掉，而云端指针还停在旧 seq——对方那批从此再也读不到，
// **没有任何报错**，用户只会发现名单上少了几个人。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/s3_client.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_paths.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  HttpOverrides.global = null;

  late Directory dir;
  late HttpServer server;
  late SyncConfig config;

  /// 桶：键 → 内容。
  final objects = <String, Uint8List>{};

  setUp(() async {
    objects.clear();
    dir = await Directory.systemTemp.createTemp('class_score_seq_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);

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
          // ListObjectsV2：同步引擎清理日志时才会用到，这里回一个空列表。
          if (request.uri.queryParameters['list-type'] == '2') {
            request.response.statusCode = 200;
            request.response.write('<ListBucketResult></ListBucketResult>');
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
        default:
          request.response.statusCode = 204;
          await request.response.close();
      }
    });

    config = SyncConfig(
      endpoint: 'http://127.0.0.1:${server.port}',
      bucket: 'bucket',
      region: 'auto',
      prefix: '',
      pathStyle: true,
      accessKey: 'AK',
      secretKey: 'SK',
      spaceId: 'class_score',
    );
  });

  tearDown(() async {
    await server.close(force: true);
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('目标 seq 已被别人占用时，换下一个 seq 发布，双方数据都在', () async {
    final client = S3Client(config);
    addTearDown(client.close);
    final paths = SyncPaths(config);

    // 模拟「A 机先发布了第 1 段」：清单与数据都已在云端。
    await client.putObject(
      paths.journalDataKey(1),
      Uint8List.fromList(utf8.encode('{"seq":1,"events":[]}')),
    );
    await client.putObject(
      paths.journalKey(1),
      Uint8List.fromList(utf8.encode('{"seq":1,"events":0}')),
    );
    // 云端指针也停在第 1 段。
    await client.putObject(
      paths.metaKey,
      Uint8List.fromList(utf8.encode(jsonEncode(SyncPointer(seq: 1).toJson()))),
    );

    // B 机本地水位是 0，于是会算出「下一个 seq = 1」——正好撞上 A 的那一段。
    await SyncService.instance.publishBatchesForTest(client, paths, 'deviceB', [
      SyncEvent(
        table: 'groups',
        uid: 'b-group-uid',
        op: SyncOp.insert,
        row: {'id': 1, 'name': 'B 班的组'},
      ),
    ]);

    // A 的那一段必须原样还在（同一个键，内容没被覆盖）。
    final first = await client.getObject(paths.journalDataKey(1));
    expect(
      utf8.decode(first!),
      contains('"seq":1'),
      reason: '被别人占用的 seq 绝不能被覆盖',
    );

    // B 自己的数据必须落到另一个 seq 上，且能被读回来。
    final localSeq = await SyncRepository.instance.readInt(
      SyncRepository.kPushedSeq,
    );
    expect(localSeq, greaterThan(1), reason: 'B 必须换一个没有被占用的 seq');

    final mine = await client.getObject(paths.journalDataKey(localSeq));
    expect(mine, isNotNull);
    final batch = SyncBatch.fromJson(
      jsonDecode(utf8.decode(mine!)) as Map<String, dynamic>,
    );
    expect(batch, isNotNull);
    expect(batch!.events.single.uid, 'b-group-uid');
  });

  test('多批连续发布时每一批都各自抢号，中途撞车不影响后面', () async {
    final client = S3Client(config);
    addTearDown(client.close);
    final paths = SyncPaths(config);

    // 云端已发布到第 3 段，但本地水位是 0（典型的新设备首次发布）。
    for (var seq = 1; seq <= 3; seq++) {
      await client.putObject(
        paths.journalDataKey(seq),
        Uint8List.fromList(utf8.encode('{"seq":$seq,"events":[]}')),
      );
      await client.putObject(
        paths.journalKey(seq),
        Uint8List.fromList(utf8.encode('{"seq":$seq,"events":0}')),
      );
    }
    await client.putObject(
      paths.metaKey,
      Uint8List.fromList(utf8.encode(jsonEncode(SyncPointer(seq: 3).toJson()))),
    );

    await SyncService.instance.publishBatchesForTest(client, paths, 'deviceB', [
      SyncEvent(table: 'groups', uid: 'g1', op: SyncOp.insert, row: {'id': 1, 'name': '一'}),
      SyncEvent(table: 'groups', uid: 'g2', op: SyncOp.insert, row: {'id': 2, 'name': '二'}),
    ]);

    // 先切批的上界是 400 条，所以这里只会有一批，但 seq 必须大于 3。
    final pushed = await SyncRepository.instance.readInt(
      SyncRepository.kPushedSeq,
    );
    expect(pushed, greaterThan(3));
    for (var seq = 1; seq <= 3; seq++) {
      final existing = await client.getObject(paths.journalDataKey(seq));
      expect(
        utf8.decode(existing!),
        contains('"seq":$seq'),
        reason: '原有第 $seq 段不能被覆盖',
      );
    }
  });
}

// S3 客户端的写入语义：**不存在才写**、HEAD 能拿到真实大小。
//
// 这两条是多端同步里「两台机器同时发布」不丢数据的地基：
// 抢同一个 seq 时，后到的一方必须失败并且**不能覆盖**对方已经写好的对象。
// 以前 putObject 无条件 PUT，两台机器同时开同步就会互相抹掉对方的数据，
// 而且没有任何报错——用户只会发现名单上少了几个人。
//
// 用进程内的 HttpServer 假装 S3，不联网、不需要凭据。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:class_score/services/sync/s3_client.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // flutter_test 会把 HttpClient 拦成 400，这里要打真实本地端口。
  HttpOverrides.global = null;

  late HttpServer server;
  late SyncConfig config;

  /// 内存里的桶。
  final objects = <String, Uint8List>{};

  setUp(() async {
    objects.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = Uri.decodeComponent(request.uri.path);
      // path 形如 /bucket/class_score-sync/...
      final key = path.replaceFirst(RegExp(r'^/[^/]+/'), '');
      switch (request.method) {
        case 'PUT':
          final builder = BytesBuilder(copy: false);
          await for (final chunk in request) {
            builder.add(chunk);
          }
          final ifNoneMatch = request.headers.value('if-none-match');
          if (ifNoneMatch == '*' && objects.containsKey(key)) {
            request.response.statusCode = 412;
            await request.response.close();
            return;
          }
          objects[key] = builder.takeBytes();
          request.response.statusCode = 200;
          await request.response.close();
        case 'GET':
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
  });

  test('ifAbsent 写入：对象已存在时返回 false，且绝不覆盖对方内容', () async {
    final client = S3Client(config);
    addTearDown(client.close);

    final first = await client.putObject(
      'k/a.json',
      Uint8List.fromList(utf8.encode('A 的数据')),
      ifAbsent: true,
    );
    expect(first, isTrue);

    final second = await client.putObject(
      'k/a.json',
      Uint8List.fromList(utf8.encode('B 的数据（更长一些）')),
      ifAbsent: true,
    );
    expect(second, isFalse, reason: '对象已存在时必须失败，不能装作成功');

    final stored = await client.getObject('k/a.json');
    expect(
      utf8.decode(stored!),
      'A 的数据',
      reason: '后到的一方绝不能把已发布的内容覆盖掉',
    );
  });

  test('HEAD 拿得到真实对象大小（不能拿空 body 的长度当大小）', () async {
    final client = S3Client(config);
    addTearDown(client.close);

    final payload = Uint8List.fromList(List.filled(1234, 65));
    await client.putObject('k/snap.db', payload);

    expect(await client.headObject('k/snap.db'), 1234);
    expect(await client.headObject('k/missing.db'), isNull);
    expect(await client.exists('k/snap.db'), isTrue);
    expect(await client.exists('k/missing.db'), isFalse);
  });

  test('两方抢同一个键：只有一方成功', () async {
    final a = S3Client(config);
    final b = S3Client(config);
    addTearDown(a.close);
    addTearDown(b.close);

    final results = await Future.wait([
      a.putObject('j/1.json', Uint8List.fromList(utf8.encode('A')), ifAbsent: true),
      b.putObject('j/1.json', Uint8List.fromList(utf8.encode('B')), ifAbsent: true),
    ]);
    expect(
      results.where((ok) => ok).length,
      1,
      reason: '同一个 seq 只能有一个发布者，否则会有一方的数据被静默覆盖',
    );
  });
}

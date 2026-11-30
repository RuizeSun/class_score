import 'dart:convert';

import 'package:class_score/services/sync/s3_client.dart';
import 'package:class_score/services/sync/s3_signer.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_paths.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SigV4', () {
    // AWS 官方文档「派生签名密钥」示例的固定向量。
    test('签名密钥派生结果稳定（AWS 文档冷启动向量）', () {
      final signer = AwsSignatureV4(
        accessKey: 'AKIDEXAMPLE',
        secretKey: 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY',
        region: 'us-east-1',
        service: 'iam',
        clock: () => DateTime.utc(2015, 8, 30, 12, 36, 0),
      );
      final headers = signer.sign(
        method: 'GET',
        canonicalUri: '/',
        headers: {'host': 'example.amazonaws.com'},
      );
      // 同一输入必须永远得到同一签名（顺序、编码、大小写任一变动都会改结果）。
      final again = signer.sign(
        method: 'GET',
        canonicalUri: '/',
        headers: {'host': 'example.amazonaws.com'},
      );
      expect(headers['Authorization'], again['Authorization']);
      expect(headers['x-amz-date'], '20150830T123600Z');
      expect(headers['Authorization'], contains('AWS4-HMAC-SHA256'));
      expect(headers['Authorization'], contains('Credential=AKIDEXAMPLE/20150830/us-east-1/iam/aws4_request'));
      expect(headers['Authorization'], contains('SignedHeaders=host;x-amz-content-sha256;x-amz-date'));
    });

    test('查询串必须按编码后的值排序与编码', () {
      // 这条对应栽过的坑：只排键不编码值，服务端一定回 SignatureDoesNotMatch。
      final query = AwsSignatureV4.canonicalQueryOf({
        'prefix': 'a/b c',
        'list-type': '2',
        'max-keys': '1',
      });
      expect(query, 'list-type=2&max-keys=1&prefix=a%2Fb%20c');
    });

    test('空查询串不产生多余的 &', () {
      expect(AwsSignatureV4.canonicalQueryOf({}), '');
    });

    test('路径按 S3 规则编码，但斜杠保留', () {
      expect(
        AwsSignatureV4.encodePath('/bucket/a b/c+d.json'),
        '/bucket/a%20b/c%2Bd.json',
      );
      expect(
        AwsSignatureV4.uriEncodeComponent('a~b_c-d.e'),
        'a~b_c-d.e',
      );
    });
  });

  group('对象键', () {
    SyncConfig config({String prefix = ''}) => SyncConfig(
      endpoint: 'https://s3.example.com',
      bucket: 'b',
      region: 'us-east-1',
      prefix: prefix,
      pathStyle: true,
      accessKey: 'a',
      secretKey: 's',
      spaceId: 'class_score',
    );

    test('无前缀时的根目录', () {
      final paths = SyncPaths(config());
      expect(paths.root, 'class_score-sync/class_score/');
      expect(paths.metaKey, 'class_score-sync/class_score/meta/latest.json');
      expect(
        paths.journalKey(7),
        'class_score-sync/class_score/journal/000000000007.json',
      );
    });

    test('前缀两侧的斜杠被归一化，不会出现 //', () {
      final paths = SyncPaths(config(prefix: '/teacher/a/'));
      expect(paths.root, 'teacher/a/class_score-sync/class_score/');
      expect(paths.root.contains('//'), isFalse);
    });

    test('seq 从键里可逆还原', () {
      final paths = SyncPaths(config());
      expect(SyncPaths.seqOf(paths.journalKey(12345)), 12345);
      expect(SyncPaths.seqOf(paths.metaKey), isNull);
    });

    test('快照键能取回设备号', () {
      final paths = SyncPaths(config());
      final key = paths.snapshotKey('abc123', 'xyz', manifest: false);
      expect(SyncPaths.deviceOf(key), 'abc123');
      expect(key.endsWith('.db'), isTrue);
    });
  });

  group('ListObjectsV2 解析', () {
    test('取出 Key / Size / LastModified', () {
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult>
  <Name>bucket</Name>
  <Contents>
    <Key>class_score-sync/class_score/journal/000000000001.json</Key>
    <LastModified>2026-11-29T10:00:00.000Z</LastModified>
    <Size>42</Size>
  </Contents>
  <Contents>
    <Key>class_score-sync/class_score/journal/000000000002.json</Key>
    <Size>88</Size>
  </Contents>
  <IsTruncated>false</IsTruncated>
</ListBucketResult>''';
      final objects = S3Client.parseListObjects(xml);
      expect(objects, hasLength(2));
      expect(objects.first.key, endsWith('000000000001.json'));
      expect(objects.first.size, 42);
      expect(objects.last.size, 88);
    });

    test('空桶返回空列表', () {
      expect(S3Client.parseListObjects('<ListBucketResult></ListBucketResult>'), isEmpty);
    });
  });

  group('批次序列化', () {
    test('往返不丢字段', () {
      final batch = SyncBatch(
        seq: 9,
        sourceDevice: 'dev',
        originTime: 123,
        events: [
          SyncEvent(
            table: 'students',
            uid: 'u1',
            op: SyncOp.insert,
            row: {'id': 3, 'name': '张三', 'group_uid': 'g1'},
          ),
          SyncEvent(table: 'students', uid: 'u2', op: SyncOp.delete),
        ],
        appVersion: '1.6.4+25',
        dbVersion: 11,
      );
      final back = SyncBatch.fromJson(
        jsonDecode(jsonEncode(batch.toJson())) as Map<String, dynamic>,
      );
      expect(back!.seq, 9);
      expect(back.events, hasLength(2));
      expect(back.events.first.row!['name'], '张三');
      expect(back.events.last.op, SyncOp.delete);
      expect(back.events.last.row, isNull);
    });

    test('坏条目被跳过而不是整批失败', () {
      final back = SyncBatch.fromJson({
        'seq': 1,
        'sourceDevice': 'd',
        'originTime': 0,
        'events': [
          {'t': 'students', 'uid': 'ok', 'op': 'insert'},
          {'nope': true},
          'not-a-map',
        ],
      });
      expect(back!.events, hasLength(1));
    });
  });

  group('状态文案', () {
    test('关闭时说人话，不显示同步时间', () {
      expect(const SyncState().summary, '同步已关闭，数据只保存在本机');
    });

    test('失败时带出真实原因，不吞成「网络错误」', () {
      const state = SyncState(phase: SyncPhase.error, lastError: 'HTTP 403');
      expect(state.summary, contains('HTTP 403'));
    });

    test('刚刚同步', () {
      final state = SyncState(phase: SyncPhase.idle, lastSyncAt: DateTime.now());
      expect(state.summary, '刚刚同步');
    });
  });

  group('配置', () {
    test('凭据在展示串里被掩码', () {
      const config = SyncConfig(
        endpoint: 'https://s3.example.com',
        bucket: 'b',
        region: 'auto',
        prefix: '',
        pathStyle: true,
        accessKey: 'AKIAEXAMPLE1234',
        secretKey: 'secret',
        spaceId: 'class_score',
      );
      expect(config.maskedAccessKey, 'AKIA****34');
      expect(config.maskedAccessKey.contains('EXAMPLE1234'), isFalse);
      expect(config.toString().contains('secret'), isFalse);
    });

    test('序列化往返', () {
      const config = SyncConfig(
        endpoint: 'https://e',
        bucket: 'b',
        region: 'r',
        prefix: 'p',
        pathStyle: false,
        accessKey: 'a',
        secretKey: 's',
        spaceId: 'sp',
      );
      final back = SyncConfig.decodeSecret(config.encodeSecret());
      expect(back.endpoint, 'https://e');
      expect(back.pathStyle, isFalse);
      expect(back.spaceId, 'sp');
    });
  });
}

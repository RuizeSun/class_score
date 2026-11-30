import 'package:class_score/services/sync/sync_config_file.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 凭据文件的往返与防篡改（纯逻辑，不碰数据库、不联网）。
void main() {
  const config = SyncConfig(
    endpoint: 'https://s3.example.com',
    bucket: 'my-bucket',
    region: 'auto',
    prefix: 'p1',
    pathStyle: true,
    accessKey: 'AKIAEXAMPLE',
    secretKey: 'top-secret',
    spaceId: 'class_score',
  );

  test('明文导出：不含口令也能读回，且文件里标明未加密', () async {
    final text = await SyncConfigFile.encode(config);
    expect(text, contains('"encrypted": false'));
    expect(text, contains('AKIAEXAMPLE'));
    final back = await SyncConfigFile.decode(text);
    expect(back.bucket, config.bucket);
    expect(back.secretKey, config.secretKey);
    expect(back.prefix, config.prefix);
  });

  test('加密导出：文件里看不到密钥，口令正确才能读回', () async {
    // 测试里把迭代次数压到最低：12 万次在单测里没有意义，只验证流程。
    final text = await SyncConfigFile.encode(
      config,
      password: 'correct horse',
      iterations: 100,
    );
    expect(text, contains('"encrypted": true'));
    expect(text, isNot(contains('AKIAEXAMPLE')), reason: '密钥不能明文落盘');
    expect(text, isNot(contains('top-secret')));
    final back = await SyncConfigFile.decode(text, password: 'correct horse');
    expect(back.accessKey, 'AKIAEXAMPLE');
    expect(back.secretKey, 'top-secret');
  });

  test('加密文件给错口令：报可读错误，不抛底层异常', () async {
    final text = await SyncConfigFile.encode(
      config,
      password: 'right one',
      iterations: 100,
    );
    await expectLater(
      SyncConfigFile.decode(text, password: 'wrong one'),
      throwsA(isA<SyncConfigFileException>()),
    );
  });

  test('加密文件不给口令：提示需要口令', () async {
    final text = await SyncConfigFile.encode(
      config,
      password: 'pwd',
      iterations: 100,
    );
    await expectLater(
      SyncConfigFile.decode(text),
      throwsA(
        isA<SyncConfigFileException>().having(
          (e) => e.message,
          'message',
          contains('口令'),
        ),
      ),
    );
  });

  test('密文被改一个字节就解不开（GCM 认证标签生效）', () async {
    final text = await SyncConfigFile.encode(
      config,
      password: 'pwd',
      iterations: 100,
    );
    final tampered = text.replaceFirst(RegExp(r'"data": "[A-Za-z0-9+/=]'), '"data": "A');
    expect(tampered, isNot(text), reason: '确实改到了 data 字段');
    await expectLater(
      SyncConfigFile.decode(tampered, password: 'pwd'),
      throwsA(isA<SyncConfigFileException>()),
    );
  });

  test('别的 JSON 会被明确拒绝，而不是当成配置读', () async {
    await expectLater(
      SyncConfigFile.decode('{"groups": []}'),
      throwsA(isA<SyncConfigFileException>()),
    );
    await expectLater(
      SyncConfigFile.decode('not json'),
      throwsA(isA<SyncConfigFileException>()),
    );
  });

  test('配置不完整：导入直接拒绝，不留下半个配置', () async {
    const broken = SyncConfig(
      endpoint: '',
      bucket: '',
      region: 'auto',
      prefix: '',
      pathStyle: true,
      accessKey: '',
      secretKey: '',
      spaceId: 'class_score',
    );
    final text = await SyncConfigFile.encode(broken);
    await expectLater(
      SyncConfigFile.decode(text),
      throwsA(isA<SyncConfigFileException>()),
    );
  });

  test('两次加密同一份配置得到不同密文（salt/nonce 不复用）', () async {
    final a = await SyncConfigFile.encode(config, password: 'p', iterations: 50);
    final b = await SyncConfigFile.encode(config, password: 'p', iterations: 50);
    expect(a, isNot(b));
  });
}

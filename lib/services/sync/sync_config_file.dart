import 'dart:math';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

import 'sync_models.dart';

/// 同步凭据文件（导出 / 导入）。
///
/// 目的：换机、重装、给同事配同一台存储时，不必手抄四个字段。
///
/// 三条约束：
/// 1. **默认加密**。文件里装的是 Access Key / Secret Key，明文落在桌面或
///    网盘上就等于把桶交出去。加密用 AES-256-GCM，密钥由口令经
///    PBKDF2-HMAC-SHA256 派生（每次导出新随机 salt + nonce）。
/// 2. **明文导出必须用户显式确认**，且文件里带 `encrypted: false` 标记，
///    导入端据此判断要不要口令——不做「猜」。
/// 3. 口令与明文**绝不进日志**：本类不打印任何配置内容，
///    出错时只报「口令不对 / 文件损坏」这种不含数据错误的结论。
///
/// 为什么加 AES-GCM 而不是只做混淆：GCM 自带认证标签，文件被改一个字节
/// 解出来就是校验失败，而不是「解出一份看起来正常但少了一个字符的密钥」
/// ——后者只会表现为「同步一直连不上」，排查代价远高于直接报错。
class SyncConfigFile {
  SyncConfigFile._();

  /// 文件格式标记：导入时先认它，防止用户把别的 JSON 拖进来。
  static const String formatId = 'class_score.sync-config';

  static const int formatVersion = 1;

  /// PBKDF2 迭代次数。
  ///
  /// 定 12 万的理由：一次性操作用户等得起（后台 isolate 里约 1 秒级），
  /// 但对拿到文件后暴力猜测的人来说是实打实的成本。写进文件里而不是硬读
  /// 常量，是为了将来调高时老文件仍然能打开。
  static const int defaultIterations = 120000;

  /// 口令最短长度：太短的口令配上 PBKDF2 也只是形式上的保护。
  static const int minPasswordLength = 6;

  /// 迭代次数的上限。
  ///
  /// 迭代次数是**从文件里读**的（为了将来调高时老文件还能开）。这带来一个
  /// 真实的拒绝服务面：文件里写 iterations: 100000000，导入时就会在后台
  /// isolate 里跑上几个小时，软件看着像死了。正常文件不超过 12 万，
  /// 给到 400 万（约 30 倍余量、单次仍在 10 秒内）已经足够宽松。
  static const int maxIterations = 4000000;

  /// 配置文件体积上限：一份配置（含密文）也就几 KB。
  /// 超过这个量说明用户选错了文件，直接拒绝，不要先去 decode 一个 100MB 的东西。
  static const int maxFileBytes = 1024 * 1024;

  /// 建议的文件名（导出对话框的默认值）。
  static String suggestedFileName([DateTime? now]) {
    final at = now ?? DateTime.now();
    final stamp = at.toIso8601String().split('T').first;
    return 'class_score-sync-$stamp.json';
  }

  /// 生成文件内容（不落盘，方便单测）。
  ///
  /// [password] 为空 = 明文导出；非空 = AES-256-GCM 加密。
  /// 加密派生与加解密都在后台 isolate 里跑（见 [HeavyCompute] 的同类取舍）：
  /// PBKDF2 十二万次在 UI isolate 上会明显卡一下，而这正是用户点完按钮
  /// 「窗口没反应」的时刻。
  static Future<String> encode(
    SyncConfig config, {
    String? password,
    int iterations = defaultIterations,
  }) async {
    final payload = config.encodeSecret();
    final head = <String, Object?>{
      'format': formatId,
      'version': formatVersion,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'spaceId': config.spaceId,
    };
    if (password == null || password.isEmpty) {
      return const JsonEncoder.withIndent('  ').convert({
        ...head,
        'encrypted': false,
        'config': jsonDecode(payload),
      });
    }
    final sealed = await compute(
      _sealEntry,
      _CryptRequest(
        password: password,
        plainText: payload,
        iterations: iterations,
      ),
    );
    return const JsonEncoder.withIndent('  ').convert({
      ...head,
      'encrypted': true,
      'cipher': sealed.toJson(),
    });
  }

  /// 解析文件内容。
  ///
  /// 加密文件必须给对口令，否则抛 [SyncConfigFileException]；
  /// 明文文件给了口令也不报错（口令会被忽略）。
  static Future<SyncConfig> decode(
    String content, {
    String? password,
  }) async {
    if (content.length > maxFileBytes) {
      throw const SyncConfigFileException('文件太大，这不像是同步配置文件');
    }
    Object? raw;
    try {
      raw = jsonDecode(content);
    } catch (_) {
      throw const SyncConfigFileException('这不是有效的配置文件（JSON 解析失败）');
    }
    if (raw is! Map) {
      throw const SyncConfigFileException('配置文件内容不是对象');
    }
    final map = Map<String, Object?>.from(raw);
    if (map['format'] != formatId) {
      throw const SyncConfigFileException('这不是本程序的同步配置文件');
    }
    final version = map['version'];
    if (version is! int || version > formatVersion) {
      throw const SyncConfigFileException('配置文件来自更新的版本，请先升级程序');
    }

    final String plain;
    if (map['encrypted'] == true) {
      final cipher = map['cipher'];
      if (cipher is! Map) {
        throw const SyncConfigFileException('加密段缺失，文件可能已损坏');
      }
      if (password == null || password.isEmpty) {
        throw const SyncConfigFileException('这个文件是加密的，需要输入口令');
      }
      final sealed = SealedConfig.fromJson(Map<String, Object?>.from(cipher));
      if (sealed.iterations > maxIterations) {
        throw const SyncConfigFileException('文件里的加密参数异常，已拒绝处理');
      }
      try {
        plain = await compute(
          _openEntry,
          _CryptRequest(
            password: password,
            plainText: '',
            iterations: sealed.iterations,
            sealed: sealed,
          ),
        );
      } on _BadPasswordOrCorrupt catch (error) {
        // 不要区分「口令错」与「文件损坏」：GCM 校验失败本来就无法区分，
        // 而给出精确原因只会帮到拿文件暴力猜测的人。
        throw SyncConfigFileException(error.message);
      }
    } else {
      final config = map['config'];
      if (config is! Map) {
        throw const SyncConfigFileException('配置文件里没有内容');
      }
      plain = jsonEncode(config);
    }

    SyncConfig parsed;
    try {
      parsed = SyncConfig.decodeSecret(plain);
    } catch (_) {
      throw const SyncConfigFileException('配置内容无法解析');
    }
    if (!parsed.isComplete) {
      throw const SyncConfigFileException('配置不完整（缺少端点 / 桶 / 密钥）');
    }
    return parsed;
  }

  /// 一键导出到用户选定的路径。返回实际写入的路径。
  static Future<String> exportToFile(
    SyncConfig config, {
    required String path,
    String? password,
  }) async {
    final content = await encode(config, password: password);
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  /// 一键从文件导入（读文件 + 解析）。
  static Future<SyncConfig> importFromFile(
    String path, {
    String? password,
  }) async {
    final file = File(path);
    if (!await file.exists()) {
      throw const SyncConfigFileException('文件不存在或已被移动');
    }
    // 先看体积再读：误选了一个几百 MB 的文件时，readAsString 会先把内存吃满。
    try {
      final length = await file.length();
      if (length > maxFileBytes) {
        throw const SyncConfigFileException('文件太大，这不像是同步配置文件');
      }
    } on SyncConfigFileException {
      rethrow;
    } catch (error) {
      throw const SyncConfigFileException('文件读取失败（可能没有权限）');
    }
    String content;
    try {
      content = await file.readAsString();
    } catch (error) {
      throw const SyncConfigFileException('文件读取失败（可能没有权限）');
    }
    return decode(content, password: password);
  }
}

/// 凭据文件相关的可读错误。
///
/// 单独一个类型是为了让界面能把「口令错 / 文件不是本程序的」原样告诉用户，
/// 而不是把底层异常（含调用栈）摊在对话框里。
class SyncConfigFileException implements Exception {
  const SyncConfigFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 加密后的三段：salt（派生用）、nonce（GCM 用）、密文（含认证标签）。
///
/// 全部 base64：文件是给人看 / 传的 JSON，二进制只能 base64。
@immutable
class SealedConfig {
  const SealedConfig({
    required this.salt,
    required this.nonce,
    required this.cipherText,
    required this.iterations,
  });

  final String salt;
  final String nonce;
  final String cipherText;
  final int iterations;

  static const String algorithm = 'AES-256-GCM';
  static const String kdf = 'PBKDF2-HMAC-SHA256';

  Map<String, Object?> toJson() => {
    'alg': algorithm,
    'kdf': kdf,
    'iterations': iterations,
    'salt': salt,
    'nonce': nonce,
    'data': cipherText,
  };

  static SealedConfig fromJson(Map<String, Object?> json) {
    final salt = json['salt'];
    final nonce = json['nonce'];
    final data = json['data'];
    final iterations = json['iterations'];
    // 密文长度也要有上限：base64 解一个几百 MB 的串同样是内存炸弹，
    // 而一份真实配置的密文只有几百字节。
    if (data is String && data.length > 1024 * 1024) {
      throw const SyncConfigFileException('加密段异常膨胀，已拒绝处理');
    }
    if (salt is! String || nonce is! String || data is! String) {
      throw const SyncConfigFileException('加密段字段缺失，文件可能已损坏');
    }
    if (json['alg'] != algorithm || json['kdf'] != kdf) {
      throw const SyncConfigFileException('不支持的加密算法，请升级程序');
    }
    return SealedConfig(
      salt: salt,
      nonce: nonce,
      cipherText: data,
      iterations: iterations is int && iterations > 0
          ? iterations
          : SyncConfigFile.defaultIterations,
    );
  }
}

/// 跨 isolate 的入参（compute 只能传可序列化的东西）。
class _CryptRequest {
  const _CryptRequest({
    required this.password,
    required this.plainText,
    required this.iterations,
    this.sealed,
  });

  final String password;
  final String plainText;
  final int iterations;
  final SealedConfig? sealed;
}

/// 解密失败（口令不对或文件被改）。
class _BadPasswordOrCorrupt implements Exception {
  const _BadPasswordOrCorrupt(this.message);

  final String message;
}

/// 加密入口（顶层函数，compute 要求）。
SealedConfig _sealEntry(_CryptRequest request) {
  final salt = _randomBytes(16);
  final nonce = _randomBytes(12);
  final key = _deriveKey(request.password, salt, request.iterations);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(KeyParameter(key), 128, nonce, _aad),
    );
  final sealed = cipher.process(
    Uint8List.fromList(utf8.encode(request.plainText)),
  );
  return SealedConfig(
    salt: base64Encode(salt),
    nonce: base64Encode(nonce),
    cipherText: base64Encode(sealed),
    iterations: request.iterations,
  );
}

/// 解密入口（顶层函数，compute 要求）。
String _openEntry(_CryptRequest request) {
  final sealed = request.sealed;
  if (sealed == null) {
    throw const _BadPasswordOrCorrupt('加密段缺失');
  }
  final Uint8List salt;
  final Uint8List nonce;
  final Uint8List data;
  try {
    salt = base64Decode(sealed.salt);
    nonce = base64Decode(sealed.nonce);
    data = base64Decode(sealed.cipherText);
  } catch (_) {
    throw const _BadPasswordOrCorrupt('文件格式损坏');
  }
  final key = _deriveKey(request.password, salt, sealed.iterations);
  try {
    final cipher = GCMBlockCipher(AESEngine())
      ..init(false, AEADParameters(KeyParameter(key), 128, nonce, _aad));
    final plain = cipher.process(data);
    return utf8.decode(plain);
  } on InvalidCipherTextException {
    throw const _BadPasswordOrCorrupt('口令不正确，或文件已损坏');
  } on ArgumentError {
    throw const _BadPasswordOrCorrupt('口令不正确，或文件已损坏');
  }
}

/// 附加认证数据：把「这是本程序的什么文件」绑进 GCM 标签，
/// 换到别的用途上就解不开。
final Uint8List _aad = Uint8List.fromList(
  utf8.encode(SyncConfigFile.formatId),
);

/// PBKDF2-HMAC-SHA256 → 32 字节（AES-256 的密钥长度）。
Uint8List _deriveKey(String password, Uint8List salt, int iterations) {
  final derivator = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
    ..init(Pbkdf2Parameters(salt, iterations, 32));
  return derivator.process(Uint8List.fromList(utf8.encode(password)));
}

/// 真随机（不是 Random()）：salt / nonce 重复等于把两次加密的密钥流对齐。
Uint8List _randomBytes(int length) {
  final random = FortunaRandom();
  final seed = Uint8List(32);
  final source = Random.secure();
  for (var i = 0; i < seed.length; i++) {
    seed[i] = source.nextInt(256);
  }
  random.seed(KeyParameter(seed));
  return random.nextBytes(length);
}

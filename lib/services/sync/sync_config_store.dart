import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart' as pffi;
import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart';
// win32 自己也导出了同名的 calloc / ffi.nullptr，会和 package:ffi 撞名字，
// 所以这里两边的符号都加前缀引用。

import '../../database/database_helper.dart';
import 'sync_models.dart';

/// 同步配置的持久化与凭据加密。
///
/// 设计取舍：
/// 1. 配置整段存 app_settings 的一个键里（sync_config），**只存密文**；
///    密钥用 Windows DPAPI（当前用户作用域）加密——同一台机器的同一账户才能
///    解开，换个账户登录读到的只是乱码，也就不会泄露。
/// 2. 非 Windows（只在测试里出现）退化为明文并打前缀标记，避免测试无法跑；
///    应用本身只发 Windows，不影响线上安全。
/// 3. 密钥永不写日志：本类不打印任何解出的明文，SyncConfig 的 mask 也已脱敏。
class SyncConfigStore {
  SyncConfigStore._();

  static final SyncConfigStore instance = SyncConfigStore._();

  static const String configKey = 'sync_config';
  static const String enabledKey = 'sync_enabled';

  /// 是否用 DPAPI 加密。测试可关掉，避免 CI 依赖 crypt32。
  @visibleForTesting
  static bool useDpapi = true;

  /// 测试注入点：指向一个临时文件而不是 app_settings。
  ///
  /// 端到端用例会真的往对象存储里写东西，那份凭据不该留在仓库里，
  /// 所以测试从环境变量或本地文件读配置，代码里不出现任何密钥。
  @visibleForTesting
  static String? fileOverride;

  Future<SyncConfig?> load() async {
    final raw = await _readRaw();
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = raw.startsWith(_dpapiPrefix)
          ? _unprotect(raw.substring(_dpapiPrefix.length))
          : raw;
      if (decoded == null) return null;
      return SyncConfig.decodeSecret(decoded);
    } catch (error) {
      debugPrint('读取同步配置失败（按未配置处理）：$error');
      return null;
    }
  }

  Future<void> save(SyncConfig config) async {
    final plain = config.encodeSecret();
    final stored = _canProtect ? '$_dpapiPrefix${_protect(plain)}' : plain;
    final path = fileOverride;
    if (path != null) {
      await File(path).writeAsString(stored);
      return;
    }
    await DatabaseHelper.instance.setSetting(configKey, stored);
  }

  /// 读原始存储串（测试指向文件，避免把真实凭据写进仓库或用户的库）。
  Future<String?> _readRaw() async {
    final path = fileOverride;
    if (path != null) {
      final file = File(path);
      return await file.exists() ? file.readAsString() : null;
    }
    return DatabaseHelper.instance.getSetting(configKey);
  }

  Future<void> clear() async {
    await DatabaseHelper.instance.setSetting(configKey, '');
    await DatabaseHelper.instance.setSetting(enabledKey, 'false');
  }

  Future<bool> isEnabled() async {
    final value = await DatabaseHelper.instance.getSetting(enabledKey);
    return value == 'true';
  }

  Future<void> setEnabled(bool enabled) async {
    await DatabaseHelper.instance.setSetting(
      enabledKey,
      enabled ? 'true' : 'false',
    );
  }

  static const String _dpapiPrefix = 'dpapi:';

  static bool get _canProtect => useDpapi && Platform.isWindows;

  // ---- DPAPI ----

  /// 加密并返回 base64。失败时抛异常——**绝不在失败时静默存明文**。
  String _protect(String plain) {
    final bytes = Uint8List.fromList(utf8.encode(plain));
    return base64Encode(_dpapiCall(bytes, protect: true));
  }

  String? _unprotect(String base64Text) {
    try {
      final bytes = base64Decode(base64Text);
      return utf8.decode(_dpapiCall(bytes, protect: false));
    } catch (error) {
      debugPrint('解密同步配置失败（可能换了 Windows 账户）：$error');
      return null;
    }
  }

  /// 调 CryptProtectData / CryptUnprotectData 一次。
  ///
  /// 两个 API 的入参 / 出参结构相同（DATA_BLOB in → DATA_BLOB out），
  /// 只有 CryptUnprotectData 多一个描述串出参，所以分开调用。
  ///
  /// 注意 try/finally：LocalFree 必须执行，否则 DPAPI 分配的输出缓冲会一直
  /// 占着——同步频繁读写配置时会稳定泄漏。
  Uint8List _dpapiCall(Uint8List input, {required bool protect}) {
    final inBlob = pffi.calloc<CRYPT_INTEGER_BLOB>();
    final outBlob = pffi.calloc<CRYPT_INTEGER_BLOB>();
    final inputBuffer = pffi.calloc<ffi.Uint8>(input.isEmpty ? 1 : input.length);
    try {
      for (var i = 0; i < input.length; i++) {
        inputBuffer[i] = input[i];
      }
      inBlob.ref.cbData = input.length;
      inBlob.ref.pbData = inputBuffer;

      final ok = protect
          ? CryptProtectData(
              inBlob,
              ffi.nullptr,
              ffi.nullptr,
              ffi.nullptr,
              ffi.nullptr,
              0,
              outBlob,
            )
          : CryptUnprotectData(
              inBlob,
              ffi.nullptr,
              ffi.nullptr,
              ffi.nullptr,
              ffi.nullptr,
              0,
              outBlob,
            );
      if (ok == 0) {
        final label = protect ? '加密' : '解密';
        throw StateError('DPAPI $label失败（GetLastError=${GetLastError()}）');
      }
      final size = outBlob.ref.cbData;
      final pointer = outBlob.ref.pbData;
      final result = Uint8List(size);
      for (var i = 0; i < size; i++) {
        result[i] = pointer[i];
      }
      return result;
    } finally {
      if (outBlob.ref.pbData != ffi.nullptr) {
        LocalFree(outBlob.ref.pbData.cast());
      }
      pffi.calloc.free(inputBuffer);
      pffi.calloc.free(inBlob);
      pffi.calloc.free(outBlob);
    }
  }
}
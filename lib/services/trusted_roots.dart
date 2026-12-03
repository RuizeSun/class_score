import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;

/// 复用的可信根证书集合（系统根 + 内置 Mozilla 根）。
///
/// 为什么需要它：`dart:io` 在 Windows 上**只信系统根证书库**
/// （见 SDK 的 `runtime/bin/security_context_win.cc`：它把
/// `Cert:\LocalMachine\Root` / `TrustedPeople` 里的证书读进 BoringSSL 的
/// 信任库），完全不看 Mozilla 列表。教室一体机这类常年不更新的 Windows 10，
/// 系统根证书库可能缺 2023 之后新签发的根（TrustAsia DV TLS RSA CA 2024、
/// ISRG Root、Sectigo E46 等），于是浏览器能打开 Gitee / GitHub、程序却抛
/// `HandshakeException: Handshake error in client`。
///
/// 兜底策略：先按系统根正常握手；只有**握手因证书校验失败而失败**时，才用
/// 「系统根 + 内置 Mozilla 根」再试一次。既修好了旧机器，又不会降低安全边界
/// （内置列表是公开、可信的根，不是「放过任意证书」）。
class TrustedRoots {
  TrustedRoots._();

  /// 内置 Mozilla 根证书包（PEM，随安装包一起发布）。
  static const String bundleAsset = 'assets/cacert.pem';

  static SecurityContext? _merged;
  static Future<SecurityContext?>? _loading;

  /// 取「系统根 + 内置根」的上下文；加载失败返回 null（调用方保持原行为）。
  static Future<SecurityContext?> merged() {
    final cached = _merged;
    if (cached != null) return Future.value(cached);
    return _loading ??= _load();
  }

  static Future<SecurityContext?> _load() async {
    try {
      final pem = await loadBundle();
      if (pem.trim().isEmpty) return null;
      final context = SecurityContext(withTrustedRoots: true);
      context.setTrustedCertificatesBytes(utf8.encode(pem));
      _merged = context;
      return context;
    } catch (_) {
      return null;
    } finally {
      _loading = null;
    }
  }

  /// 读取内置根证书包正文；测试可注入。
  static Future<String> Function() loadBundle =
      () => rootBundle.loadString(bundleAsset, cache: true);

  /// 仅供测试：清掉缓存并还原默认加载器。
  static void debugReset() {
    _merged = null;
    _loading = null;
    loadBundle = () => rootBundle.loadString(bundleAsset, cache: true);
  }
}

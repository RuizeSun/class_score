import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// AWS Signature V4（S3 用）。
///
/// 单独抽成纯函数是有原因的：签名错了的表现永远是 `403 SignatureDoesNotMatch`，
/// 从 HTTP 层 debug 极难定位。做成纯函数后可以拿 AWS 官方文档里的固定向量
/// 做单测（固定 clock，不联网），签名错会立刻在 CI 里暴露。
class AwsSignatureV4 {
  AwsSignatureV4({
    required this.accessKey,
    required this.secretKey,
    required this.region,
    required this.service,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final String accessKey;
  final String secretKey;
  final String region;
  final String service;
  final DateTime Function() _clock;

  /// 空 body 的 sha256（S3 要求 `x-amz-content-sha256` 必须存在）。
  static final String emptyPayloadHash = _sha256Hex(Uint8List(0));

  /// 生成需要附加到请求上的头（含 `Authorization`）。
  ///
  /// [canonicalUri] 必须是**已经编码好**的路径，如 `/bucket/a%20b.json`；
  /// [query] 的键值也必须已编码，函数只按字典序拼接。
  Map<String, String> sign({
    required String method,
    required String canonicalUri,
    Map<String, String> query = const {},
    required Map<String, String> headers,
    String? payloadHash,
  }) {
    final now = _clock().toUtc();
    final amzDate = _amzDate(now);
    final dateStamp = amzDate.substring(0, 8);
    final payload = payloadHash ?? emptyPayloadHash;

    final allHeaders = <String, String>{
      ...headers,
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payload,
    };

    // 规范化头：键转小写、trim、按字典序排列。
    final sortedKeys = allHeaders.keys.map((k) => k.toLowerCase()).toList()
      ..sort();
    final canonicalHeaders = sortedKeys
        .map((k) => '$k:${allHeaders[_findOriginal(allHeaders, k)]!.trim()}\n')
        .join();
    final signedHeaders = sortedKeys.join(';');

    final canonicalQuery = canonicalQueryOf(query);
    final canonicalRequest = [
      method.toUpperCase(),
      canonicalUri,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payload,
    ].join('\n');

    final scope = '$dateStamp/$region/$service/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      _sha256Hex(Uint8List.fromList(utf8.encode(canonicalRequest))),
    ].join('\n');

    final signingKey = _signingKey(dateStamp);
    final signature = Hmac(sha256, signingKey)
        .convert(utf8.encode(stringToSign))
        .toString();

    return {
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payload,
      'Authorization':
          'AWS4-HMAC-SHA256 Credential=$accessKey/$scope, '
          'SignedHeaders=$signedHeaders, Signature=$signature',
    };
  }

  /// 派生签名密钥：HMAC 链 `AWS4+secret -> date -> region -> service -> aws4_request`。
  /// 规范化查询串。
  ///
  /// 键与值**都必须百分号编码且按编码后的字节排序**——只排键不编码值是
  /// SigV4 最经典的坑：本地看起来一切正常，服务端一定回
  /// `SignatureDoesNotMatch`（本次实现即踩过，见 probe）。
  static String canonicalQueryOf(Map<String, String> query) {
    if (query.isEmpty) return '';
    final pairs = query.entries
        .map((e) => (
              uriEncodeComponent(e.key),
              uriEncodeComponent(e.value),
            ))
        .toList()
      ..sort((a, b) => a.$1.compareTo(b.$1));
    return pairs.map((p) => '${p.$1}=${p.$2}').join('&');
  }

  Uint8List _signingKey(String dateStamp) {
    final kSecret = utf8.encode('AWS4$secretKey');
    final kDate = Hmac(sha256, kSecret).convert(utf8.encode(dateStamp)).bytes;
    final kRegion = Hmac(sha256, kDate).convert(utf8.encode(region)).bytes;
    final kService = Hmac(sha256, kRegion).convert(utf8.encode(service)).bytes;
    final kSigning = Hmac(sha256, kService)
        .convert(utf8.encode('aws4_request'))
        .bytes;
    return Uint8List.fromList(kSigning);
  }

  static String _amzDate(DateTime utc) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${utc.year}${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }

  static String _findOriginal(Map<String, String> headers, String lower) {
    for (final key in headers.keys) {
      if (key.toLowerCase() == lower) return key;
    }
    return lower;
  }

  static String _sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

  /// 供调用方计算 body 哈希（上传前一次算好，既做签名也做完整性校验）。
  static String payloadHashOf(List<int> bytes) =>
      _sha256Hex(Uint8List.fromList(bytes));

  /// URI 编码：S3 要求除 `A-Za-z0-9-_.~/` 之外的字符全部百分号编码。
  static String encodePath(String path) {
    final segments = path.split('/');
    return segments.map(uriEncodeComponent).join('/');
  }

  static String uriEncodeComponent(String value) {
    const unreserved =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~';
    final buffer = StringBuffer();
    for (final byte in utf8.encode(value)) {
      final char = String.fromCharCode(byte);
      if (unreserved.contains(char)) {
        buffer.write(char);
      } else {
        buffer.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return buffer.toString();
  }
}
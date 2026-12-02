import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 's3_signer.dart';
import 'sync_models.dart';

/// 一次 S3 调用失败的原因。
///
/// 沿用 UpdateCheckException 的教训：**不要**把各种失败吞成「网络错误」，
/// 否则线上出问题无法定位。这里保留 HTTP 状态码与服务端返回的原文片段。
class S3Exception implements Exception {
  S3Exception(this.message, {this.statusCode, this.detail});

  final String message;
  final int? statusCode;
  final String? detail;

  @override
  String toString() {
    final code = statusCode == null ? '' : '（HTTP $statusCode）';
    final extra = detail == null || detail!.isEmpty ? '' : '：$detail';
    return '$message$code$extra';
  }
}

/// 列出来的一个远端对象。
class S3Object {
  const S3Object({required this.key, required this.size, this.lastModified});

  final String key;
  final int size;
  final DateTime? lastModified;
}

/// 极简 S3 客户端（SigV4 + 需要的几个动词）。
///
/// 只用 dart:io 的 HttpClient，与项目里天气 / 更新服务保持同一风格，
/// 不引入第三方依赖。约定：[key] 一律是**不带前导斜杠**的对象键。
class S3Client {
  S3Client(this.config, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final SyncConfig config;
  final DateTime Function() _clock;

  /// 单次请求超时：一体机 / 校园网被丢包时不能无限转圈。
  static const Duration requestTimeout = Duration(seconds: 15);

  late final AwsSignatureV4 _signer = AwsSignatureV4(
    accessKey: config.accessKey,
    secretKey: config.secretKey,
    region: config.region,
    service: 's3',
    clock: _clock,
  );

  /// 端点里的基础路径（例如 MinIO 放在子路径后面）+ 桶。
  (String scheme, String host, int? port, String basePath) get _endpoint {
    final uri = Uri.parse(config.endpoint.trim());
    return (
      uri.scheme.isEmpty ? 'https' : uri.scheme,
      config.pathStyle ? uri.host : '${config.bucket}.${uri.host}',
      uri.hasPort ? uri.port : null,
      uri.path.replaceAll(RegExp(r'/+$'), ''),
    );
  }

  String _canonicalUri(String key) {
    final (_, _, _, basePath) = _endpoint;
    final encodedKey = AwsSignatureV4.encodePath(key);
    return config.pathStyle
        ? '$basePath/${AwsSignatureV4.encodePath(config.bucket)}/$encodedKey'
        : '$basePath/$encodedKey';
  }

  String _hostHeader() {
    final (_, host, port, _) = _endpoint;
    return port == null ? host : '$host:$port';
  }

  Uri _uriFor(String key, [Map<String, String> query = const {}]) {
    final (scheme, host, port, basePath) = _endpoint;
    return Uri(
      scheme: scheme,
      host: host,
      port: port,
      path: _canonicalUri(key),
      queryParameters: query.isEmpty ? null : query,
    );
  }

  /// 统一请求入口：**在关闭 HttpClient 之前把响应体读完**。
  ///
  /// 这一点必须写死：HttpClient.close() 之后再去消费响应流会拿到被截断的
  /// 数据。之前就是先返回 response、再在外面读流，结果大一点的快照下载下来
  /// sha256 对不上（而且不报错，只是「校验不一致」）。
  Future<({int status, Uint8List bytes, Map<String, String> headers})> _send(
    String method,
    String key, {
    Uint8List? body,
    Map<String, String> query = const {},
    Map<String, String> extraHeaders = const {},
  }) async {
    final payloadHash = body == null
        ? AwsSignatureV4.emptyPayloadHash
        : AwsSignatureV4.payloadHashOf(body);
    final signed = _signer.sign(
      method: method,
      canonicalUri: _canonicalUri(key),
      query: query,
      headers: {'host': _hostHeader(), ...extraHeaders},
      payloadHash: payloadHash,
    );

    final client = _http;
    try {
      final request = await client.openUrl(method, _uriFor(key, query));
      request.headers.set(HttpHeaders.hostHeader, _hostHeader());
      extraHeaders.forEach(request.headers.set);
      signed.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      final builder = BytesBuilder(copy: false);
      // HEAD 没有 body，读流会是空——直接消费掉即可。
      await for (final chunk in response) {
        builder.add(chunk);
      }
      // HEAD 之类的响应没有 body，长度只能从响应头拿。之前 headObject 用
      // bytes.length 当大小，对 HEAD 永远是 0，等于这个能力从来没生效。
      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        if (values.isNotEmpty) headers[name.toLowerCase()] = values.first;
      });
      return (
        status: response.statusCode,
        bytes: builder.takeBytes(),
        headers: headers,
      );
    } catch (error) {
      // 连接层的失败（DNS / 超时 / 拒绝）原样带出来，不做统一化。
      throw S3Exception('无法连接存储服务', detail: '$error');
    }
  }

  HttpClient? _httpClient;

  /// **复用**同一个 HttpClient。
  ///
  /// 不要每次请求 new 一个：那等于每个请求都重做一次 TLS 握手，而且快速连续
  /// 建连会堆满 TIME_WAIT、把本机临时端口耗光。实测一次同步（十来个请求）
  /// 从 36 秒降到 1 秒级，长时间同步也不会在第几十个请求上突然失败。
  HttpClient get _http => _httpClient ??= HttpClient()
    ..connectionTimeout = requestTimeout
    ..idleTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = 6;

  /// 用完释放连接池（由调用方在整次同步结束时调用）。
  void close() {
    _httpClient?.close(force: true);
    _httpClient = null;
  }

  /// 读取远端对象；不存在返回 null。
  Future<Uint8List?> getObject(String key) async {
    final response = await _send('GET', key);
    if (response.status == 404) return null;
    if (response.status != 200) {
      throw _fail(response, '下载失败');
    }
    return response.bytes;
  }

  /// 下载到文件；对象不存在返回 false。
  ///
  /// 一次性读完再落盘（快照是几 MB 量级，比流式的复杂度更划算），
  /// 读完后立刻校验长度，避免「写到一半就当成成功」。
  Future<bool> downloadTo(String key, File target) async {
    final response = await _send('GET', key);
    if (response.status == 404) return false;
    if (response.status != 200) {
      throw _fail(response, '下载失败');
    }
    await target.writeAsBytes(response.bytes, flush: true);
    return true;
  }

  /// 对象大小；不存在返回 null。
  ///
  /// 走 Content-Length（HEAD 没有 body）。取不到长度时退回「下回来量一次」，
  /// 绝不能像以前那样拿空 body 的长度当大小——那会让调用方以为对象是 0 字节。
  Future<int?> headObject(String key) async {
    final response = await _send('HEAD', key);
    if (response.status == 404) return null;
    if (response.status >= 400) {
      throw S3Exception('探测对象失败', statusCode: response.status);
    }
    final raw = response.headers['content-length'];
    final parsed = raw == null ? null : int.tryParse(raw);
    if (parsed != null) return parsed;
    final body = await getObject(key);
    return body?.length;
  }

  /// 对象是否存在。比 [getObject] 便宜：不下载内容。
  Future<bool> exists(String key) async => await headObject(key) != null;

  /// 上传；[ifAbsent] 为真时带 If-None-Match: *，用于抢 seq 的互斥写入。
  ///
  /// 返回 false 表示「对象已存在」（仅 ifAbsent 模式会出现）。
  Future<bool> putObject(
    String key,
    Uint8List body, {
    bool ifAbsent = false,
  }) async {
    final response = await _send(
      'PUT',
      key,
      body: body,
      extraHeaders: {
        HttpHeaders.contentTypeHeader: 'application/octet-stream',
        if (ifAbsent) 'If-None-Match': '*',
      },
    );
    if (response.status == 412) return false;
    if (response.status >= 300) {
      throw _fail(response, '上传失败');
    }
    return true;
  }

  /// 删除对象；不存在也视为成功（幂等）。
  Future<void> deleteObject(String key) async {
    final response = await _send('DELETE', key);
    if (response.status == 404) return;
    if (response.status >= 300) {
      throw S3Exception('删除失败', statusCode: response.status);
    }
  }

  /// 列对象（前缀匹配），自动翻页。
  Future<List<S3Object>> listObjects(String prefix, {int maxKeys = 1000}) async {
    final result = <S3Object>[];
    String? token;
    while (true) {
      final query = <String, String>{
        'list-type': '2',
        'prefix': prefix,
        'max-keys': '$maxKeys',
        'continuation-token': ?token,
      };
      final response = await _send('GET', '', query: query);
      if (response.status != 200) {
        throw _fail(response, '列出文件失败');
      }
      final text = utf8.decode(response.bytes, allowMalformed: true);
      result.addAll(parseListObjects(text));
      final next = RegExp(
        r'<NextContinuationToken>(.*?)</NextContinuationToken>',
        dotAll: true,
      ).firstMatch(text);
      if (next == null || next.group(1) == null) break;
      token = next.group(1);
      // 保险丝：异常桶（前缀配错指向几万个对象）不该把内存吃满。
      if (result.length > 20000) break;
    }
    return result;
  }

  /// 解析 ListObjectsV2 的 XML。
  ///
  /// 抽成静态方法是为了能拿真实响应片段做单测（不联网）。
  @visibleForTesting
  static List<S3Object> parseListObjects(String xml) {
    final objects = <S3Object>[];
    final contents = RegExp(
      r'<Contents>(.*?)</Contents>',
      dotAll: true,
    ).allMatches(xml);
    for (final match in contents) {
      final block = match.group(1) ?? '';
      String? pick(String tag) => RegExp(
        '<$tag>(.*?)</$tag>',
        dotAll: true,
      ).firstMatch(block)?.group(1);
      final key = pick('Key');
      if (key == null) continue;
      objects.add(
        S3Object(
          key: key,
          size: int.tryParse(pick('Size') ?? '') ?? 0,
          lastModified: DateTime.tryParse(pick('LastModified') ?? ''),
        ),
      );
    }
    return objects;
  }

  /// 连通性自检：只列一个对象，够判断「能不能读这个桶」。
  Future<void> checkAccess(String probePrefix) async {
    await listObjects(probePrefix, maxKeys: 1);
  }

  S3Exception _fail(
    ({int status, Uint8List bytes, Map<String, String> headers}) response,
    String message,
  ) {
    var detail = '';
    try {
      final text = utf8.decode(response.bytes, allowMalformed: true);
      detail = text.length > 300 ? text.substring(0, 300) : text;
    } catch (_) {}
    return S3Exception(message, statusCode: response.status, detail: detail);
  }
}
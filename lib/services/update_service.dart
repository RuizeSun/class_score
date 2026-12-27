import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'backup_service.dart';
import 'heavy_compute.dart';
import 'tray_service.dart';
import 'trusted_roots.dart';

/// 更新包 / 版本信息的来源站点。
enum UpdateProvider {
  /// Gitee：`raw` 分支清单 + Release 附件，国内直连、不消耗 API 配额。
  gitee,

  /// GitHub：REST API 与 releases.atom 两级。
  github,
}

/// 检查更新时可选的来源偏好（设置页可选，默认自动）。
enum UpdateSourcePreference {
  /// 自动：优先上次成功的来源，另一个作为兜底（默认）。
  auto,

  /// 总是先试 Gitee，失败再试 GitHub。
  giteeFirst,

  /// 总是先试 GitHub，失败再试 Gitee。
  githubFirst,
}

/// 一次更新检查的结果。
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.tagName,
    required this.latestVersion,
    required this.releaseNotes,
    required this.downloadUrl,
    required this.assetSizeBytes,
    required this.expectedSha256,
    required this.updateAvailable,
    this.sourceLabel = '',
  });

  /// 本机安装的版本（pubspec version，不含 build 号）。
  final String currentVersion;

  /// GitHub Release 的原始 tag（可能是 v1.6.0）。
  final String tagName;

  /// 归一化后的最新版本号（去掉 v 前缀）。
  final String latestVersion;

  /// Release 备注（body），直接展示在弹窗里。
  final String releaseNotes;

  /// release.zip 附件的 browser_download_url。
  final String downloadUrl;

  /// release.zip 的字节数（未知为 0）。
  final int assetSizeBytes;

  /// Release 附件 release.zip.sha256 里声明的哈希（为空 = 没有校验文件，跳过校验）。
  final String expectedSha256;

  /// 最新版本是否比当前版本新。
  final bool updateAvailable;

  /// 这次结果来自哪个源（展示用，例如 “Gitee” / “GitHub”）。
  final String sourceLabel;
}

/// 上一次「安装更新」留给下一个进程的结论。
///
/// 更新脚本在旧进程退出之后才干活，成功/失败都没法再回到界面里；它把结论写在
/// `data/update_result.txt`，这里读出来（读一次即删）供启动时展示。
class UpdateResultNotice {
  const UpdateResultNotice({
    required this.status,
    required this.reason,
    required this.target,
    required this.logPath,
  });

  /// `failed`（复制/校验阶段出错）或 `rolled_back`（新版起来后立刻退出）。
  final String status;

  /// 人话原因（已压成单行）。
  final String reason;

  /// 本次想装上的版本号（如 1.7.5+31）。
  final String target;

  /// 更新脚本日志的落地路径（%TEMP%\class_score_update_last.log）。
  final String logPath;

  bool get isFailure => status != 'ok';
}

/// 检查更新失败的原因（直接展示给用户）。
///
/// 以前所有分支都返回 null、界面统一提示「网络错误」，导致「到底是断网、
/// 域名被拦、接口限流还是响应变了」完全看不出来。现在把每一步的真实原因
/// 带出来，并在 [UpdateService.checkForUpdate] 里逐条汇总。
class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 基于 GitHub Releases（主）+ Gitee（国内镜像）的自动更新服务。
///
/// 发版流程（见 .github/workflows/flutter.yml）：commit 首行 build: <版本> 推
/// main 后，CI 用版本号打 tag 创建 Release，并上传 release.zip（内容是
/// build/windows/x64/runner/Release 的全部文件）；随后 Gitee 镜像 job 把同一
/// 份产物发到 Gitee，并在 `update` 分支写 `latest.json` 清单。
///
/// 三个数据源，按用户偏好排序后逐个尝试：
/// 1. Gitee `update` 分支的 `latest.json`（国内直连、不吃 API 限流）；
/// 2. `api.github.com/.../releases/latest`（信息最全，可带 asset 大小）；
/// 3. `github.com/.../releases.atom`（只有 tag 与备注，附件地址按命名规则推出）。
///
/// 为什么必须多源：`api.github.com`、`github.com`、`gitee.com` 是三台不同服务，
/// 校园网 / 一体机常见「网页能开 github.com，api.github.com 被 RST 秒断」，
/// 而匿名调 Gitee API 会被 `403 Rate Limit Exceeded` 限流——所以 Gitee 侧只
/// 用 `raw` 的静态清单，绝不调 API。
class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();

  static const String repoOwner = 'RuizeSun';
  static const String repoName = 'class_score';

  /// Gitee 仓库（镜像），owner/repo 与 GitHub 保持一致。
  static const String giteeOwner = 'RuizeSun';
  static const String giteeRepo = 'class_score';

  static const String latestReleaseUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
  static const String releasesAtomUrl =
      'https://github.com/$repoOwner/$repoName/releases.atom';
  static const String releaseDownloadBase =
      'https://github.com/$repoOwner/$repoName/releases/download';

  /// Gitee 清单：`raw` 静态文件，匿名可读、不触发 API 限流。
  static const String giteeManifestUrl =
      'https://gitee.com/$giteeOwner/$giteeRepo/raw/update/latest.json';

  /// 单次请求超时：一体机 / 校园网里被丢包时也不能让界面无限转圈。
  static const Duration requestTimeout = Duration(seconds: 12);

  /// 记录上一次成功的来源，`auto` 偏好会优先复用（避免每次都等失败的超时）。
  static const String _lastGoodProviderKey = 'update_last_good_provider';

  /// 用户手动指定的来源顺序。
  static const String _sourcePreferenceKey = 'update_source_preference';

  /// 可注入的文本取用函数：默认真实网络请求，测试注入假响应以验证回退顺序。
  @visibleForTesting
  Future<String> Function(Uri uri)? textLoader;

  /// 读取 / 保存来源偏好与「上次可用源」的钩子；不注入则不持久化。
  @visibleForTesting
  Future<String?> Function(String key)? settingReader;
  @visibleForTesting
  Future<void> Function(String key, String value)? settingWriter;

  /// 接线到 app_settings（启动时调用一次；不接线则偏好只在本次运行内生效）。
  void bindSettings({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
  }) {
    settingReader = read;
    settingWriter = write;
  }

  /// 检查更新。任何一处失败都会抛 [UpdateCheckException] 并带上逐条原因，
  /// 由调用方原样展示（不要再改回「吞掉异常 + 统一网络错误」）。
  Future<UpdateCheckResult> checkForUpdate() async {
    final currentVersion = await this.currentVersion();
    if (currentVersion.isEmpty) {
      throw const UpdateCheckException('无法读取本机版本号');
    }
    final preference = await _readSourcePreference();
    return checkForVersion(currentVersion, preference: preference);
  }

  /// [checkForUpdate] 的纯逻辑部分（版本号与偏好由调用方给），便于单测。
  @visibleForTesting
  Future<UpdateCheckResult> checkForVersion(
    String currentVersion, {
    UpdateSourcePreference preference = UpdateSourcePreference.auto,
  }) async {
    final lastGood = await _readLastGoodProvider();
    final order = resolveSourceOrder(preference, lastGood);

    final failures = <String>[];
    for (final provider in order) {
      try {
        final result = provider == UpdateProvider.gitee
            ? await _checkViaGitee(currentVersion)
            : await _checkViaGithub(currentVersion);
        await _writeLastGoodProvider(provider);
        return result;
      } catch (error) {
        failures.add('${_providerLabel(provider)}：${_describe(error)}');
      }
    }
    throw UpdateCheckException(
      '检查更新失败，请检查网络后重试（已尝试 ${failures.length} 个数据源）'
      '——${failures.join('；')}',
    );
  }

  /// 计算实际尝试顺序。
  ///
  /// - 固定偏好：按 `giteeFirst` / `githubFirst` 排；
  /// - 自动：上次成功的源优先，其余兜底；没有历史则 Gitee 优先（国内环境更常见）。
  @visibleForTesting
  static List<UpdateProvider> resolveSourceOrder(
    UpdateSourcePreference preference,
    UpdateProvider? lastGood,
  ) {
    switch (preference) {
      case UpdateSourcePreference.giteeFirst:
        return const [UpdateProvider.gitee, UpdateProvider.github];
      case UpdateSourcePreference.githubFirst:
        return const [UpdateProvider.github, UpdateProvider.gitee];
      case UpdateSourcePreference.auto:
        if (lastGood == UpdateProvider.github) {
          return const [UpdateProvider.github, UpdateProvider.gitee];
        }
        return const [UpdateProvider.gitee, UpdateProvider.github];
    }
  }

  static String _providerLabel(UpdateProvider provider) =>
      provider == UpdateProvider.gitee ? 'Gitee' : 'GitHub';

  /// 读取本机安装的版本号（pubspec version，不含 build 号）；读不到返回空串。
  Future<String> currentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return info.version.trim();
    } catch (_) {
      return '';
    }
  }

  /// Gitee 清单（`latest.json`，由 CI 写入 update 分支）。
  Future<UpdateCheckResult> _checkViaGitee(String currentVersion) async {
    // 清单有 max-age=60 缓存：加时间戳确保拿到刚发布的版本。
    final url = '$giteeManifestUrl?_t=${DateTime.now().millisecondsSinceEpoch}';
    final body = await _get(url);
    final result = parseManifestJson(body, currentVersion);
    if (result == null) {
      throw const UpdateCheckException('清单无法解析（缺少 version？）');
    }
    return result;
  }

  /// GitHub：先 REST API，失败再退 atom。
  Future<UpdateCheckResult> _checkViaGithub(String currentVersion) async {
    try {
      final body =
          await _get(latestReleaseUrl, accept: 'application/vnd.github+json');
      final result = await parseLatestReleaseJson(body, currentVersion);
      if (result == null) {
        throw const UpdateCheckException('接口响应无法解析（没有 tag_name？）');
      }
      return result;
    } catch (apiError) {
      try {
        final body = await _get(releasesAtomUrl);
        final result = await parseLatestReleaseAtom(body, currentVersion);
        if (result != null) return result;
        throw const UpdateCheckException('订阅源无法解析（没有 entry？）');
      } catch (atomError) {
        throw UpdateCheckException(
          '${_describe(apiError)}；订阅源也失败：${_describe(atomError)}',
        );
      }
    }
  }

  /// 取回响应正文；非 200 与各类网络异常都转成带原因的 [UpdateCheckException]。
  ///
  /// 失败原因一律带上**具体域名**：一个数据源内部还有 api.github.com 与
  /// github.com 两个不同主机，只说「GitHub 失败」没法判断是哪台被拦。
  Future<String> _get(String url, {String? accept}) async {
    final loader = textLoader;
    if (loader != null) return loader(Uri.parse(url));

    final host = Uri.parse(url).host;
    final attempt = await _attempt(url, accept: accept);
    if (attempt.body != null) return attempt.body!;

    // 证书校验失败时，用「系统根 + 内置 Mozilla 根」再试一次。
    // Windows 10 一体机的系统根证书库常年不更新，缺 2023 年后新签发的根，
    // 表现就是浏览器能开 Gitee / GitHub、程序却 HandshakeException。
    Object error = attempt.error!;
    String? certificate = attempt.certificate;
    if (error is HandshakeException) {
      final fallbackContext = await TrustedRoots.merged();
      if (fallbackContext != null) {
        final retry = await _attempt(
          url,
          accept: accept,
          context: fallbackContext,
        );
        if (retry.body != null) {
          debugPrint('检查更新：$host 用内置根证书握手成功（说明系统根证书库偏旧）');
          return retry.body!;
        }
        if (retry.error is HandshakeException) {
          // 两套信任库都失败：保留后一次（用内置根）的证书信息，
          // 它才是「对方到底出示了什么」的准确答案。
          certificate = retry.certificate ?? certificate;
          error = retry.error!;
        }
      }
    }

    // 带上是哪台主机失败（api.github.com 与 github.com 是两台不同服务）；
    // 证书问题时再附上服务器实际出示的证书，便于判断是不是被中间人替换。
    final base = '$host：${_describe(error)}';
    final extra = (error is HandshakeException && certificate != null)
        ? '；服务器出示的证书：$certificate'
        : '';
    throw UpdateCheckException('$base$extra');
  }

  /// 单次请求：成功返回 body，失败把原始异常与「服务器出示的证书」一起带回。
  Future<({String? body, Object? error, String? certificate})> _attempt(
    String url, {
    String? accept,
    SecurityContext? context,
  }) async {
    final client = HttpClient(context: context)
      ..connectionTimeout = requestTimeout;
    // 握手失败时把服务器实际出示的证书留下来：BoringSSL 的报错只说「不受信任」，
    // 真正要判断的是「谁签的、域名对不对」（校园网 / 安全软件替换证书的指纹）。
    String? presented;
    client.badCertificateCallback = (cert, certHost, port) {
      presented = 'subject=${cert.subject}; issuer=${cert.issuer}; '
          'valid=${cert.startValidity} ~ ${cert.endValidity}';
      return false; // 仍然拒绝，只借这次回调抄下证书信息
    };
    try {
      final request = await client.getUrl(Uri.parse(url)).timeout(requestTimeout);
      if (accept != null) {
        request.headers.set(HttpHeaders.acceptHeader, accept);
      }
      request.headers.set(HttpHeaders.userAgentHeader, 'class_score-updater');
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw UpdateCheckException(
          'HTTP ${response.statusCode}${_httpHint(response.statusCode)}',
        );
      }
      final body =
          await response.transform(utf8.decoder).join().timeout(requestTimeout);
      return (body: body, error: null, certificate: null);
    } catch (error) {
      return (body: null, error: error, certificate: presented);
    } finally {
      client.close(force: true);
    }
  }

  static String _httpHint(int statusCode) {
    if (statusCode == HttpStatus.forbidden || statusCode == HttpStatus.tooManyRequests) {
      return '（接口限流或拒绝访问）';
    }
    if (statusCode == HttpStatus.notFound) {
      return '（仓库、分支或文件不存在）';
    }
    return '';
  }

  /// 解析 Gitee `latest.json` 清单（由 CI 的镜像 job 生成）。
  ///
  /// 结构：
  /// ```json
  /// {"version":"1.6.2","tag":"1.6.2","notes":"...","download_url":"https://...",
  ///  "sha256":"...","size":13549456,"published_at":"..."}
  /// ```
  /// 只认 `version` 与 `download_url`，其余可缺省；解析失败返回 null。
  static UpdateCheckResult? parseManifestJson(
    String body,
    String currentVersion,
  ) {
    try {
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) return null;

      final rawVersion = (data['version'] as String?)?.trim() ?? '';
      if (rawVersion.isEmpty) return null;
      final downloadUrl = (data['download_url'] as String?)?.trim() ?? '';
      if (downloadUrl.isEmpty) return null;

      final tag = (data['tag'] as String?)?.trim() ?? rawVersion;
      final latest = normalizeTagName(rawVersion);
      // size 可能是数字也可能是字符串（不同手写/工具生成的清单都见过）
      final sizeValue = data['size'];
      final size = sizeValue is num
          ? sizeValue.toInt()
          : int.tryParse(sizeValue?.toString() ?? '') ?? 0;
      final sha = (data['sha256'] as String?)?.trim().toLowerCase() ?? '';

      return UpdateCheckResult(
        currentVersion: currentVersion,
        tagName: tag,
        latestVersion: latest,
        releaseNotes: data['notes'] as String? ?? '',
        downloadUrl: downloadUrl,
        assetSizeBytes: size,
        // 清单里的哈希只接受合法 64 位十六进制，格式不对就当没有
        expectedSha256: RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ? sha : '',
        updateAvailable: isNewerVersion(latest, currentVersion),
        sourceLabel: 'Gitee',
      );
    } catch (_) {
      return null;
    }
  }

  Future<UpdateSourcePreference> _readSourcePreference() async {
    final raw = await _readSetting(_sourcePreferenceKey);
    for (final value in UpdateSourcePreference.values) {
      if (value.name == raw) return value;
    }
    return UpdateSourcePreference.auto;
  }

  /// 读取用户选择的来源顺序（设置页展示用）。
  Future<UpdateSourcePreference> readSourcePreference() =>
      _readSourcePreference();

  /// 保存用户选择的来源顺序。
  Future<void> saveSourcePreference(UpdateSourcePreference preference) =>
      _writeSetting(_sourcePreferenceKey, preference.name);

  Future<UpdateProvider?> _readLastGoodProvider() async {
    final raw = await _readSetting(_lastGoodProviderKey);
    for (final value in UpdateProvider.values) {
      if (value.name == raw) return value;
    }
    return null;
  }

  Future<void> _writeLastGoodProvider(UpdateProvider provider) async {
    final current = await _readLastGoodProvider();
    if (current == provider) return;
    await _writeSetting(_lastGoodProviderKey, provider.name);
  }

  Future<String?> _readSetting(String key) async {
    final reader = settingReader;
    if (reader == null) return null;
    try {
      return await reader(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeSetting(String key, String value) async {
    final writer = settingWriter;
    if (writer == null) return;
    try {
      await writer(key, value);
    } catch (_) {}
  }

  /// 把异常翻译成人能看懂的一句话（原始信息保留在括号里）。
  static String _describe(Object error) {
    if (error is UpdateCheckException) return error.message;
    if (error is SocketException) {
      final detail = error.osError?.message ?? error.message;
      return '网络连接失败（$detail）';
    }
    if (error is TimeoutException) return '请求超时';
    if (error is HandshakeException) return describeHandshake(error);
    return error.toString();
  }

  /// 把一次 TLS 握手失败翻译成「结论 + 出处」。
  ///
  /// 为什么不能只报 `error.message`：`HandshakeException.message` 永远是
  /// 固定的一句话 `Handshake error in client`，真正的原因全在
  /// `osError.message` 里（BoringSSL 的
  /// `CERTIFICATE_VERIFY_FAILED: <reason>`）。以前把 message 抛给用户，于是
  /// 教室一体机上只看到「TLS 握手失败（Handshake error in client）」——
  /// 既分不清是「证书不受信任」「主机名不符」还是「系统时间不对」，也没法
  /// 判断是不是校园网在做 HTTPS 拦截。这里按 BoringSSL 的原文分类给结论。
  static String describeHandshake(HandshakeException error) {
    final detail = (error.osError?.message ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final raw = detail.isEmpty ? error.message : detail;

    String reason;
    if (detail.contains('self signed certificate in certificate chain')) {
      // 链里出现自签证书：中间有人替换了证书（校园网/企业网关的 HTTPS 审计、
      // 安全软件的「网页防护」），而它的根证书没进本机受信任根。
      reason = '证书链里有一张自签证书——本机到服务器的连接被中间人替换了证书'
          '（校园网/企业网关的 HTTPS 审计、杀毒软件的网页防护），'
          '而签发它的根证书不在本机受信任根证书里';
    } else if (detail.contains('self signed certificate')) {
      reason = '服务器出示的是自签证书，本机不信任它';
    } else if (detail.contains('Hostname mismatch') ||
        detail.contains('host name mismatch')) {
      reason = '证书域名与访问的域名不符（同样是被中间人替换证书的典型现象）';
    } else if (detail.contains('certificate has expired') ||
        detail.contains('expired')) {
      reason = '证书已过期（若本机时间不对，也会表现成这条）';
    } else if (detail.contains('not yet valid')) {
      reason = '证书还没生效——通常是本机系统时间不对';
    } else if (detail.contains('unable to get local issuer certificate') ||
        detail.contains('unknown ca') ||
        detail.contains('unable to get issuer certificate')) {
      reason = '找不到签发者证书：本机缺少对应的根证书（系统根证书库过旧）';
    } else if (detail.contains('CERTIFICATE_VERIFY_FAILED')) {
      reason = '证书校验失败';
    } else if (detail.contains('wrong version number') ||
        detail.contains('unsupported protocol')) {
      reason = '对端不是正常的 HTTPS（可能被网关改写），或协议的 SSL/TLS 版本被拦';
    } else {
      reason = '握手未能完成（可能是网关重置了 TLS 连接）';
    }

    final hint = '若浏览器能打开这些站点，说明是本机证书信任或系统时间的问题，'
        '不是断网';
    return 'TLS 证书校验失败：$reason（$hint）。原始信息：$raw';
  }

  /// 下载并解析 release.zip.sha256 附件，返回小写十六进制哈希；失败返回空串。
  ///
  /// 兼容两种格式：裸哈希 / sha256sum 风格的「哈希  文件名」。任何一步失败都
  /// 当作没有校验文件处理（空串），由 [downloadRelease] 决定是否放行。
  static Future<String> fetchSha256Digest(String sha256Url) async {
    final loader = instance.textLoader;
    try {
      final text = loader != null
          ? await loader(Uri.parse(sha256Url))
          : await _getText(sha256Url);
      if (text == null) return '';
      final match = RegExp(r'[0-9a-fA-F]{64}').firstMatch(text);
      return match == null ? '' : match.group(0)!.toLowerCase();
    } catch (_) {
      return '';
    }
  }

  /// 不带业务异常的取文辅助（校验文件取不到就当没有，不影响主流程）。
  ///
  /// 复用 [_get]，因此同样享受「系统根握手失败 → 内置根重试」的兜底。
  static Future<String?> _getText(String url) async {
    try {
      return await instance._get(url);
    } catch (_) {
      return null;
    }
  }

  /// 计算本地文件 sha256（十六进制小写）。
  ///
  /// 走后台 isolate：安装包十几兆，流式哈希在主 isolate 上也会让下载完成后的
  /// 那一帧明显卡顿。
  static Future<String> _sha256OfFile(File file) =>
      HeavyCompute.fileSha256(file.path);

  /// 解析 GitHub latest release 接口响应。解析失败返回 null。
  static Future<UpdateCheckResult?> parseLatestReleaseJson(
    String body,
    String currentVersion,
  ) async {
    try {
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) return null;
      final tag = (data['tag_name'] as String?)?.trim();
      if (tag == null || tag.isEmpty) return null;

      // 附件只认 release.zip 与 release.zip.sha256（与 CI 的打包约定一致）
      var downloadUrl = '';
      var sha256Url = '';
      var assetSize = 0;
      final assets = data['assets'];
      if (assets is List) {
        for (final asset in assets) {
          if (asset is! Map<String, dynamic>) continue;
          final name = asset['name'] as String? ?? '';
          if (name == 'release.zip') {
            downloadUrl = asset['browser_download_url'] as String? ?? '';
            assetSize = asset['size'] as int? ?? 0;
          } else if (name == 'release.zip.sha256') {
            sha256Url = asset['browser_download_url'] as String? ?? '';
          }
        }
      }

      final latest = normalizeTagName(tag);
      final expectedSha256 = sha256Url.isEmpty
          ? ''
          : await fetchSha256Digest(sha256Url);
      return UpdateCheckResult(
        currentVersion: currentVersion,
        tagName: tag,
        latestVersion: latest,
        releaseNotes: data['body'] as String? ?? '',
        downloadUrl: downloadUrl,
        assetSizeBytes: assetSize,
        expectedSha256: expectedSha256,
        updateAvailable: isNewerVersion(latest, currentVersion),
        sourceLabel: 'GitHub',
      );
    } catch (_) {
      return null;
    }
  }

  /// 解析 `releases.atom` 订阅源（api.github.com 不可用时的备用数据源）。
  ///
  /// atom 里没有附件清单，只能按 Release 命名约定推出：
  /// `releases/download/<tag>/release.zip`。因此拿不到附件大小，校验文件仍按
  /// 同一约定去取（取不到就跳过校验）。解析失败返回 null。
  static Future<UpdateCheckResult?> parseLatestReleaseAtom(
    String body,
    String currentVersion,
  ) async {
    try {
      final entries = RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(body);
      for (final entry in entries) {
        final xml = entry.group(1) ?? '';
        final link = RegExp(r'<link[^>]*href="([^"]+)"').firstMatch(xml);
        final href = link?.group(1) ?? '';
        final tag = href.split('/').where((part) => part.isNotEmpty).lastOrNull;
        if (tag == null || tag.isEmpty) continue;

        final content = RegExp(r'<content[^>]*>([\s\S]*?)</content>').firstMatch(xml);
        final notes = _unescapeXml(content?.group(1) ?? '').trim();
        final downloadUrl = '$releaseDownloadBase/$tag/release.zip';
        final latest = normalizeTagName(tag);
        return UpdateCheckResult(
          currentVersion: currentVersion,
          tagName: tag,
          latestVersion: latest,
          releaseNotes: notes,
          downloadUrl: downloadUrl,
          assetSizeBytes: 0,
          expectedSha256: await fetchSha256Digest('$downloadUrl.sha256'),
          updateAvailable: isNewerVersion(latest, currentVersion),
          sourceLabel: 'GitHub',
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// atom 的 `<content type="html">` 是转义过的：还原常用实体，去掉标签。
  static String _unescapeXml(String value) => value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'<[^>]*>'), ' ');

  /// v1.6.0 / V1.6.0 / 1.6.0 -> 1.6.0。
  static String normalizeTagName(String tag) {
    var value = tag.trim();
    while (value.isNotEmpty && (value.startsWith('v') || value.startsWith('V'))) {
      value = value.substring(1);
    }
    return value.trim();
  }

  /// 按点分数字段比较版本号：isNewerVersion('1.6.0', '1.5.4') == true。
  ///
  /// 缺失的段按 0 处理（1.6 与 1.6.0 等价）；非数字段按 0。
  static bool isNewerVersion(String candidate, String current) {
    final a = _versionParts(candidate);
    final b = _versionParts(current);
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  static List<int> _versionParts(String version) => normalizeTagName(version)
      .split('.')
      .map((part) => int.tryParse(part.trim()) ?? 0)
      .toList();

  /// 下载 release.zip 到系统临时目录，返回 zip 文件。
  ///
  /// [onProgress] 上报已接收字节数与总字节数（总大小未知时为 null）。
  /// 下载失败会清理临时目录后原样抛出。
  Future<File> downloadRelease(
    UpdateCheckResult update, {
    void Function(int received, int? totalBytes)? onProgress,
  }) async {
    if (update.downloadUrl.isEmpty) {
      throw Exception('该版本没有找到 release.zip 附件');
    }
    final tempDir = await Directory.systemTemp.createTemp('class_score_update');
    final savePath = p.join(tempDir.path, 'release.zip');
    try {
      return await _downloadTo(savePath, update, onProgress);
    } on HandshakeException catch (error) {
      // 附件域名（foruda.gitee.com / objects.githubusercontent.com）与清单域名
      // 不同，同样可能只缺系统根证书；用「系统根 + 内置 Mozilla 根」再试一次。
      final context = await TrustedRoots.merged();
      if (context != null) {
        try {
          return await _downloadTo(
            savePath,
            update,
            onProgress,
            context: context,
          );
        } on HandshakeException catch (retryError) {
          await _cleanupDir(tempDir);
          throw Exception('下载失败：${describeHandshake(retryError)}');
        }
      }
      await _cleanupDir(tempDir);
      throw Exception('下载失败：${describeHandshake(error)}');
    } catch (error) {
      await _cleanupDir(tempDir);
      rethrow;
    }
  }

  static Future<void> _cleanupDir(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// 真正的下载过程；[context] 为空表示沿用系统默认信任库。
  static Future<File> _downloadTo(
    String savePath,
    UpdateCheckResult update,
    void Function(int received, int? totalBytes)? onProgress, {
    SecurityContext? context,
  }) async {
    final client = HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 15);
    var received = 0;
    try {
      final request = await client.getUrl(Uri.parse(update.downloadUrl));
      request.headers.set(HttpHeaders.userAgentHeader, 'class_score-updater');
      // GitHub 附件会 302 到 objects.githubusercontent.com，HttpClient 默认跟随
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw Exception('下载失败（HTTP ' + response.statusCode.toString() + '）');
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      final sink = File(savePath).openWrite();
      try {
        await for (final chunk in response) {
          received += chunk.length;
          sink.add(chunk);
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      onProgress?.call(received, total);

      // 清单声明了大小就必须对上：即使没有 sha256 附件，也能拦住被截断的下载。
      if (update.assetSizeBytes > 0 && received != update.assetSizeBytes) {
        throw Exception(
          '更新包大小不一致（清单 ${update.assetSizeBytes} 字节，实际收到 $received 字节），已放弃安装。',
        );
      }

      // 完整性校验：Release 带了 sha256 附件就必须对得上，不对拒装。
      if (update.expectedSha256.isNotEmpty) {
        final digest = await _sha256OfFile(File(savePath));
        if (digest != update.expectedSha256) {
          throw Exception(
            '更新包校验失败（sha256 不匹配），已放弃安装。'
            '预期：${update.expectedSha256}，实际：$digest',
          );
        }
      }
      return File(savePath);
    } finally {
      client.close();
    }
  }

  /// 更新安装前的最后一道保险：强制给数据库做一份一致性快照（VACUUM INTO，
  /// 不经过 3 分钟节流）。
  ///
  /// **多级降级**（2026-12-21 加固）：不同机器的备份目录可能被占用、只读、
  /// 磁盘满——升级不能因为「标准备份目录写不进去」就永远卡住。依次尝试：
  /// 1. 标准备份目录（日常备份同一处，设置页可见可恢复）；
  /// 2. 系统临时目录下的专用子目录；
  /// 3. %LOCALAPPDATA%\class_score\preupdate_backups（换一块盘）。
  /// 每个位置内部仍走 VACUUM INTO → 关库复制的两级快照。
  /// 只有全部位置都拿不到快照时才中止更新（绝不无快照硬升）。
  static Future<void> createPreUpdateBackup() async {
    final errors = <String>[];
    try {
      final path = await BackupService.instance.createBackup(force: true);
      if (path != null && path.isNotEmpty) {
        debugPrint('更新前数据库备份：$path');
        return;
      }
      errors.add('标准备份目录不可用');
    } catch (error) {
      errors.add('标准备份目录异常：$error');
    }

    final fallbackDirs = <String>[
      p.join(Directory.systemTemp.path, 'class_score_preupdate_backups'),
    ];
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      fallbackDirs.add(p.join(localAppData, 'class_score', 'preupdate_backups'));
    }
    for (final dir in fallbackDirs) {
      try {
        final path = await BackupService.instance.createSnapshotIn(dir);
        if (path != null && path.isNotEmpty) {
          debugPrint('更新前数据库备份（降级到 $dir）：$path');
          return;
        }
        errors.add('$dir 快照失败');
      } catch (error) {
        errors.add('$dir 异常：$error');
      }
    }
    throw Exception(
      '更新前数据库快照失败（已尝试标准备份目录、临时目录、本地应用数据目录），已取消本次更新：${errors.join('；')}',
    );
  }

  /// 把任意字符串安全地放进 PowerShell 单引号字面量：内部的单引号写成两个。
  ///
  /// 不能用双引号拼命令：PowerShell 双引号里 `$` 会当变量展开（用户名含 `$`
  /// 的机器上 zip 路径会被截断），反引号还会被当成转义符。单引号字面量里
  /// 除了 `''` 没有任何转义语义。
  @visibleForTesting
  static String psQuote(String value) => "'" + value.replaceAll("'", "''") + "'";

  /// 解压更新包：三级降级，尽量在受限环境下也能装上。
  /// 1) PowerShell Expand-Archive（主路径，-ErrorAction Stop + 单引号路径）；
  /// 2) .NET ZipFile.ExtractToDirectory（不依赖 PowerShell 的 Archive 模块）；
  /// 3) Windows 10 1803+ 自带的 tar.exe（bsdtar，独立于 PowerShell/.NET）。
  /// 每级失败后清理目标目录再试下一级；最终校验 exe 是否真的落盘。
  @visibleForTesting
  Future<void> extractUpdateZip(
    File zip,
    String extractDir,
    String exeName,
  ) async {
    final failures = <String>[];
    Future<void> cleanDir() async {
      try {
        final dir = Directory(extractDir);
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    }

    Future<void> ensureDir() async {
      try {
        await Directory(extractDir).create(recursive: true);
      } catch (_) {}
    }

    Future<bool> hasExe() async {
      try {
        return await File(p.join(extractDir, exeName)).exists();
      } catch (_) {
        return false;
      }
    }

    String brief(Object? value) {
      final text =
          (value ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      return text.length > 300 ? text.substring(0, 300) : text;
    }

    Future<bool> runAttempt(
      String label,
      Future<ProcessResult> Function() run,
    ) async {
      try {
        final result = await run().timeout(const Duration(seconds: 180));
        final stderrText = result.stderr.toString().trim();
        final detail = brief(stderrText.isEmpty ? result.stdout : stderrText);
        if (result.exitCode != 0) {
          failures.add(
            '$label 退出码 ${result.exitCode}${detail.isEmpty ? '' : '：$detail'}',
          );
          return false;
        }
        if (await hasExe()) return true;
        failures.add(
          '$label 执行成功但缺少 $exeName${detail.isEmpty ? '' : '：$detail'}',
        );
        return false;
      } on TimeoutException {
        failures.add('$label 超时（3 分钟）');
        return false;
      } on ProcessException catch (error) {
        failures.add('$label 无法启动：${error.message}');
        return false;
      } catch (error) {
        failures.add('$label 异常：$error');
        return false;
      }
    }

    // 1) PowerShell Expand-Archive（主路径）。
    await cleanDir();
    final viaArchive = await runAttempt(
      'Expand-Archive',
      () => Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'Expand-Archive -LiteralPath ' +
            psQuote(zip.path) +
            ' -DestinationPath ' +
            psQuote(extractDir) +
            ' -Force -ErrorAction Stop',
      ]),
    );
    if (viaArchive) return;

    // 2) .NET ZipFile：不依赖 PowerShell 的 Archive 模块（模块损坏/被策略禁用时仍可用）。
    await cleanDir();
    await ensureDir();
    final viaDotNet = await runAttempt(
      '.NET ZipFile',
      () => Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'Add-Type -AssemblyName System.IO.Compression.FileSystem; ' +
            '[System.IO.Compression.ZipFile]::ExtractToDirectory(' +
            psQuote(zip.path) +
            ', ' +
            psQuote(extractDir) +
            ')',
      ]),
    );
    if (viaDotNet) return;

    // 3) tar.exe（Windows 10 1803+ 自带 bsdtar，独立于 PowerShell/.NET）。
    await cleanDir();
    await ensureDir();
    final viaTar = await runAttempt(
      'tar.exe',
      () => Process.run('tar.exe', ['-xf', zip.path, '-C', extractDir]),
    );
    if (viaTar) return;

    final top = <String>[];
    try {
      await for (final entity in Directory(extractDir).list(followLinks: false)) {
        top.add(p.basename(entity.path));
        if (top.length >= 12) break;
      }
    } catch (_) {}
    throw Exception(
      '解压更新包失败（已依次尝试 Expand-Archive、.NET ZipFile、tar.exe）：${failures.join('；')}'
      '（解压目录内容：${top.isEmpty ? '空' : top.join(', ')}）',
    );
  }

  /// 安装更新：解压 -> 写独立更新脚本 -> 启动脚本后立刻退出本进程。
  ///
  /// 更新脚本（PowerShell，独立进程）等待本进程退出后，把新版本文件覆盖式
  /// 复制到安装目录（不删除任何旧文件，data/score.db 等运行期数据不受影响），
  /// 然后重新启动应用并清理临时目录。
  ///
  /// [targetVersion] 是这次要安装的**新版本号**（来自 `UpdateCheckResult.latestVersion`），
  /// 由调用方传入。绝不能取 `PackageInfo.fromPlatform()`：那是当前正在运行的旧版本
  /// （1.7.5 更新到 1.7.6 时会把 1.7.5 当成目标，新 exe 复制完必然版本不匹配回滚）。
  ///
  /// [onStage] 上报当前阶段的人话文案。解压 13.9MB 的包在低配一体机上可能要
  /// 十几秒，没有这一层反馈时弹窗只会停在「即将重启」上，看起来像卡死。
  ///
  /// 成功时本方法不会返回（进程已退出）；失败抛异常，由调用方展示错误。
  Future<void> installUpdate(
    File zip, {
    required String targetVersion,
    void Function(String stage)? onStage,
  }) async {
    final exePath = Platform.resolvedExecutable;
    final appDir = p.dirname(exePath);
    final exeName = p.basename(exePath);
    final tempDirPath = p.dirname(zip.path);
    final extractDir = p.join(tempDirPath, 'extracted');

    // 1) 解压更新包（三级降级：Expand-Archive → .NET ZipFile → tar.exe）
    onStage?.call('正在解压更新包…');
    await extractUpdateZip(zip, extractDir, exeName);

    // 2) 写更新脚本：必须带 UTF-8 BOM（PowerShell 5.1 否则按 GBK 解析，
    //    会把中文注释后的换行吞掉、让脚本静默失效）。
    // 脚本放在系统临时目录根而不是 TempDir 里：执行中的 .ps1 会被占用，
    // 放在 TempDir 内会导致收尾删不掉整个临时目录（实测残留）。
    onStage?.call('正在准备安装程序…');
    // 文件名带 pid：避免两个实例同时点更新时互相覆盖同一个 .ps1（残留旧脚本也会干扰）。
    final helper = File(
      p.join(Directory.systemTemp.path, 'class_score_update_helper_$pid.ps1'),
    );
    await helper.writeAsBytes(
      <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(_updaterScript)],
      flush: true,
    );

    // 3) 启动更新脚本。注意不能用 ProcessStartMode.detached：Windows 下
    //    DETACHED_PROCESS 的 PowerShell 会直接空跑退出（不写日志、不执行），
    //    实测 helper 完全没跑起来。普通启动后立即排空管道，脚本自身不依赖父进程，
    //    本进程退出后它会继续完成替换与重启。
    // 只有我们自己创建的临时目录才允许脚本收尾时删除；防呆：万一传入的 zip
    // 在别处（例如 %TEMP% 根），清理会把整个目录删掉。
    final ownsTempDir = p.basename(tempDirPath).startsWith('class_score_update');
    // 失败时的诊断日志落到 %TEMP% 根：临时目录一旦被清理，日志就再也拿不到了。
    final logCopyPath = p.join(
      Directory.systemTemp.path,
      'class_score_update_last.log',
    );
    // 目标版本号交给脚本：必须是本次要安装的新版本（[targetVersion]），复制完成后
    // 脚本读新 exe 的 ProductVersion 与它比对，拦住「文件看似复制成功、exe 其实
    // 还是旧的」这种静默失败。空版本号直接取消，不能拿旧版本号去校验新 exe。
    final expectedVersion = targetVersion.trim();
    if (expectedVersion.isEmpty) {
      throw Exception('缺少目标版本号，已取消本次更新（应用保持运行）');
    }
    final helperProcess = await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        helper.path,
        '-OldPid',
        pid.toString(),
        '-TempDir',
        tempDirPath,
        '-ExtractDir',
        extractDir,
        '-AppDir',
        appDir,
        '-ExeName',
        exeName,
        '-LogCopy',
        logCopyPath,
        '-TargetVersion',
        expectedVersion,
        if (ownsTempDir) '-Cleanup',
      ],
      // 工作目录不能用 tempDirPath：进程 CWD 指向该目录时 Windows 拒绝删除它，
      // 收尾清理会失败、留下空目录（实测）。
      workingDirectory: Directory.systemTemp.path,
    );
    unawaited(helperProcess.stdout.drain<void>());
    unawaited(helperProcess.stderr.drain<void>());

    // 4) 确认脚本真的跑起来了（编码 / 执行策略 / 路径问题的第一现场）：
    //    等它写 BEGIN 日志；超时或有 ERROR 就取消本次更新，应用保持运行。
    // 30 秒而不是 6 秒：低配一体机上 PowerShell 冷启动 + 杀软扫一遍刚写的 .ps1
    // 可能要好几秒，6 秒会误判成「没启动」。
    final logFile = File(p.join(tempDirPath, 'update_helper.log'));
    for (var i = 0; i < 300; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      String text;
      try {
        if (!await logFile.exists()) continue;
        text = await logFile.readAsString();
      } catch (_) {
        continue;
      }
      if (text.contains('ERROR')) {
        // 脚本自己报错时可能还在做恢复/重启旧版，先结束它再抛异常，避免孤儿进程。
        try {
          helperProcess.kill();
        } catch (_) {}
        throw Exception('更新脚本执行失败：' + text.trim());
      }
      if (text.contains('BEGIN')) {
        onStage?.call('正在退出并替换文件，应用马上重新启动…');
        // 脚本已经接管：退出，让它在后台替换文件并重启。
        //
        // 这里**不用 exit(0)**：exit 走的是 ExitProcess，它会替每个已加载的
        // DLL 跑一遍 DllMain(PROCESS_DETACH)，multi_window 的子引擎析构实测
        // 要 3~5 秒——这段时间窗口还在屏上但不处理消息，Windows 会直接标成
        // 「未响应」，随后进程消失，用户看到的就是「未响应然后闪退」。
        // 原生 quit_now 先摘托盘图标再 TerminateProcess（0.14s 级），
        // 与托盘「退出程序」同一条已知安全的路径。
        await _quitForUpdate();
      }
    }
    // 放弃时必须把脚本一起杀掉：它是一个独立进程，光抛异常会让它变成孤儿，
    // 继续在主进程退出后替换文件（实测：用户关掉应用时会突然弹出新版本）。
    try {
      helperProcess.kill();
    } catch (_) {}
    throw Exception('更新脚本未能启动，已取消本次更新（应用保持运行）');
  }

  /// 更新流程专用的退出：走原生「立即退出」，**不用** `exit(0)`。
  ///
  /// `exit(0)` 会触发 ExitProcess 的 DLL_PROCESS_DETACH：multi_window 插件的
  /// 静态对象在 detach 时会去析构它托管的子引擎（实测 4.8 秒，见
  /// `windows/runner/app_quit.cpp`），这段时间窗口还在屏上却不处理消息，
  /// Windows 会标成「未响应」，随后进程消失——用户描述的就是「未响应然后闪退」。
  ///
  /// 数据库这边不需要额外收尾：动程序文件之前已经 `createPreUpdateBackup()`
  /// 做过整库快照，SQLite 的提交本身也在 WAL 里落盘。原生通道缺席（测试环境 /
  /// 非 Windows）时才退回 `exit(0)`，绝不能出现「点了更新却没退出」。
  static Future<void> _quitForUpdate() async {
    try {
      await TrayService.quitNow().timeout(const Duration(seconds: 2));
    } catch (_) {}
    exit(0);
  }

  /// 读取并删除上一次更新留下的结果标记（`data/update_result.txt`）。
  ///
  /// 为什么需要它：更新脚本运行在**主进程退出之后**，失败时主进程早已不在，
  /// 用户唯一能感知到的就是「重启还是旧版本」。脚本现在会把状态、原因、目标
  /// 版本与日志路径写进这个文件；下次启动读出来给用户看，才算把失败的回路
  /// 闭上（日志本身仍在 %TEMP%\class_score_update_last.log）。
  static Future<UpdateResultNotice?> consumeUpdateResult() async {
    try {
      final file = File(
        p.join(p.dirname(Platform.resolvedExecutable), 'data', 'update_result.txt'),
      );
      if (!await file.exists()) return null;
      // Write-Result 用 UTF8 写入会带 BOM：不去掉的话第一个键名会变成 "\uFEFFtime"。
      var text = await file.readAsString();
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      try {
        await file.delete();
      } catch (_) {}
      final fields = <String, String>{};
      for (final line in const LineSplitter().convert(text)) {
        final index = line.indexOf('=');
        if (index <= 0) continue;
        fields[line.substring(0, index)] = line.substring(index + 1);
      }
      final status = fields['status']?.trim() ?? '';
      if (status.isEmpty) return null;
      return UpdateResultNotice(
        status: status,
        reason: fields['reason']?.trim() ?? '',
        target: fields['target']?.trim() ?? '',
        logPath: fields['log']?.trim() ?? '',
      );
    } catch (error) {
      debugPrint('读取上次更新结果失败：' + error.toString());
      return null;
    }
  }

  /// 更新脚本：等待旧进程退出 -> 快照当前程序文件 -> 覆盖新文件 -> 启动并
  /// 监视新版本（30 秒内退出即整包回滚重启旧版）。
  ///
  /// 三条失败路径都必须让用户还能用上应用：
  /// 1. 复制失败（exe 仍被旧进程 / 杀软占用）——重试 6 次，仍失败就回滚并重启旧版；
  /// 2. 新版本启动失败或 30 秒内退出——回滚并重启旧版；
  /// 3. 任何异常——回滚并重启旧版，同时把日志复制到 %TEMP% 供事后排查。
  ///
  /// 快照必须覆盖 data/ 下的**程序文件**（app.so / icudtl.dat / flutter_assets）：
  /// 只快照根目录时，回滚会把新 app.so 留在旧 exe 旁边，Dart 与原生版本错配。
  /// data/score.db 与 backups/ 是用户数据，任何情况下都不碰。
  ///
  /// 注意：脚本必须是纯 ASCII 并带 UTF-8 BOM 写入。PowerShell 5.1 读无 BOM 的
  /// 脚本时按系统 ANSI(GBK) 解码，中文注释里的字节会吞掉换行、把后续语句并进
  /// 注释，导致脚本静默失效（1.6.0 就是这么踩的）。日志写到 update_helper.log。
  static const String _updaterScript = r'''
param(
    [int]$OldPid = 0,
    [string]$TempDir,
    [string]$ExtractDir,
    [string]$AppDir,
    [string]$ExeName,
    [string]$LogCopy,
    [string]$TargetVersion = '',
    [switch]$Cleanup
)
$ErrorActionPreference = 'Stop'
$logPath = Join-Path $TempDir 'update_helper.log'
function Write-Log([string]$m) {
    try { Add-Content -LiteralPath $logPath -Value ((Get-Date).ToString('o') + ' ' + $m) } catch {}
}
# Always leave a copy of the log outside the temp dir: on failure the temp dir is the
# only other place it exists and the user can no longer reach it from the UI.
function Copy-LogAway {
    if ([string]::IsNullOrEmpty($LogCopy)) { return }
    try { Copy-Item -LiteralPath $logPath -Destination $LogCopy -Force } catch {}
}
# The app reads this on its next start. It has to live under data because a rollback
# only restores the files that existed in the snapshot: a file created afterwards
# survives, so the user finally gets to see WHY the update failed instead of just
# being handed the old version again.
function Write-Result([string]$status, [string]$reason) {
    try {
        $rd = Join-Path $AppDir 'data'
        if (-not (Test-Path -LiteralPath $rd)) { New-Item -ItemType Directory -Path $rd -Force | Out-Null }
        $safe = ($reason -replace '[\r\n]+', ' ')
        $lines = @(
            ('time=' + (Get-Date).ToString('o')),
            ('status=' + $status),
            ('reason=' + $safe),
            ('target=' + $TargetVersion),
            ('log=' + $LogCopy)
        )
        Set-Content -LiteralPath (Join-Path $rd 'update_result.txt') -Value ($lines -join "`n") -Encoding UTF8
    } catch { Write-Log ('RESULT_WRITE_FAILED ' + $_.Exception.Message) }
}
$script:snapshotDir = Join-Path $TempDir 'snapshot'
# Only files that the update payload will overwrite are snapshotted. Never walk
# the whole AppDir: on the classroom machine D:\Release contains unrelated
# folders (Program Files\ChinaEdu\...\WebView2 cache) with paths longer than
# 260 characters, and a recursive snapshot of everything fails with
# 'Could not find a part of the path' before any update can start.
$script:payloadFiles = @()
$script:oldFiles = @()
$script:newFiles = @()
function Test-UserDataPath([string]$rel) {
    $lower = $rel.ToLowerInvariant()
    if ($lower -eq 'data\score.db' -or $lower -eq 'data\score.db-wal' -or $lower -eq 'data\score.db-shm' -or $lower -eq 'data\score.db-journal') { return $true }
    if ($lower.StartsWith('backups\')) { return $true }
    if ($lower.StartsWith('data\backups\')) { return $true }
    return $false
}
# Rollback touches ONLY the files this update replaced or added. User data
# (data\score.db*, backups\) is never snapshotted, restored or removed.
# A file that did not exist before the update (new payload file) is deleted on
# rollback, otherwise the old exe would be left next to new-version files.
function Restore-ProgramFiles {
    Write-Log 'ROLLBACK'
    # A rolled-back update must not leave the "updated from" marker behind.
    try {
        $fromMarker = Join-Path (Join-Path $AppDir 'data') 'update_from.txt'
        if (Test-Path -LiteralPath $fromMarker) { Remove-Item -LiteralPath $fromMarker -Force }
    } catch {}
    $restored = 0
    $removed = 0
    $failed = 0
    try {
        foreach ($rel in $script:oldFiles) {
            $from = Join-Path $script:snapshotDir $rel
            $to = Join-Path $AppDir $rel
            $ok = $false
            # Per-file retry: a file can be briefly held right after the failed
            # copy. Do not give up on the first attempt and leave a mixed install.
            for ($attempt = 0; $attempt -lt 5; $attempt++) {
                try {
                    if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { throw ('snapshot missing ' + $rel) }
                    $parent = Split-Path -Parent $to
                    if (-not [string]::IsNullOrEmpty($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
                    Copy-Item -LiteralPath $from -Destination $to -Force -ErrorAction Stop
                    $ok = $true; break
                } catch {
                    $msg = $_.Exception.Message
                    if ($msg.Contains('snapshot missing')) {
                        Write-Log ('ROLLBACK_ITEM_FAILED ' + $rel + ' ' + $msg)
                        break
                    }
                    if ($attempt -lt 4) { Start-Sleep -Milliseconds (300 * ($attempt + 1)) }
                    else { Write-Log ('ROLLBACK_ITEM_FAILED ' + $rel + ' ' + $msg) }
                }
            }
            if ($ok) { $restored++ } else { $failed++ }
        }
        foreach ($rel in $script:newFiles) {
            $to = Join-Path $AppDir $rel
            try {
                if (Test-Path -LiteralPath $to -PathType Leaf) { Remove-Item -LiteralPath $to -Force -ErrorAction Stop; $removed++ }
            } catch { $failed++; Write-Log ('ROLLBACK_REMOVE_FAILED ' + $rel + ' ' + $_.Exception.Message) }
        }
        Write-Log ('ROLLBACK_COPIED restored=' + $restored + ' removed=' + $removed + ' failed=' + $failed)
    } catch { Write-Log ('ROLLBACK_FAILED ' + $_.Exception.Message) }
}
function Start-AppProcess {
    # Retry a few times: right after rollback/copy the image can still be held by
    # antivirus or the shell; one failed Start-Process must not leave no app running.
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $p = Start-Process -FilePath (Join-Path $AppDir $ExeName) -WorkingDirectory $AppDir -PassThru
            Write-Log ('STARTED pid=' + $p.Id)
            return $p
        } catch {
            Write-Log ('START_FAILED attempt=' + ($attempt + 1) + ' ' + $_.Exception.Message)
            Start-Sleep -Milliseconds 500
        }
    }
    return $null
}
Write-Log ('BEGIN oldpid=' + $OldPid + ' app=' + $AppDir + ' exe=' + $ExeName + ' target=' + $TargetVersion)
try {
    if ($OldPid -gt 0) {
        Write-Log 'WAIT old process'
        # Wait-Process in Windows PowerShell 5.1 has no -Timeout; poll instead.
        # Never block forever on a hung old process: after 30s log WAIT_TIMEOUT and
        # continue (the copy stage retries, and on failure the script rolls back).
        $waited = 0
        $stillAlive = $true
        while ($waited -lt 30000) {
            $stillAlive = $null -ne (Get-Process -Id $OldPid -ErrorAction SilentlyContinue)
            if (-not $stillAlive) { break }
            Start-Sleep -Milliseconds 300
            $waited += 300
        }
        if ($stillAlive) { Write-Log ('WAIT_TIMEOUT oldpid=' + $OldPid + ' waited=' + $waited) }
    }
    # Wait until the exe handle is actually released. Waiting on the PID alone is not
    # enough: antivirus and the shell can still hold the image for a while.
    $ready = $false
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 300
        try {
            $probe = Join-Path $AppDir $ExeName
            if (Test-Path -LiteralPath $probe) {
                $fs = [IO.File]::Open($probe, 'Open', 'ReadWrite', 'None')
                $fs.Close()
            }
            $ready = $true; break
        } catch { Write-Log ('EXE_LOCKED attempt=' + ($i + 1)) }
    }
    if (-not $ready) { Write-Log 'EXE_STILL_LOCKED continue anyway' }

    # release.zip root holds files directly (CI packs Release/*); accept one wrapping folder too
    $source = $ExtractDir
    $children = @(Get-ChildItem -LiteralPath $ExtractDir -Force)
    if ($children.Count -eq 1 -and $children[0].PSIsContainer) { $source = $children[0].FullName }
    # Resolve the source directory to its long path BEFORE deriving relative names.
    # On the classroom machine TEMP is C:\Users\ADMINI~1\AppData\Local\Temp (8.3 short
    # name): Get-ChildItem returns FullName in long form (C:\Users\Administrator\...)
    # even when handed the short path, so Substring($src.Length) with the short-length
    # $src cut every relative name wrong and the exe looked missing (2026-12-21,
    # 'payload has no class_score.exe'). Get-Item expands the short name to the long one.
    try { $source = (Get-Item -LiteralPath $source -Force).FullName } catch {}
    $src = $source.TrimEnd('\')
    Write-Log ('SOURCE ' + $src)

    # Remember the version currently installed before any file is overwritten:
    # the new build reads data/update_from.txt once to show its update guide.
    $fromVersion = ''
    try {
        $oldExe = Join-Path $AppDir $ExeName
        if (Test-Path -LiteralPath $oldExe) {
            $oldRaw = [string](Get-Item -LiteralPath $oldExe).VersionInfo.ProductVersion
            if (-not [string]::IsNullOrWhiteSpace($oldRaw)) { $fromVersion = ($oldRaw -split '\+')[0].Trim() }
        }
    } catch {}
    Write-Log ('FROM_VERSION ' + $fromVersion)

    # Build the payload manifest (relative paths of the files release.zip ships).
    # Everything else in AppDir (other programs, WebView2 caches, old logs) is
    # none of this updater's business and must never be traversed or touched.
    $payloadFiles = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)) {
        $full = $f.FullName
        if (-not $full.StartsWith($src + '\', [StringComparison]::OrdinalIgnoreCase)) { throw ('payload file outside source: ' + $full) }
        $rel = $full.Substring($src.Length + 1)
        if (Test-UserDataPath $rel) { Write-Log ('PAYLOAD_SKIP_USERDATA ' + $rel); continue }
        $payloadFiles += $rel
    }
    if ($payloadFiles.Count -eq 0) { throw 'payload is empty' }
    if (-not ($payloadFiles -contains $ExeName)) {
        Write-Log ('PAYLOAD_MISSING ' + $ExeName + ' got=' + ($payloadFiles -join ','))
        throw ('payload has no ' + $ExeName)
    }
    $script:payloadFiles = $payloadFiles
    Write-Log ('PAYLOAD files=' + $payloadFiles.Count)

    # Snapshot ONLY the payload files that already exist (those are the ones the
    # update may overwrite and a rollback must restore). Remember payload files that
    # do not exist yet so a rollback can delete them again.
    if (Test-Path $script:snapshotDir) { Remove-Item -LiteralPath $script:snapshotDir -Recurse -Force }
    [void][IO.Directory]::CreateDirectory($script:snapshotDir)
    # Snapshot reads every old payload file too. Antivirus or another process can
    # hold one of them for a few seconds (FileShare.None) - retry the whole pass
    # instead of giving up on the first failure (2026-12-21: VM lock test showed
    # an immediate rollback before COPIED). Nothing has been modified yet at this
    # point, so retrying is completely safe.
    $snapOk = $false
    for ($i = 0; $i -lt 12; $i++) {
        $script:oldFiles = @()
        $script:newFiles = @()
        try {
            foreach ($rel in $script:payloadFiles) {
                $existing = Join-Path $AppDir $rel
                if (Test-Path -LiteralPath $existing -PathType Leaf) {
                    $dst = Join-Path $script:snapshotDir $rel
                    $dstParent = Split-Path -Parent $dst
                    if (-not [string]::IsNullOrEmpty($dstParent)) { [void][IO.Directory]::CreateDirectory($dstParent) }
                    Copy-Item -LiteralPath $existing -Destination $dst -Force -ErrorAction Stop
                    $script:oldFiles += $rel
                } else {
                    $script:newFiles += $rel
                }
            }
            $snapOk = $true; break
        } catch {
            $wait = 300 * ($i + 1)
            if ($wait -gt 1000) { $wait = 1000 }
            Write-Log ('SNAPSHOT_RETRY attempt=' + ($i + 1) + ' wait=' + $wait + ' file=' + $rel + ' ' + $_.Exception.Message)
            Start-Sleep -Milliseconds $wait
            try {
                if (Test-Path $script:snapshotDir) { Remove-Item -LiteralPath $script:snapshotDir -Recurse -Force }
                [void][IO.Directory]::CreateDirectory($script:snapshotDir)
            } catch {}
        }
    }
    if (-not $snapOk) {
        # Nothing in AppDir has been modified yet: clear the rollback lists so
        # the catch block does not try to restore from a wiped snapshot dir.
        $script:oldFiles = @()
        $script:newFiles = @()
        throw 'snapshot failed after 12 attempts'
    }
    Write-Log ('SNAPSHOT files=' + $script:oldFiles.Count + ' new=' + $script:newFiles.Count)

    # Sizes of the payload we are about to install: after the copy we compare the
    # installed files against these, so a "Copy-Item succeeded but the locked exe was
    # skipped by antivirus" can never be mistaken for a successful update.
    $exeSource = Join-Path $source $ExeName
    if (-not (Test-Path -LiteralPath $exeSource)) { throw ('payload has no ' + $ExeName) }
    $exeBytes = (Get-Item -LiteralPath $exeSource).Length
    $soSource = Join-Path (Join-Path $source 'data') 'app.so'
    $soBytes = 0
    if (Test-Path -LiteralPath $soSource) { $soBytes = (Get-Item -LiteralPath $soSource).Length }

    # Retry: a freshly exited exe or a just-written file can be held by antivirus.
    # 15 attempts with a growing backoff (about 18s total) instead of 6 x 700ms:
    # on a low-spec classroom machine the scanner routinely holds the new exe
    # longer than 4 seconds, and a premature give-up means rollback = old version.
    $copied = $false
    for ($i = 0; $i -lt 15; $i++) {
        try {
            foreach ($rel in $script:payloadFiles) {
                $from = Join-Path $source $rel
                $to = Join-Path $AppDir $rel
                $parent = Split-Path -Parent $to
                if (-not [string]::IsNullOrEmpty($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
                Copy-Item -LiteralPath $from -Destination $to -Force -ErrorAction Stop
            }
            $copied = $true; break
        } catch {
            $wait = 400 * ($i + 1)
            if ($wait -gt 2000) { $wait = 2000 }
            Write-Log ('COPY_RETRY attempt=' + ($i + 1) + ' wait=' + $wait + ' file=' + $rel + ' ' + $_.Exception.Message)
            Start-Sleep -Milliseconds $wait
        }
    }
    if (-not $copied) { throw 'copy failed after 15 attempts' }
    Write-Log 'COPIED'

    $destExe = Join-Path $AppDir $ExeName
    $destSo = Join-Path (Join-Path $AppDir 'data') 'app.so'
    $verified = $false
    $detail = ''
    # Verify EVERY payload file, not only exe/app.so: a file skipped by antivirus or
    # locked mid-copy would otherwise leave a half-new install that still passes the
    # two-file check. 20 x 500ms gives scanners up to 10s to release the files.
    for ($i = 0; $i -lt 20; $i++) {
        $exeNow = 0
        try { $exeNow = (Get-Item -LiteralPath $destExe).Length } catch {}
        $soNow = 0
        if ($soBytes -gt 0) { try { $soNow = (Get-Item -LiteralPath $destSo).Length } catch {} }
        $mismatch = @()
        foreach ($rel in $script:payloadFiles) {
            try {
                $wantLen = (Get-Item -LiteralPath (Join-Path $source $rel)).Length
                $gotLen = -1
                try { $gotLen = (Get-Item -LiteralPath (Join-Path $AppDir $rel)).Length } catch {}
                if ($wantLen -ne $gotLen) { $mismatch += $rel }
            } catch { $mismatch += $rel }
        }
        $detail = 'exe=' + $exeNow + '/' + $exeBytes + ' appso=' + $soNow + '/' + $soBytes + ' mismatched=' + $mismatch.Count
        if ($mismatch.Count -gt 0) { $detail = $detail + ' [' + (($mismatch | Select-Object -First 5) -join ',') + ']' }
        if ($exeNow -eq $exeBytes -and $soNow -eq $soBytes -and $mismatch.Count -eq 0) { $verified = $true; break }
        Write-Log ('COPY_VERIFY_RETRY attempt=' + ($i + 1) + ' ' + $detail)
        Start-Sleep -Milliseconds 500
    }
    Write-Log ('VERIFY ' + $detail + ' ok=' + $verified)
    if (-not $verified) { throw ('copy verification failed: ' + $detail) }

    # Version check: the exe carries the pubspec version as ProductVersion. If it
    # still says the old version, the copy silently did not take effect and starting
    # the app would only show the old version again.
    $installed = ''
    try { $installed = [string](Get-Item -LiteralPath $destExe).VersionInfo.ProductVersion } catch {}
    Write-Log ('VERSION target=' + $TargetVersion + ' installed=' + $installed)
    $want = ($TargetVersion -split '\+')[0]
    $got = ($installed -split '\+')[0]
    if (-not [string]::IsNullOrEmpty($want) -and -not [string]::IsNullOrEmpty($got) -and $want -ne $got) {
        throw ('installed version mismatch: want ' + $want + ' got ' + $got)
    }

    # Install verified: leave the previous version for the new build's update guide.
    try {
        $rd = Join-Path $AppDir 'data'
        if (-not (Test-Path -LiteralPath $rd)) { New-Item -ItemType Directory -Path $rd -Force | Out-Null }
        [IO.File]::WriteAllText((Join-Path $rd 'update_from.txt'), $fromVersion, (New-Object System.Text.UTF8Encoding($false)))
        Write-Log ('UPDATE_FROM ' + $fromVersion)
    } catch { Write-Log ('UPDATE_FROM_WRITE_FAILED ' + $_.Exception.Message) }

    $proc = Start-AppProcess
    $healthy = $false
    $exitCode = 'n/a'
    if ($null -ne $proc) {
        $healthy = $true
        try {
            $proc.WaitForExit(30000) | Out-Null
            if ($proc.HasExited) { $healthy = $false; $exitCode = [string]$proc.ExitCode }
        } catch {}
    }
    Write-Log ('HEALTH ' + $healthy + ' exit=' + $exitCode)
    if (-not $healthy) {
        if ($null -ne $proc) { try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {} }
        Restore-ProgramFiles
        Write-Result 'rolled_back' ('new version exited right after start (exit=' + $exitCode + ')')
        Start-Sleep -Milliseconds 800
        Start-AppProcess | Out-Null
    } else {
        Write-Log 'ROLLED_FORWARD'
    }
    Write-Log 'DONE'
} catch {
    Write-Log ('ERROR ' + $_.Exception.Message)
    # A failed copy must not leave the user with no app at all.
    try {
        Restore-ProgramFiles
        Write-Result 'failed' ('update failed: ' + $_.Exception.Message)
        Start-AppProcess | Out-Null
    } catch { Write-Log ('RECOVERY_FAILED ' + $_.Exception.Message) }
    Copy-LogAway
    throw
}
Copy-LogAway
Write-Log ('CLEANUP_START ' + $Cleanup + ' dir=' + $TempDir)
if ($Cleanup) {
    Start-Sleep -Seconds 2
    $removed = $false
    for ($i = 0; $i -lt 8; $i++) {
        try { Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction Stop; $removed = $true; break } catch {}
        Start-Sleep -Seconds 1
    }
    if (-not $removed) {
        Write-Log 'CLEANUP_PS_FAILED try dotnet'
        try { [IO.Directory]::Delete($TempDir, $true); $removed = $true } catch {}
    }
    if (-not $removed) {
        Write-Log 'CLEANUP_DOTNET_FAILED try rd'
        cmd /c rd /s /q "$TempDir" 2>$null
    }
    Write-Log ('CLEANUP_DONE exists=' + (Test-Path $TempDir))
}
''';}

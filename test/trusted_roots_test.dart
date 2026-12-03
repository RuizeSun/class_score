import 'package:flutter_test/flutter_test.dart';
import 'package:class_score/services/trusted_roots.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(TrustedRoots.debugReset);

  test('内置根证书包能加载并被 SecurityContext 接受', () async {
    final context = await TrustedRoots.merged();
    expect(context, isNotNull, reason: 'assets/cacert.pem 必须随包发布');
    // 同一份内容第二次取应命中缓存（不再读 asset）。
    final again = await TrustedRoots.merged();
    expect(identical(context, again), isTrue);
  });

  test('注入的空证书包不会被当成可用上下文', () async {
    TrustedRoots.loadBundle = () async => '';
    expect(await TrustedRoots.merged(), isNull);
  });

  test('加载抛异常时返回 null，不把检查更新整个拖挂', () async {
    TrustedRoots.loadBundle = () async => throw StateError('asset missing');
    expect(await TrustedRoots.merged(), isNull);
  });
}

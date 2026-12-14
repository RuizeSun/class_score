import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 修改解锁 PIN：校验当前 PIN、拒绝非法新 PIN、成功后旧 PIN 立即失效并持久化。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_pin_change');
    DatabaseHelper.dbDirOverride = p.join(root.path, 'data');
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test('changePin：当前 PIN 错误 / 新 PIN 不合法时拒绝，成功后新 PIN 生效', () async {
    final auth = AuthProvider();
    await auth.setPin('123456');
    expect(auth.isPinSet, isTrue);

    expect(await auth.changePin('000000', '654321'), isFalse);
    expect(auth.verifyPin('123456'), isTrue, reason: '校验失败时不能改掉 PIN');

    expect(await auth.changePin('123456', '12345'), isFalse);
    expect(await auth.changePin('123456', 'abcdef'), isFalse);
    expect(auth.verifyPin('123456'), isTrue);

    expect(await auth.changePin('123456', '654321'), isTrue);
    expect(auth.verifyPin('123456'), isFalse);
    expect(auth.verifyPin('654321'), isTrue);
    // 保持解锁状态（改 PIN 发生在设置页，不应该把自己锁在外面）
    expect(auth.isUnlocked, isTrue);

    // 持久化：新实例读到的是新 PIN
    final again = AuthProvider();
    await again.init();
    expect(again.verifyPin('654321'), isTrue);
    expect(again.verifyPin('123456'), isFalse);
    auth.dispose();
    again.dispose();
  });
}

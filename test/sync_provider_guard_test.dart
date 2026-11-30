import 'dart:io';

import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 防止「单例服务被当成 Provider 用」这类运行时崩溃再发生。
///
/// 起因：曾经在 home_page.dart 写过 `context.select<SyncService, bool>(...)`，
/// 而 SyncService 是单例、没有注册进 MultiProvider，运行时直接抛
/// ProviderNotFoundException，整个主页白屏。
/// 当时的 widget 测试全绿 —— 因为没有任何用例真的去 pump HomePage。
void main() {
  test('页面里不能通过 Provider 取 SyncService（它没注册进 MultiProvider）', () {
    final sources = <String>[
      'lib/pages/core/home_page.dart',
      'lib/pages/core/home_status_bar.dart',
      'lib/pages/core/sync_status_button.dart',
      'lib/pages/settings/sync_settings_view.dart',
    ];
    // 只看真正的代码行：注释里为了说明「不要这么写」而引用这个模式是允许的。
    final pattern = RegExp(r'context\.(select|watch|read)<SyncService[>,]');
    for (final path in sources) {
      final code = File(path)
          .readAsLinesSync()
          .where((line) {
            final trimmed = line.trimLeft();
            return !trimmed.startsWith('//') && !trimmed.startsWith('*');
          })
          .join('\n');
      expect(
        pattern.hasMatch(code),
        isFalse,
        reason: '@@path 里不能通过 Provider 取 SyncService：'
            '它是单例服务，没注册进 MultiProvider，取了会抛 '
            'ProviderNotFoundException 并炸掉整个页面。请用 SyncService.instance。',
      );
    }
  });

  test('main.dart 的 Provider 注册表里没有 SyncService', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(
      RegExp(
        r'ChangeNotifierProvider\(create: \(_\) => SyncService',
      ).hasMatch(source),
      isFalse,
      reason: 'SyncService 是单例服务，不该被注册成 Provider。',
    );
  });

  test('SyncService 是单例', () {
    expect(SyncService.instance, same(SyncService.instance));
  });
}

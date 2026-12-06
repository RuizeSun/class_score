import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 设置页「去 Material 3」的源码守卫。
///
/// 用户反馈原话：「系统设置里仍大面积使用 Material 3 的设计风格，请修改为
/// 液态玻璃风格。」修完之后最容易复发的是**新加设置项时又写回一个 ListTile /
/// AlertDialog / SnackBar**——它们不会编译失败，也不会有测试失败，只会让这一页
/// 慢慢退回 Material 3。所以把「不许出现」直接变成一条测试。
///
/// 白名单是刻意很窄的：
/// - `CircularProgressIndicator` / `LinearProgressIndicator`（不定进度）：
///   `GlassProgressIndicator` 的不定态会 `repeat()`，把 `pumpAndSettle` 挂死；
///   它属于「动画状态」而不是 Material 表面。
/// - `Scaffold` / `Drawer`：路由骨架，不是内容表面。
/// - `settings_glass.dart` 里的 `showDialog`：只用来给玻璃面板提供路由与遮罩，
///   面板本体是 `GlassContainer`。
///
/// 匹配规则是「前面不能紧挨标识符字符」——这样 `GlassListTile(`、
/// `SettingsGroupCard(`、`GlassSwitchTile(` 这类玻璃控件不会被误判，
/// 而裸的 `ListTile(` / `Card(` 一定会被抓到。
final _forbidden = <RegExp>[
  RegExp(r'(?<![A-Za-z0-9_])ListTile\('),
  RegExp(r'(?<![A-Za-z0-9_])SwitchListTile\('),
  RegExp(r'(?<![A-Za-z0-9_])CheckboxListTile\('),
  RegExp(r'(?<![A-Za-z0-9_])RadioListTile\('),
  RegExp(r'(?<![A-Za-z0-9_])AlertDialog\('),
  RegExp(r'(?<![A-Za-z0-9_])SimpleDialog\('),
  RegExp(r'(?<![A-Za-z0-9_])showDialog<'),
  RegExp(r'(?<![A-Za-z0-9_])TextButton\('),
  RegExp(r'(?<![A-Za-z0-9_])FilledButton\('),
  RegExp(r'(?<![A-Za-z0-9_])ElevatedButton\('),
  RegExp(r'(?<![A-Za-z0-9_])OutlinedButton\('),
  RegExp(r'(?<![A-Za-z0-9_])Card\('),
  RegExp(r'(?<![A-Za-z0-9_])Divider\('),
  RegExp(r'(?<![A-Za-z0-9_])AppBar\('),
  RegExp(r'PopupMenuButton'),
  RegExp(r'PopupMenuItem'),
  RegExp(r'(?<![A-Za-z0-9_])MenuAnchor\('),
  RegExp(r'(?<![A-Za-z0-9_])SnackBar\('),
  RegExp(r'(?<![A-Za-z0-9_])InkWell\('),
];

/// 允许出现的文件级例外（见上面的说明）。
const _allowShowDialog = {'settings_glass.dart'};

/// 去掉行尾行注释，避免「注释里提到 PopupMenuButton」也被判违规。
String _stripLineComment(String line) {
  final index = line.indexOf('//');
  return index < 0 ? line : line.substring(0, index);
}

void main() {
  test('lib/pages/settings 下不再使用 Material 3 的列表 / 对话框 / 提示条', () {
    final dir = Directory('lib/pages/settings');
    expect(dir.existsSync(), isTrue, reason: '找不到 lib/pages/settings');

    final offenders = <String>[];
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final name = entity.uri.pathSegments.last;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = _stripLineComment(lines[i]);
        for (final pattern in _forbidden) {
          if (pattern.pattern.contains('showDialog') &&
              _allowShowDialog.contains(name)) {
            continue;
          }
          if (pattern.hasMatch(code)) {
            offenders.add(
              '$name:${i + 1}  ${pattern.pattern}  →  ${lines[i].trim()}',
            );
          }
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          '设置页应该只用液态玻璃控件（SettingsGroupCard / GlassListTile / '
          'GlassSwitchTile / GlassDialog / GlassMenu / showSettingsMessage）。\n'
          '发现以下 Material 3 用法：\n${offenders.join('\n')}',
    );
  });

  test('设置页不再直接调 ScaffoldMessenger.showSnackBar', () {
    final dir = Directory('lib/pages/settings');
    final offenders = <String>[];
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final name = entity.uri.pathSegments.last;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = _stripLineComment(lines[i]);
        if (code.contains('showSnackBar')) {
          offenders.add('$name:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '统一用 showSettingsMessage（GlassToast），不要再弹 Material SnackBar：'
          '${offenders.join(', ')}',
    );
  });
}

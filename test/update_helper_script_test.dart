import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 更新脚本（`_updaterScript`）的源码守卫。
///
/// 这个脚本跑在用户机器上的一个独立 PowerShell 进程里，`flutter test` 与
/// `flutter analyze` 都不会执行它——写错了只会表现为「更新完之后还是旧版本」，
/// 而且每一步都不会报错。2026-12-07 一体机上就是这么踩的：
///
/// - 复制失败（exe 被旧进程 / 杀软占用）时直接 throw，安装目录被留在
///   「新 app.so + 旧 exe」的半新半旧状态，应用再也起不来；
/// - 失败路径没有复制日志，临时目录一清就再也拿不到现场；
/// - Dart 侧 6 秒轮询超时后抛异常但**没杀脚本**，脚本变成孤儿，等主进程
///   退出后自己把文件换掉——用户点「取消更新」之后关掉应用，反而突然弹出
///   新版本。
///
/// 这些都是纯文本可判定的，所以钉成测试。
String _updaterScript() {
  final source = File('lib/services/update_service.dart').readAsStringSync();
  final start = source.indexOf("r'''");
  final end = source.lastIndexOf("'''");
  expect(start, greaterThan(0), reason: '找不到 _updaterScript 的起始 r\'\'\'');
  expect(end, greaterThan(start), reason: '找不到 _updaterScript 的结束 \'\'\'');
  return source.substring(start + 4, end);
}

void main() {
  test('更新脚本必须是纯 ASCII（PowerShell 5.1 无 BOM 会按 GBK 解码吞换行）', () {
    final script = _updaterScript();
    final offenders = <String>[];
    final lines = script.split('\n');
    for (var i = 0; i < lines.length; i++) {
      for (final rune in lines[i].runes) {
        if (rune > 126) {
          offenders.add('第 ${i + 1} 行: ${lines[i].trim()}');
          break;
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '更新脚本必须全是 ASCII。发现非 ASCII 字符：\n${offenders.join('\n')}',
    );
  });

  test('更新脚本不能包含 \'\'\'（会提前结束 Dart 的原始字符串）', () {
    expect(_updaterScript().contains("'''"), isFalse);
  });

  test('复制失败必须重试，而不是第一次失败就把目录留在半新半旧', () {
    final script = _updaterScript();
    expect(script, contains('COPY_RETRY'));
    expect(
      RegExp(r'for \(\$i = 0; \$i -lt \d+; \$i\+\+\)').hasMatch(script),
      isTrue,
      reason: '复制阶段必须有重试循环',
    );
  });

  test('任何失败都要回滚并重新启动应用，不能把用户丢在没有应用的桌面上', () {
    final script = _updaterScript();
    // 主 try 的 catch：定位到那个会重新抛出（throw）的 catch 块。
    final marker = script.indexOf("Write-Log ('ERROR ' + \$_.Exception.Message)");
    expect(marker, greaterThan(0), reason: '找不到主流程的错误日志行');
    final catchBlock = script.substring(marker);
    expect(
      catchBlock,
      contains('Restore-ProgramFiles'),
      reason: 'catch 分支必须回滚程序文件',
    );
    expect(
      catchBlock,
      contains('Start-AppProcess'),
      reason: 'catch 分支必须把应用重新启动起来',
    );
    expect(
      catchBlock,
      contains('Copy-LogAway'),
      reason: 'catch 分支必须把日志复制出去，否则临时目录一清就没了现场',
    );
  });

  test('快照必须覆盖 data/ 下的程序文件（app.so / icudtl.dat / flutter_assets）', () {
    final script = _updaterScript();
    expect(
      script,
      contains(r"'score.db', 'score.db-wal', 'score.db-shm'"),
      reason: '快照要排除的应该是用户数据（score.db），而不是整个 data/ 目录',
    );
    expect(
      script,
      contains(r'$dataDir'),
      reason: '快照必须遍历 data/ 并把程序文件也存下来',
    );
  });

  test('Dart 侧超时放弃时必须杀掉更新脚本，不能留孤儿进程', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(
      source.contains('helperProcess.kill()'),
      isTrue,
      reason: '超时抛异常前必须 kill 掉 helper，否则它会在主进程退出后偷偷替换文件',
    );
  });

  test('Dart 侧要把日志复制路径交给脚本（临时目录会被清理）', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source.contains("'-LogCopy'"), isTrue);
    expect(source.contains('class_score_update_last.log'), isTrue);
  });
}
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

  test('快照/复制/回滚都按 payload 清单逐文件进行，绝不递归遍历整个 AppDir', () {
    // 2026-12-15 一体机（安装目录 D:\\Release）：快照阶段把整个 AppDir 递归
    // 复制到 Temp，其中混有别的软件留下的超长路径（Program Files\\ChinaEdu\\...
    // \\WebView2\\component_crx_cache\\...），Copy-Item 报「未能找到路径…的一部分」，
    // 更新永远起不来。现在只快照/复制 release.zip 实际带到的文件。
    final script = _updaterScript();
    expect(
      script,
      isNot(contains(r"$_.Name -notin @('data', 'backups')")),
      reason: '不能再按「AppDir 下除 data/backups 之外全部复制」的方式做快照',
    );
    expect(
      script,
      isNot(contains(r"Copy-Item -Path (Join-Path $script:snapshotDir '*') -Destination $AppDir")),
      reason: '回滚不能整目录拷回，只能按清单还原',
    );
    expect(
      script,
      isNot(contains(r"Copy-Item -Path (Join-Path $source '*') -Destination $AppDir")),
      reason: '安装也要按 payload 清单逐文件复制，避免碰到无关目录/用户数据',
    );
    expect(script, contains('PAYLOAD files='));
    expect(script, contains('SNAPSHOT files='));
    expect(script, contains(r'foreach ($rel in $script:payloadFiles)'),
        reason: '快照与安装都必须遍历 payload 清单');
    expect(script, contains(r'foreach ($rel in $script:oldFiles)'),
        reason: '回滚必须逐个还原旧文件');
    expect(script, contains(r'foreach ($rel in $script:newFiles)'),
        reason: '回滚必须删除新版本新增、旧版本没有的文件');
  });

  test('用户数据永远不进快照、不被复制、不被回滚删除', () {
    final script = _updaterScript();
    expect(script, contains('function Test-UserDataPath'));
    for (final name in <String>[
      r"'data\score.db'",
      r"'data\score.db-wal'",
      r"'data\score.db-shm'",
      r"'data\score.db-journal'",
    ]) {
      expect(script, contains(name), reason: '缺少受保护用户数据：$name');
    }
    expect(script, contains(r"StartsWith('backups\')"));
    expect(script, contains(r"StartsWith('data\backups\')"));
    expect(script, contains('PAYLOAD_SKIP_USERDATA'),
        reason: 'payload 里混入用户数据文件时必须跳过并留痕');
    expect(script, contains(r'$script:oldFiles += $rel'),
        reason: '只有实际存在的旧文件才进入回滚清单');
  });

  test('回滚按文件容错并统计结果，单个文件失败不会吞掉整次回滚', () {
    final script = _updaterScript();
    expect(script, contains('ROLLBACK_ITEM_FAILED'));
    expect(script, contains('ROLLBACK_REMOVE_FAILED'));
    expect(script, contains('ROLLBACK_COPIED restored='));
  });

  test('Dart 侧超时放弃时必须杀掉更新脚本，不能留孤儿进程', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(
      source.contains('helperProcess.kill()'),
      isTrue,
      reason: '超时抛异常前必须 kill 掉 helper，否则它会在主进程退出后偷偷替换文件',
    );
  });

  test('复制重试窗口必须撑过杀软扫描（≥12 次），不能 4 秒就放弃', () {
    final script = _updaterScript();
    final match = RegExp(r'for \(\$i = 0; \$i -lt (\d+); \$i\+\+\)')
        .allMatches(script)
        .map((m) => int.parse(m.group(1)!))
        .toList();
    expect(match, isNotEmpty);
    expect(match.any((n) => n >= 12), isTrue,
        reason: '复制重试次数太少：低配一体机上杀软常把新 exe 按住十几秒，'
            '提前放弃会走回滚，用户看到的就是「更新完还是旧版本」');
  });

  test('复制后必须按字节校验落盘，并核对已安装 exe 的版本号', () {
    final script = _updaterScript();
    expect(script, contains('COPY_VERIFY_RETRY'),
        reason: '必须校验复制结果，否则被跳过的旧 exe 会被当成成功');
    expect(script, contains('ProductVersion'),
        reason: '必须读已安装 exe 的 ProductVersion，确认真的是新版本');
    expect(script, contains('installed version mismatch'));
  });

  test('传给脚本的目标版本必须是新版本号，不能是当前运行的旧版本', () {
    final service = File('lib/services/update_service.dart').readAsStringSync();
    final dialog = File('lib/pages/settings/update_dialog.dart').readAsStringSync();
    expect(service, contains('required String targetVersion'));
    expect(dialog, contains('targetVersion: widget.update.latestVersion'),
        reason: '安装入口必须把待安装的新版本号传给 installUpdate');
    // installUpdate 方法体内不能再通过 PackageInfo.fromPlatform() 取目标版本。
    final start = service.indexOf('Future<void> installUpdate(');
    final end = service.indexOf('static const String _updaterScript', start);
    expect(start, greaterThan(0));
    expect(end, greaterThan(start));
    final body = service.substring(start, end);
    expect(body.contains('PackageInfo.fromPlatform()'), isFalse,
        reason: 'PackageInfo.fromPlatform() 读到的是当前运行的旧版本；'
            '1.7.5→1.7.6 会把 1.7.5 当目标，新 exe 复制完必然版本不匹配回滚');
    expect(body, contains(r"'-TargetVersion'"));
    expect(body, contains('expectedVersion'));
  });

  test('失败结论必须落到 data/update_result.txt 供下次启动展示', () {
    final script = _updaterScript();
    expect(script, contains('update_result.txt'));
    expect(script, contains(r"Join-Path $AppDir 'data'"),
        reason: '结果文件必须写在 data/ 下：回滚只还原快照里已有的文件，'
            '新写的文件才会留下来');
    expect(script, contains("Write-Result 'rolled_back'"));
    expect(script, contains("Write-Result 'failed'"));
    expect(script, contains(r'[switch]$Cleanup'));
  });

  test('Dart 侧退出更新不能走 exit(0)，必须用原生 quit_now', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source, contains('_quitForUpdate'));
    expect(source, contains('TrayService.quitNow()'),
        reason: 'exit(0) 会跑 DllMain(PROCESS_DETACH)，multi_window 子引擎析构 '
            '实测 4.8 秒，窗口在这段时间是「未响应」的');
    expect(source, contains("'-TargetVersion'"));
  });

  test('启动时要消费上次更新的失败结论', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('consumeUpdateResult'));
    expect(main, contains('showUpdateResultNotice'));
  });

  test('Dart 侧要把日志复制路径交给脚本（临时目录会被清理）', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source.contains("'-LogCopy'"), isTrue);
    expect(source.contains('class_score_update_last.log'), isTrue);
  });
}
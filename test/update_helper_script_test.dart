import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:class_score/services/update_service.dart';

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

  test('payload 相对路径必须按解析后的长路径截取（8.3 短名 TEMP 回归）', () {
    // 2026-12-21 一体机（TEMP=C:\Users\ADMINI~1\AppData\Local\Temp）：
    // Get-ChildItem -LiteralPath <短名> 返回的 FullName 是长名
    // （...\Administrator\...），而 $src 仍是短名，Substring($src.Length) 把
    // 相对路径截错，报「payload has no class_score.exe」并回滚（restored=0）。
    // 必须先用 Get-Item 把 $source 解析成长路径，再按 $src.Length + 1 截取。
    final script = _updaterScript();
    expect(
      script,
      contains(r'try { $source = (Get-Item -LiteralPath $source -Force).FullName } catch {}'),
      reason: '必须把源目录解析为长路径后再计算相对路径',
    );
    final resolveAt =
        script.indexOf(r'$source = (Get-Item -LiteralPath $source -Force).FullName');
    final srcAt = script.indexOf(r"$src = $source.TrimEnd('\')");
    expect(resolveAt, greaterThan(0));
    expect(srcAt, greaterThan(resolveAt),
        reason: '解析长路径必须发生在 TrimEnd 取 src 之前');
    expect(
      script,
      isNot(contains(r'$rel = $f.FullName.Substring($src.Length).TrimStart')),
      reason: '不能再用短名长度的 src 去截长名 FullName',
    );
    expect(script, contains(r'$rel = $full.Substring($src.Length + 1)'));
    expect(
      script,
      contains(
        r"if (-not $full.StartsWith($src + '\', [StringComparison]::OrdinalIgnoreCase))",
      ),
      reason: '相对路径必须校验仍在源目录内，否则宁可报错也不能把文件复制到别处',
    );
    expect(script, contains('PAYLOAD_MISSING'),
        reason: 'exe 真的缺失时要留下实际 payload 清单，便于排障');
  });

  test('等待旧进程必须有上限，不能无限阻塞（PS 5.1 的 Wait-Process 没有 -Timeout）', () {
    final script = _updaterScript();
    expect(script, contains(r'while ($waited -lt 30000)'),
        reason: '旧进程等待必须是带 30 秒上限的轮询');
    expect(script, contains('WAIT_TIMEOUT'), reason: '超时后要留日志并继续降级，而不是无限等');
    expect(script, isNot(contains(r'Wait-Process -Id $OldPid')),
        reason: '不能再用没有超时的 Wait-Process');
  });

  test('复制后必须校验全部 payload 文件（不只 exe/app.so），并给杀软更长的释放窗口', () {
    final script = _updaterScript();
    expect(script, contains('mismatched='));
    expect(script, contains(r'for ($i = 0; $i -lt 20; $i++)'),
        reason: '校验重试窗口应扩到 20 次');
    final verifyAt = script.indexOf('mismatched=');
    expect(verifyAt, greaterThan(0));
    final verifySection = script.substring(
      verifyAt - 1200 < 0 ? 0 : verifyAt - 1200,
      verifyAt + 900 > script.length ? script.length : verifyAt + 900,
    );
    expect(verifySection, contains(r'foreach ($rel in $script:payloadFiles)'),
        reason: '校验必须遍历完整 payload 清单');
    expect(script, contains(r"file=' + $rel"));
  });

  test('启动/清理都要有降级重试，不能一次失败就放弃', () {
    final script = _updaterScript();
    expect(script, contains('START_FAILED attempt='), reason: '启动应用失败要重试');
    expect(script, contains(r'$attempt -lt 3'));
    expect(script, contains(r'[IO.Directory]::Delete($TempDir, $true)'),
        reason: '清理失败要有 .NET 兜底');
    expect(script, contains('CLEANUP_DOTNET_FAILED'));
  });

  test('解压必须有三级降级链：Expand-Archive → .NET ZipFile → tar.exe', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source, contains('extractUpdateZip'));
    expect(source, contains('Expand-Archive -LiteralPath '));
    expect(source, contains('[System.IO.Compression.ZipFile]::ExtractToDirectory('));
    expect(source, contains("Process.run('tar.exe'"));
    expect(source, contains('-ErrorAction Stop'));
    expect(source, contains('已依次尝试 Expand-Archive、.NET ZipFile、tar.exe'));
    expect(source, contains('hasExe()'), reason: '每级解压后都要确认 exe 真的落盘');
  });

  test('PowerShell 路径参数用单引号转义（防变量与反引号被展开）', () {
    expect(UpdateService.psQuote(r'C:\Users\a$b\Temp'), r"'C:\Users\a$b\Temp'");
    expect(UpdateService.psQuote("it's"), "'it''s'");
    expect(UpdateService.psQuote(r'C:\x`y'), r"'C:\x`y'");
  });

  test('更新前快照要多级降级（标准目录 → 临时目录 → LOCALAPPDATA），不能静默无快照硬升', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    final backup = File('lib/services/backup_service.dart').readAsStringSync();
    expect(source, contains('class_score_preupdate_backups'));
    expect(source, contains("Platform.environment['LOCALAPPDATA']"));
    expect(source, contains('createSnapshotIn(dir)'));
    expect(source, contains('更新前数据库快照失败'));
    expect(backup, contains('Future<String?> createSnapshotIn(String directory)'));
    expect(backup, contains(r'_snapshot(path)'),
        reason: '备用位置内部仍走 VACUUM INTO → 关库复制');
  });

  test('Dart 侧安装入口的并发/中断/编码/大小校验加固', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source, contains(r'class_score_update_helper_$pid.ps1'));
    final errorAt = source.indexOf("if (text.contains('ERROR'))");
    expect(errorAt, greaterThan(0));
    expect(source.substring(errorAt, errorAt + 260), contains('helperProcess.kill()'),
        reason: '脚本报错时也要结束 helper，不能留孤儿进程');
    expect(source, contains(r"text.startsWith('\uFEFF')"));
    expect(source, contains('received != update.assetSizeBytes'));
  });

  test('自动更新失败时给出可操作的手动安装兜底指引', () {
    final dialog = File('lib/pages/settings/update_dialog.dart').readAsStringSync();
    expect('手动下载 release.zip'.allMatches(dialog).length, greaterThanOrEqualTo(2),
        reason: '错误态与下次启动的结果弹窗都要给手动安装指引');
  });

  test('快照与回滚阶段也要有重试降级（杀软/占用短暂锁住旧文件时不直接失败）', () {
    final script = _updaterScript();
    expect(script, contains('SNAPSHOT_RETRY'));
    expect(script, contains('snapshot failed after 12 attempts'));
    expect(script, contains(r'for ($i = 0; $i -lt 12; $i++)'), reason: '快照整轮重试 12 次');
    expect(script, contains(r'for ($attempt = 0; $attempt -lt 5; $attempt++)'),
        reason: '回滚逐文件重试 5 次');
    expect(script, contains(r"if ($msg.Contains('snapshot missing'))"),
        reason: '快照缺失的文件不该无意义重试');
    // 快照失败时还没有改动任何程序文件，不应让 catch 去「回滚」半份快照
    final failAt = script.indexOf('snapshot failed after 12 attempts');
    expect(failAt, greaterThan(0));
    final beforeFail = script.substring(failAt - 260, failAt);
    expect(beforeFail, contains(r'$script:oldFiles = @()'));
    expect(beforeFail, contains(r'$script:newFiles = @()'));
  });

  test('更新成功后写入 data/update_from.txt，回滚时清理，供新版本展示更新导览', () {
    final script = _updaterScript();
    expect(script, contains('update_from.txt'));
    expect(script, contains('FROM_VERSION'));
    expect(script, contains('UPDATE_FROM '));
    // 旧版本号必须在覆盖任何程序文件之前读取（快照之后 exe 可能已被换掉）。
    final fromAt = script.indexOf(r"Write-Log ('FROM_VERSION ' + $fromVersion)");
    final copyAt = script.indexOf('COPY_RETRY');
    expect(fromAt, greaterThan(0));
    expect(copyAt, greaterThan(fromAt), reason: '旧版本号必须在复制新文件之前读取');
    // 标记必须在复制校验与版本校验都通过之后、启动新进程之前写入。
    final verifyAt = script.indexOf(r"Write-Log ('VERIFY ' + $detail + ' ok=' + $verified)");
    final writeAt = script.indexOf('UPDATE_FROM_WRITE_FAILED');
    final startAt = script.indexOf(r'$proc = Start-AppProcess');
    expect(verifyAt, greaterThan(0));
    expect(writeAt, greaterThan(verifyAt), reason: '校验通过前不能写更新来源标记');
    expect(startAt, greaterThan(writeAt), reason: '新版本启动前必须写好来源标记');
    // 回滚时删掉标记，避免旧版本（或回滚后的版本）误以为刚刚完成升级。
    final restoreStart = script.indexOf('function Restore-ProgramFiles {');
    final restoreEnd = script.indexOf('function Start-AppProcess', restoreStart);
    expect(restoreStart, greaterThan(0));
    expect(restoreEnd, greaterThan(restoreStart));
    final restoreBody = script.substring(restoreStart, restoreEnd);
    expect(restoreBody, contains('update_from.txt'));
    expect(restoreBody, contains('Remove-Item'));
  });
}

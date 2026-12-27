import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 发布说明链路守卫：GitHub / Gitee Release 与应用内更新导览必须读同一份
/// CHANGELOG.md，避免两边各写一套「Automated release for version x」。
void main() {
  test('extract-release-notes.ps1 从 CHANGELOG.md 提取 1.8.0 段落（UTF-8 输出）', () async {
    if (!Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('cs_notes_');
    try {
      final out = '${dir.path}${Platform.pathSeparator}notes.md';
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        'scripts/extract-release-notes.ps1',
        '-Version',
        '1.8.0',
        '-OutFile',
        out,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final text = await File(out).readAsString();
      expect(text, contains('### Feat · 新功能'));
      expect(text, contains('更新导览'));
      expect(text, isNot(contains('## 1.8.0')));
      expect(text, isNot(contains('1.7.10')));
      // 输出文件必须是 UTF-8 无 BOM（GitHub / Gitee 才能正确渲染中文）。
      final bytes = await File(out).readAsBytes();
      expect(bytes.length, greaterThanOrEqualTo(3));
      expect(bytes.sublist(0, 3), isNot([0xEF, 0xBB, 0xBF]));
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('缺失版本默认失败；-AllowMissing 时成功且不写文件', () async {
    if (!Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('cs_notes_missing_');
    try {
      final out = '${dir.path}${Platform.pathSeparator}notes.md';
      final strict = await Process.run('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        'scripts/extract-release-notes.ps1',
        '-Version',
        '9.9.9',
        '-OutFile',
        out,
      ]);
      expect(strict.exitCode, isNot(0), reason: '发版缺 UpdateLog 必须失败，不能静默发出去');
      expect(await File(out).exists(), isFalse);

      final allow = await Process.run('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        'scripts/extract-release-notes.ps1',
        '-Version',
        '9.9.9',
        '-AllowMissing',
      ]);
      expect(allow.exitCode, 0, reason: '${allow.stdout}\n${allow.stderr}');
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('GitHub workflow 发版前校验 UpdateLog 并用它作为 Release 说明', () {
    final workflow = File('.github/workflows/flutter.yml').readAsStringSync();
    expect(workflow, contains('name: Verify UpdateLog'));
    expect(workflow, contains('extract-release-notes.ps1'));
    expect(workflow, contains('--notes-file'));
    // 校验步骤必须排在打包/创建 Release 之前，缺日志时不能先打 tag。
    final verifyAt = workflow.indexOf('name: Verify UpdateLog');
    final packageAt = workflow.indexOf('name: Package Release');
    final createAt = workflow.indexOf('name: Create Tag and Release');
    expect(verifyAt, greaterThan(0));
    expect(packageAt, greaterThan(verifyAt));
    expect(createAt, greaterThan(verifyAt));
  });

  test('Gitee 镜像脚本用 CHANGELOG 段落写 Release 正文与 latest.json notes', () {
    final mirror = File('scripts/mirror-to-gitee.ps1').readAsStringSync();
    expect(mirror, contains('extract-release-notes.ps1'));
    expect(RegExp(r'body\s*=\s*\$notes').hasMatch(mirror), isTrue,
        reason: 'Gitee Release 正文必须是 CHANGELOG 的版本段');
    expect(RegExp(r'notes\s*=\s*\$notes').hasMatch(mirror), isTrue,
        reason: 'latest.json 的 notes 必须是 CHANGELOG 的版本段');
    expect(mirror, contains('Invoke-RestMethod -Method Patch'),
        reason: '复用已有 Release 时也要把说明同步成最新更新日志');
  });

  test('发布说明提取脚本必须纯 ASCII（PowerShell 5.1 无 BOM 会按 GBK 解码）', () {
    final source = File('scripts/extract-release-notes.ps1').readAsStringSync();
    final offenders = <String>[];
    final lines = source.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].codeUnits.any((unit) => unit > 126)) {
        offenders.add('第 ${i + 1} 行: ${lines[i].trim()}');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}

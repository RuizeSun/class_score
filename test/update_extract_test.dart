import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:class_score/services/update_service.dart';

/// 真实调用解压降级链的集成测试（仅 Windows）：不依赖真实发布包，现场用
/// Compress-Archive 生成小 zip，再走 extractUpdateZip 的 Expand-Archive 主路径。
void main() {
  test('extractUpdateZip 真实解压小 zip 并确认 exe 落盘', () async {
    if (!Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('cs_extract_test_');
    try {
      final src = Directory(p.join(root.path, 'src'));
      await src.create(recursive: true);
      await File(p.join(src.path, 'class_score.exe')).writeAsString('stub-exe');
      final data = Directory(p.join(src.path, 'data'));
      await data.create();
      await File(p.join(data.path, 'app.so')).writeAsString('stub-so');
      final zip = p.join(root.path, 'release.zip');
      final packed = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'Compress-Archive -Path ' +
            UpdateService.psQuote(p.join(src.path, '*')) +
            ' -DestinationPath ' +
            UpdateService.psQuote(zip) +
            ' -Force',
      ]);
      expect(packed.exitCode, 0, reason: packed.stderr.toString());
      final out = p.join(root.path, 'extracted');
      await UpdateService.instance.extractUpdateZip(File(zip), out, 'class_score.exe');
      expect(File(p.join(out, 'class_score.exe')).existsSync(), isTrue);
      expect(File(p.join(out, 'data', 'app.so')).existsSync(), isTrue);
    } finally {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('extractUpdateZip 对坏包三级降级都失败后抛出带各级原因的错误', () async {
    if (!Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('cs_extract_bad_');
    try {
      final zip = File(p.join(root.path, 'release.zip'));
      await zip.writeAsString('this is not a zip');
      final out = p.join(root.path, 'extracted');
      await expectLater(
        UpdateService.instance.extractUpdateZip(zip, out, 'class_score.exe'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            allOf(
              contains('Expand-Archive'),
              contains('.NET ZipFile'),
              contains('tar.exe'),
            ),
          ),
        ),
      );
    } finally {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    }
  });
}
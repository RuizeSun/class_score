import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:class_score/services/update_guide_service.dart';
import 'package:class_score/services/update_log.dart';

void main() {
  final changelog = File('CHANGELOG.md').readAsStringSync();
  final service = UpdateGuideService.instance;

  tearDown(() {
    service.settingReader = null;
    service.settingWriter = null;
    service.updateFromReader = null;
    service.changelogLoader = null;
  });

  group('resolveGuide', () {
    test('全新安装不展示导览', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.8.0',
        lastRunVersion: null,
        updateFrom: null,
        hadExistingInstall: false,
        changelogMarkdown: changelog,
      );
      expect(info, isNull);
    });

    test('从 1.7.9 更新到 1.7.10：展示当前版本，来源为 1.7.9', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.7.10',
        lastRunVersion: '1.7.9',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      )!;
      expect(info.currentVersion, '1.7.10');
      expect(info.fromVersion, '1.7.9');
      expect(info.entries.map((e) => e.version).toList(), ['1.7.10']);
    });

    test('跨多个版本更新：展示区间内所有有日志的版本，从新到旧', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.8.0',
        lastRunVersion: '1.7.8',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      )!;
      expect(info.fromVersion, '1.7.8');
      expect(info.entries.map((e) => e.version).toList(), ['1.8.0', '1.7.10', '1.7.9']);
    });

    test('更新脚本留下的 updateFrom 优先于上次运行记录', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.8.0',
        lastRunVersion: '1.7.9',
        updateFrom: '1.7.8',
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      )!;
      expect(info.fromVersion, '1.7.8');
      expect(info.entries.map((e) => e.version).toList(), ['1.8.0', '1.7.10', '1.7.9']);
    });

    test('同版本不展示（已看过导览）', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.7.10',
        lastRunVersion: '1.7.10',
        updateFrom: '1.7.10',
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      );
      expect(info, isNull);
    });

    test('降级 / 回滚不展示', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.7.9',
        lastRunVersion: '1.7.10',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      );
      expect(info, isNull);
    });

    test('来源未知但数据库已存在（首次引入导览时的老用户升级）：只展示当前版本', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.7.10',
        lastRunVersion: null,
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      )!;
      expect(info.fromVersion, isNull);
      expect(info.entries.map((e) => e.version).toList(), ['1.7.10']);
    });

    test('更新标记文件存在但内容为空时按来源未知的升级处理', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.8.0',
        lastRunVersion: null,
        updateFrom: '',
        hadExistingInstall: false,
        changelogMarkdown: changelog,
      )!;
      expect(info.fromVersion, isNull);
      expect(info.entries.map((e) => e.version).toList(), ['1.8.0']);
    });

    test('来源与当前版本都带 v 前缀也能匹配', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: 'v1.7.10',
        lastRunVersion: 'v1.7.9',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      )!;
      expect(info.currentVersion, '1.7.10');
      expect(info.fromVersion, '1.7.9');
    });

    test('当前版本没有日志时不展示', () {
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '9.9.9',
        lastRunVersion: '1.7.9',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: changelog,
      );
      expect(info, isNull);
    });

    test('升级路径上完全没有日志（跳过所有空版本）时不展示', () {
      final sparse = '''
## 1.8.0
### Feat · 新功能
- 新功能
''';
      final info = UpdateGuideService.resolveGuide(
        currentVersion: '1.7.10',
        lastRunVersion: '1.7.9',
        updateFrom: null,
        hadExistingInstall: true,
        changelogMarkdown: sparse,
      );
      expect(info, isNull);
    });
  });

  group('loadPendingGuide', () {
    test('升级时返回导览且不立即写 last_run_version，markGuideShown 后才记录', () async {
      final stored = <String, String>{UpdateGuideService.lastRunVersionKey: '1.7.9'};
      service.settingReader = (key) async => stored[key];
      service.settingWriter = (key, value) async => stored[key] = value;
      service.updateFromReader = () async => null;
      service.changelogLoader = () async => changelog;

      final info = await service.loadPendingGuide(
        currentVersion: '1.7.10',
        hadExistingInstall: true,
      );
      expect(info, isNotNull);
      expect(info!.entries.map((e) => e.version).toList(), ['1.7.10']);
      expect(stored[UpdateGuideService.lastRunVersionKey], '1.7.9',
          reason: '用户还没关闭导览，不能先记为已看');

      await service.markGuideShown(info.currentVersion);
      expect(stored[UpdateGuideService.lastRunVersionKey], '1.7.10');
    });

    test('首次安装：不展示并记录基线版本', () async {
      final stored = <String, String>{};
      service.settingReader = (key) async => stored[key];
      service.settingWriter = (key, value) async => stored[key] = value;
      service.updateFromReader = () async => null;
      service.changelogLoader = () async => changelog;

      final info = await service.loadPendingGuide(
        currentVersion: '1.8.0',
        hadExistingInstall: false,
      );
      expect(info, isNull);
      expect(stored[UpdateGuideService.lastRunVersionKey], '1.8.0');
    });

    test('同版本不展示且不重复写入', () async {
      var writes = 0;
      final stored = <String, String>{UpdateGuideService.lastRunVersionKey: '1.7.10'};
      service.settingReader = (key) async => stored[key];
      service.settingWriter = (key, value) async {
        writes++;
        stored[key] = value;
      };
      service.updateFromReader = () async => null;
      service.changelogLoader = () async => changelog;

      final info = await service.loadPendingGuide(
        currentVersion: '1.7.10',
        hadExistingInstall: true,
      );
      expect(info, isNull);
      expect(writes, 0);
    });

    test('读不到内置日志时返回 null 且不记录版本号（下次启动重试）', () async {
      var writes = 0;
      final stored = <String, String>{UpdateGuideService.lastRunVersionKey: '1.7.9'};
      service.settingReader = (key) async => stored[key];
      service.settingWriter = (key, value) async {
        writes++;
        stored[key] = value;
      };
      service.updateFromReader = () async => null;
      service.changelogLoader = () async => throw StateError('asset missing');

      final info = await service.loadPendingGuide(
        currentVersion: '1.7.10',
        hadExistingInstall: true,
      );
      expect(info, isNull);
      expect(writes, 0);
      expect(stored[UpdateGuideService.lastRunVersionKey], '1.7.9');
    });

    test('读取 update_from.txt 后返回来源版本', () async {
      service.updateFromReader = () async => '1.7.8';
      service.changelogLoader = () async => changelog;
      final info = await service.loadPendingGuide(
        currentVersion: '1.7.10',
        hadExistingInstall: true,
      );
      expect(info, isNotNull);
      expect(info!.fromVersion, '1.7.8');
      expect(info.entries.map((e) => e.version).toList(), ['1.7.10', '1.7.9']);
    });

    test('真实 CHANGELOG 能解析出 1.8.0 的更新条目', () async {
      service.changelogLoader = () async => changelog;
      service.updateFromReader = () async => null;
      final info = await service.loadPendingGuide(
        currentVersion: '1.8.0',
        hadExistingInstall: true,
      );
      expect(info, isNotNull);
      final entry = info!.entries.firstWhere((e) => e.version == '1.8.0');
      expect(entry.groups.any((g) => g.title == 'Feat · 新功能'), isTrue);
      expect(entry.groups.expand((g) => g.items).join('\n'), contains('更新导览'));
    });
  });

  test('selectUpdateLogs 对真实日志取区间', () {
    final all = parseUpdateLog(changelog);
    final selected = selectUpdateLogs(all, fromVersion: '1.7.8', toVersion: '1.8.0');
    expect(selected.map((e) => e.version).toList(), ['1.8.0', '1.7.10', '1.7.9']);
  });
}

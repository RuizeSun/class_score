import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:class_score/services/update_log.dart';

const String _sample = '''
# 更新日志

> 每次发版前在顶部新增一个版本段。

## 1.8.0 · 2026-12-28

### Feat · 新功能
- 更新后首次启动新增更新导览
- 第二条带 **加粗** 与 `代码`
  续行内容

### Fix · 修复
- 修复某个问题

## 1.7.10 · 2026-12-22

### Fix · 修复
- 评分提交失败时复位按钮
''';

void main() {
  group('parseUpdateLog', () {
    test('解析版本、日期、分组与条目（含续行）', () {
      final entries = parseUpdateLog(_sample);
      expect(entries.map((e) => e.version).toList(), ['1.8.0', '1.7.10']);
      expect(entries.first.date, '2026-12-28');
      expect(entries.first.groups.length, 2);
      expect(entries.first.groups[0].title, 'Feat · 新功能');
      expect(entries.first.groups[0].kind, 'feat');
      expect(entries.first.groups[0].items, [
        '更新后首次启动新增更新导览',
        '第二条带 **加粗** 与 `代码` 续行内容',
      ]);
      expect(entries.first.groups[1].title, 'Fix · 修复');
      expect(entries.first.groups[1].kind, 'fix');
      expect(entries.first.groups[1].items, ['修复某个问题']);
      expect(entries.last.groups.single.items, ['评分提交失败时复位按钮']);
    });

    test('说明性二级标题与空分组被忽略，版本号可带 v 前缀', () {
      final entries = parseUpdateLog('''
## 说明
这不是版本。

## v1.2.3
### Feat · 新功能

### Fix · 修复
- 有内容的分组
''');
      expect(entries.length, 1);
      expect(entries.single.version, '1.2.3');
      expect(entries.single.groups.length, 1);
      expect(entries.single.groups.single.title, 'Fix · 修复');
    });

    test('stripInlineMarkdown 去掉行内标记', () {
      expect(stripInlineMarkdown('修复 **加粗** 与 `代码` 和 __下划线__'), '修复 加粗 与 代码 和 下划线');
    });
  });

  group('extractReleaseNotes', () {
    test('提取指定版本正文，不含版本标题与下一个版本', () {
      final notes = extractReleaseNotes(_sample, '1.8.0');
      expect(notes, isNotNull);
      expect(notes, startsWith('### Feat · 新功能'));
      expect(notes, contains('### Fix · 修复'));
      expect(notes, isNot(contains('## 1.8.0')));
      expect(notes, isNot(contains('1.7.10')));
    });

    test('版本号带 v 前缀或格式不匹配时不误取', () {
      expect(extractReleaseNotes(_sample, 'v1.8.0'), isNotNull);
      expect(extractReleaseNotes(_sample, '1.8'), isNull);
      expect(extractReleaseNotes(_sample, '1.8.0.1'), isNull);
      expect(extractReleaseNotes(_sample, '9.9.9'), isNull);
    });
  });

  group('parseReleaseNotes', () {
    test('解析发布说明正文里的分组与条目', () {
      final groups = parseReleaseNotes('''
### Feat · 新功能
- 第一条
- 第二条

### Fix · 修复
- 第三条
''');
      expect(groups.length, 2);
      expect(groups[0].title, 'Feat · 新功能');
      expect(groups[0].items, ['第一条', '第二条']);
      expect(groups[1].items, ['第三条']);
    });

    test('不是结构化格式时返回空列表（调用方回退纯文本）', () {
      expect(parseReleaseNotes('Automated release for version 1.7.10'), isEmpty);
    });
  });

  group('selectUpdateLogs', () {
    final all = parseUpdateLog('''
## 1.8.0 · 2026-12-28
### Feat · 新功能
- 新功能

## 1.7.10 · 2026-12-22
### Fix · 修复
- 修复 1.7.10

## 1.7.9 · 2026-12-21
### Fix · 修复
- 修复 1.7.9

## 1.7.8 · 2026-12-20
### Fix · 修复
- 修复 1.7.8
''');

    test('跨多个版本时取 (from, to] 区间并按版本从新到旧', () {
      final selected = selectUpdateLogs(all, fromVersion: '1.7.8', toVersion: '1.8.0');
      expect(selected.map((e) => e.version).toList(), ['1.8.0', '1.7.10', '1.7.9']);
    });

    test('来源版本未知时只取当前版本', () {
      final selected = selectUpdateLogs(all, toVersion: '1.7.10');
      expect(selected.map((e) => e.version).toList(), ['1.7.10']);
    });

    test('同版本与降级（回滚）区间为空', () {
      expect(selectUpdateLogs(all, fromVersion: '1.7.10', toVersion: '1.7.10'), isEmpty);
      expect(selectUpdateLogs(all, fromVersion: '1.7.10', toVersion: '1.7.9'), isEmpty);
    });

    test('当前版本没有日志时返回空', () {
      expect(selectUpdateLogs(all, fromVersion: '1.7.8', toVersion: '9.9.9'), isEmpty);
    });
  });

  group('仓库真实 CHANGELOG.md', () {
    final markdown = File('CHANGELOG.md').readAsStringSync();
    final entries = parseUpdateLog(markdown);

    test('每个版本段落都有内容且版本号唯一', () {
      expect(entries.length, greaterThanOrEqualTo(30));
      final seen = <String>{};
      for (final entry in entries) {
        expect(
          RegExp(r'^\d+(?:\.\d+)*$').hasMatch(entry.version),
          isTrue,
          reason: '非法版本号：${entry.version}',
        );
        expect(seen.add(entry.version), isTrue, reason: '版本重复：${entry.version}');
        expect(entry.hasContent, isTrue, reason: '${entry.version} 没有更新条目');
      }
    });

    test('pubspec 当前版本在 CHANGELOG 中有对应段落', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(r'^version:\s*([^\s+]+)', multiLine: true).firstMatch(pubspec);
      expect(match, isNotNull);
      final current = match!.group(1)!;
      expect(
        entries.map((e) => e.version),
        contains(current),
        reason: '发版前必须在 CHANGELOG.md 顶部补上 ## $current 段落',
      );
      expect(extractReleaseNotes(markdown, current), isNotNull);
    });

    test('每个版本都能提取出非空的 Release 说明', () {
      for (final entry in entries) {
        final notes = extractReleaseNotes(markdown, entry.version);
        expect(notes, isNotNull, reason: '${entry.version} 提取不到说明');
        expect(notes!.trim(), isNotEmpty);
        expect(notes.contains('### '), isTrue, reason: '${entry.version} 说明里没有分组');
      }
    });

    test('1.7.8 → 1.8.0 的跨版本导览覆盖中间每个有日志的版本', () {
      final selected = selectUpdateLogs(entries, fromVersion: '1.7.8', toVersion: '1.8.0');
      expect(selected.map((e) => e.version).toList(), ['1.8.0', '1.7.10', '1.7.9']);
    });
  });
}

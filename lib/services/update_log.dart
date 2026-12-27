import 'update_service.dart';

/// 更新日志（`CHANGELOG.md`）的数据结构与解析器。
///
/// 格式约定（与仓库根 `CHANGELOG.md`、CI 发布脚本、Gitee 镜像脚本一致）：
///
/// ```markdown
/// ## 1.8.0 · 2026-12-28
///
/// ### Feat · 新功能
/// - 条目一
/// - 条目二
///
/// ### Fix · 修复
/// - 条目三
/// ```
///
/// 版本段以 `## <版本号>` 开头（`· 日期` 可省略）；分组以 `### <标题>` 开头；
/// 条目以 `- ` 开头，紧随其后的普通文本行视为续行。解析器只认这份最小约定，
/// 不引入第三方 markdown 依赖，保证应用内导览与 Release 说明读的是同一份内容。
class UpdateLogGroup {
  const UpdateLogGroup({required this.title, required this.items});

  /// 分组标题原文，例如 `Feat · 新功能`。
  final String title;

  /// 分组下的条目（已去掉列表前缀，保留行内标记）。
  final List<String> items;

  /// 分组类型（feat / fix / perf / style / refactor / 其他），由标题首词推断，
  /// 仅用于界面着色，不参与解析。
  String get kind {
    final first = title
        .split(RegExp(r'[\s·:：]+'))
        .firstWhere((part) => part.isNotEmpty, orElse: () => '')
        .toLowerCase();
    switch (first) {
      case 'feat':
      case 'feature':
        return 'feat';
      case 'fix':
      case 'bugfix':
        return 'fix';
      case 'perf':
        return 'perf';
      case 'style':
        return 'style';
      case 'refactor':
        return 'refactor';
      default:
        return 'other';
    }
  }
}

/// 一个版本的更新日志。
class UpdateLogEntry {
  const UpdateLogEntry({
    required this.version,
    this.date = '',
    required this.groups,
  });

  /// 归一化后的版本号（去掉 `v` 前缀），如 `1.8.0`。
  final String version;

  /// 可选日期（原样保留，如 `2026-12-28`；`未发布` 也在此列）。
  final String date;

  final List<UpdateLogGroup> groups;

  bool get hasContent => groups.any((group) => group.items.isNotEmpty);
}

/// 解析整份更新日志，按文件中的顺序（通常新版本在前）返回版本条目。
///
/// 无法识别的标题与说明文字会被忽略；缺少条目的空分组会被丢弃。
List<UpdateLogEntry> parseUpdateLog(String markdown) {
  final entries = <UpdateLogEntry>[];
  _MutableEntry? current;
  List<_MutableGroup> groups = <_MutableGroup>[];

  void flushEntry() {
    final entry = current;
    if (entry == null) return;
    entries.add(
      UpdateLogEntry(
        version: entry.version,
        date: entry.date,
        groups: _freezeGroups(groups),
      ),
    );
    current = null;
    groups = <_MutableGroup>[];
  }

  _MutableGroup? currentGroup;
  var canContinue = false;

  for (final rawLine in markdown.split('\n')) {
    final line = rawLine.replaceAll('\r', '');
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      canContinue = false;
      continue;
    }
    if (trimmed.startsWith('## ')) {
      final header = _parseVersionHeader(trimmed.substring(3));
      if (header == null) {
        // 不是版本标题（比如说明性的二级标题）：结束当前段并忽略。
        flushEntry();
        currentGroup = null;
        canContinue = false;
        continue;
      }
      flushEntry();
      current = _MutableEntry(header.version, header.date);
      currentGroup = null;
      canContinue = false;
      continue;
    }
    if (trimmed.startsWith('### ')) {
      if (current == null) continue;
      final title = trimmed.substring(4).trim();
      if (title.isEmpty) continue;
      currentGroup = _MutableGroup(title);
      groups.add(currentGroup);
      canContinue = false;
      continue;
    }
    if (trimmed.startsWith('#')) {
      // 其他级别标题（# / #### …）：忽略，但不打断续行判断。
      canContinue = false;
      continue;
    }
    if (current == null || currentGroup == null) continue;
    if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
      currentGroup.items.add(trimmed.substring(2).trim());
      canContinue = true;
      continue;
    }
    if (canContinue && currentGroup.items.isNotEmpty) {
      // 紧跟在条目后的普通文本行视为续行。
      final index = currentGroup.items.length - 1;
      currentGroup.items[index] = '${currentGroup.items[index]} $trimmed';
      continue;
    }
    canContinue = false;
  }
  flushEntry();
  return entries;
}

/// 只解析一段不含 `## 版本` 标题的发布说明（如 `latest.json` 的 `notes`、
/// GitHub / Gitee Release 正文）。
///
/// 返回空列表表示这段文字不是结构化格式（调用方应退回纯文本展示）。
List<UpdateLogGroup> parseReleaseNotes(String notes) {
  final groups = <_MutableGroup>[];
  _MutableGroup? currentGroup;
  var canContinue = false;
  for (final rawLine in notes.split('\n')) {
    final trimmed = rawLine.replaceAll('\r', '').trim();
    if (trimmed.isEmpty) {
      canContinue = false;
      continue;
    }
    if (trimmed.startsWith('### ')) {
      final title = trimmed.substring(4).trim();
      if (title.isEmpty) continue;
      currentGroup = _MutableGroup(title);
      groups.add(currentGroup);
      canContinue = false;
      continue;
    }
    if (trimmed.startsWith('#')) {
      // 单个 `#` 或 `##` 标题不属于分组，跳过。
      canContinue = false;
      continue;
    }
    if (currentGroup == null) continue;
    if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
      currentGroup.items.add(trimmed.substring(2).trim());
      canContinue = true;
      continue;
    }
    if (canContinue && currentGroup.items.isNotEmpty) {
      final index = currentGroup.items.length - 1;
      currentGroup.items[index] = '${currentGroup.items[index]} $trimmed';
      continue;
    }
    canContinue = false;
  }
  return _freezeGroups(groups);
}

/// 从整份更新日志中提取指定版本的正文（不含 `## 版本` 标题行），用于 Release 说明。
///
/// 找不到该版本或该版本没有条目时返回 `null`。
String? extractReleaseNotes(String markdown, String version) {
  final target = UpdateService.normalizeTagName(version);
  if (target.isEmpty) return null;
  final lines = markdown.split('\n').map((line) => line.replaceAll('\r', '')).toList();
  var start = -1;
  for (var i = 0; i < lines.length; i++) {
    final trimmed = lines[i].trim();
    if (!trimmed.startsWith('## ')) continue;
    final header = _parseVersionHeader(trimmed.substring(3));
    if (header == null) continue;
    if (start >= 0) break;
    if (header.version == target) start = i + 1;
  }
  if (start < 0) return null;
  final body = <String>[];
  for (var i = start; i < lines.length; i++) {
    final trimmed = lines[i].trim();
    if (trimmed.startsWith('## ')) {
      final header = _parseVersionHeader(trimmed.substring(3));
      if (header != null) break;
    }
    body.add(lines[i]);
  }
  final text = body.join('\n').trim();
  return text.isEmpty ? null : text;
}

/// 取 `(fromVersion, toVersion]` 区间内的更新日志，按版本号从新到旧排序。
///
/// [fromVersion] 为空（不知道从哪个版本升级而来）时只取 [toVersion] 这一个版本。
/// 区间内没有任何日志条目时返回空列表。
List<UpdateLogEntry> selectUpdateLogs(
  List<UpdateLogEntry> all, {
  String? fromVersion,
  required String toVersion,
}) {
  final to = UpdateService.normalizeTagName(toVersion);
  if (to.isEmpty) return const [];
  final from = fromVersion == null ? '' : UpdateService.normalizeTagName(fromVersion);
  // 同版本或降级（回滚）时区间为空：导览只用于版本升级。
  if (from.isNotEmpty && !UpdateService.isNewerVersion(to, from)) {
    return const [];
  }
  // 目标版本（当前运行的版本）本身没有日志时不展示：否则会出现「欢迎使用新版本」
  // 却只列出更旧版本内容的错位导览。
  if (!all.any((entry) => entry.version == to && entry.hasContent)) {
    return const [];
  }
  final selected = <UpdateLogEntry>[];
  for (final entry in all) {
    if (!entry.hasContent) continue;
    if (from.isEmpty) {
      if (entry.version == to) selected.add(entry);
      continue;
    }
    if (entry.version == to) {
      selected.add(entry);
      continue;
    }
    // 只有严格大于 from 且严格小于 to 的中间版本才属于本次跨版本更新。
    if (UpdateService.isNewerVersion(entry.version, from) &&
        UpdateService.isNewerVersion(to, entry.version)) {
      selected.add(entry);
    }
  }
  selected.sort((a, b) => _compareVersions(b.version, a.version));
  return selected;
}

/// 去掉条目里的行内 markdown 标记（`**加粗**`、`__加粗__`、`` `代码` ``），
/// 供应用内纯文本展示使用。
String stripInlineMarkdown(String text) {
  return text
      .replaceAll('**', '')
      .replaceAll('__', '')
      .replaceAll('`', '')
      .trim();
}

/// 版本号从新到旧比较：a > b 返回正数。
int _compareVersions(String a, String b) {
  final aParts = a.split('.');
  final bParts = b.split('.');
  final length = aParts.length > bParts.length ? aParts.length : bParts.length;
  for (var i = 0; i < length; i++) {
    final aValue = i < aParts.length ? int.tryParse(aParts[i]) ?? 0 : 0;
    final bValue = i < bParts.length ? int.tryParse(bParts[i]) ?? 0 : 0;
    if (aValue != bValue) return aValue.compareTo(bValue);
  }
  return 0;
}

/// 解析 `## ` 之后的版本标题：`1.8.0 · 2026-12-28` 或 `v1.8.0`。
///
/// 不是合法版本号时返回 `null`（例如 `## 更新说明`）。
({String version, String date})? _parseVersionHeader(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final separator = RegExp(r'\s*(?:·|\||—|–|-)\s*');
  final match = separator.firstMatch(text);
  final versionPart = (match == null ? text : text.substring(0, match.start)).trim();
  final version = UpdateService.normalizeTagName(versionPart);
  if (!RegExp(r'^\d+(?:\.\d+)*$').hasMatch(version)) return null;
  final date = match == null ? '' : text.substring(match.end).trim();
  return (version: version, date: date);
}

List<UpdateLogGroup> _freezeGroups(List<_MutableGroup> groups) {
  return groups
      .where((group) => group.items.isNotEmpty)
      .map(
        (group) => UpdateLogGroup(
          title: group.title,
          items: List.unmodifiable(group.items),
        ),
      )
      .toList(growable: false);
}

class _MutableEntry {
  _MutableEntry(this.version, this.date);

  final String version;
  final String date;
}

class _MutableGroup {
  _MutableGroup(this.title);

  final String title;
  final List<String> items = <String>[];
}

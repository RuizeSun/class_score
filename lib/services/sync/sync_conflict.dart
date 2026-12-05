import 'dart:convert';

import '../../database/database_helper.dart';

/// 一条同步冲突的**可读**视图。
///
/// 库里 `sync_conflict` 存的是两段原始 JSON：本地那段用的是本地行号，
/// 云端那段用的是跨设备 uid，字段名还是表结构里的英文列名。直接把这两段
/// 摊给用户看等于什么都没说（「group_id: 3 与 group_uid: 9f3a 不同」）。
/// 所以这里做两件事：
///   1. 把两段都**规范化成同一副面孔**（外键翻成人能看懂的名字、列名翻中文）；
///   2. 只留下**真正不同**的字段——一致的字段摆出来只会淹没重点。
class SyncConflictEntry {
  SyncConflictEntry({
    required this.id,
    required this.table,
    required this.entityUid,
    required this.localRow,
    required this.remoteRow,
    required this.localTime,
    required this.remoteTime,
    required this.resolution,
    required this.createdAt,
  });

  final int id;
  final String table;
  final String entityUid;

  /// 本地那一行（键是本地列名，外键是**本地行号**）。可能为 null。
  final Map<String, Object?>? localRow;

  /// 云端那一行（外键是 **uid**）。null 表示「云端把这一行删了」。
  final Map<String, Object?>? remoteRow;

  final int? localTime;
  final int? remoteTime;

  /// local_kept = 本地有未发布改动，远端改动被挡下；
  /// skipped    = 这条远端事件没能落库（唯一索引撞车且无法自动补救等）。
  final String resolution;

  final DateTime? createdAt;

  bool get remoteIsDelete => remoteRow == null;

  bool get isSkipped => resolution == 'skipped';

  /// 表的中文名，用在标题上。
  String get tableLabel => SyncTables.labelOf(table);

  /// 这张表在界面上用什么称呼（学生 / 小组 …）。
  String get entityLabel => SyncTables.unitOf(table);

  static SyncConflictEntry? fromRow(Map<String, Object?> row) {
    final id = row['id'];
    final table = row['table_name'];
    final uid = row['entity_uid'];
    if (id is! int || table is! String || uid is! String) return null;
    final local = _decode(row['local_payload']);
    final remote = _decode(row['remote_payload']);
    return SyncConflictEntry(
      id: id,
      table: table,
      entityUid: uid,
      localRow: local,
      // 空对象也当作「没有这一行」：早期把 delete 的 row 存成了 '{}'。
      remoteRow: remote,
      localTime: row['local_time'] is int ? row['local_time'] as int : null,
      remoteTime: row['remote_time'] is int ? row['remote_time'] as int : null,
      resolution: (row['resolution'] as String?) ?? 'local_kept',
      createdAt: DateTime.tryParse((row['created_at'] as String?) ?? ''),
    );
  }

  static Map<String, Object?>? _decode(Object? raw) {
    if (raw is! String || raw.isEmpty || raw == 'null') return null;
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return null;
      final map = Map<String, Object?>.from(value);
      return map.isEmpty ? null : map;
    } catch (_) {
      return null;
    }
  }
}

/// 一个字段在两端分别是什么。
class ConflictFieldDiff {
  const ConflictFieldDiff({
    required this.label,
    required this.localText,
    required this.remoteText,
  });

  final String label;
  final String localText;
  final String remoteText;
}

/// 表 → 中文名 / 单位 / 标题字段。也负责把行渲染成可读文本。
///
/// 单独成类是为了能单测：列名映射写错不会让编译失败，只会让用户看到
/// 「student_number」这种鬼东西。
class SyncTables {
  SyncTables._();

  static const Map<String, String> _tableLabels = {
    'groups': '小组',
    'students': '学生',
    'score_items': '评分项',
    'score_records': '评分记录',
    'score_record_logs': '记录变动',
    'score_record_archives': '回收站记录',
    'course_schedule': '课程',
    'schedule_adjustment': '调休安排',
  };

  /// 中文名（标题用）。
  static String labelOf(String table) => _tableLabels[table] ?? table;

  /// 单条记录的称呼（「学生」「小组」…），用在「这说的是哪个」句子里。
  static String unitOf(String table) {
    switch (table) {
      case 'groups':
        return '小组';
      case 'students':
        return '学生';
      case 'score_items':
        return '评分项';
      case 'score_records':
        return '评分记录';
      case 'score_record_logs':
        return '记录变动';
      case 'score_record_archives':
        return '回收站记录';
      case 'course_schedule':
        return '课程';
      case 'schedule_adjustment':
        return '调休安排';
      default:
        return '记录';
    }
  }

  /// 每一列的中文名与「它是不是引用别的表」。
  ///
  /// [Ref] 表示这一列是外键：本地存行号、云端存 uid，两边必须先各自翻译
  /// 成同一个名字才能比较。
  static const Map<String, Map<String, _Col>> _columns = {
    'groups': {'name': _Col('小组名称')},
    'students': {
      'name': _Col('姓名'),
      'student_number': _Col('学号'),
      'group_id': _Col('所属小组', ref: 'groups'),
      'include_in_group_total': _Col('计入小组总分', boolLike: true),
    },
    'score_items': {
      'name': _Col('评分项名称'),
      'default_score': _Col('默认分值'),
      'description': _Col('说明'),
    },
    'score_records': {
      'target_type': _Col('评分对象'),
      'target_id': _Col('对象', refDynamic: true),
      'score': _Col('分值'),
      'reason': _Col('事由'),
      'score_item_id': _Col('评分项', ref: 'score_items'),
      'custom_name': _Col('自定义名称'),
      'create_time': _Col('时间'),
      'period': _Col('周期'),
      'is_quick': _Col('快捷评分', boolLike: true),
    },
    'score_record_logs': {
      'record_id': _Col('关联记录', ref: 'score_records'),
      'record_uid': _Col('关联记录', ref: 'score_records'),
      'action_type': _Col('操作'),
      'field': _Col('字段'),
      'old_value': _Col('原值'),
      'new_value': _Col('新值'),
      'content': _Col('内容'),
      'log_time': _Col('时间'),
    },
    'score_record_archives': {
      'record_id': _Col('关联记录', ref: 'score_records'),
      'record_uid': _Col('关联记录', ref: 'score_records'),
      'target_type': _Col('评分对象'),
      'target_id': _Col('对象', refDynamic: true),
      'target_uid': _Col('对象', refDynamic: true),
      'score': _Col('分值'),
      'reason': _Col('事由'),
      'score_item_id': _Col('评分项', ref: 'score_items'),
      'score_item_uid': _Col('评分项', ref: 'score_items'),
      'custom_name': _Col('自定义名称'),
      'create_time': _Col('时间'),
      'period': _Col('周期'),
      'is_quick': _Col('快捷评分', boolLike: true),
      'deleted_at': _Col('删除时间'),
    },
    'course_schedule': {
      'weekday': _Col('星期', weekday: true),
      'course_name': _Col('课程'),
      'start_time': _Col('开始时间'),
      'end_time': _Col('结束时间'),
    },
    'schedule_adjustment': {
      'date': _Col('调休日期'),
      'weekday': _Col('调成星期几', weekday: true),
      'created_at': _Col('创建时间'),
    },
  };

  static const List<String> _ignored = ['id'];

  /// 把一行渲染成「列中文名 → 可读文本」（不含主键）。
  ///
  /// 同一列可能同时以行号与 uid 两种形式出现在一行里（本地那份是 record_id，
  /// 云端那份是 record_uid，v12 起还会把 uid 一起留在本行上）。它们的中文名
  /// 相同、含义相同，所以按中文名合并，**不把同一条引用显示两遍**；行号与 uid
  /// 翻到的是同一个人，文本必然一致。
  static Future<Map<String, String>> render(
    String table,
    Map<String, Object?> row,
  ) async {
    final out = <String, String>{};
    for (final entry in row.entries) {
      if (_ignored.contains(entry.key)) continue;
      final col = _columns[table]?[entry.key];
      final label = col?.label ?? entry.key;
      if (out.containsKey(label)) continue;
      out[label] = await _renderValue(table, entry.key, entry.value, col, row);
    }
    return out;
  }

  /// 一条记录本身怎么称呼（「学生 张三」里的「张三」）。
  static Future<String> describe(
    String table,
    Map<String, Object?>? row, {
    String? uidFallback,
  }) async {
    if (row == null) {
      return uidFallback == null
          ? '已删除的记录'
          : '已删除的记录（编号 ${uidFallback.substring(0, uidFallback.length > 6 ? 6 : uidFallback.length)}）';
    }
    switch (table) {
      case 'students':
      case 'groups':
      case 'score_items':
        final name = row['name'];
        return name is String && name.isNotEmpty ? name : '（未命名）';
      case 'score_records':
      case 'score_record_archives':
        final score = row['score'];
        final reason = row['reason'];
        final custom = row['custom_name'];
        final label = (custom is String && custom.isNotEmpty)
            ? custom
            : (reason is String && reason.isNotEmpty ? reason : '评分');
        final value = score is num ? (score == score.roundToDouble()
            ? score.toInt().toString()
            : score.toString()) : '$score';
        return '$label（$value 分）';
      case 'course_schedule':
        final name = row['course_name'];
        return name is String && name.isNotEmpty ? name : '（未命名课程）';
      case 'schedule_adjustment':
        final date = row['date'];
        return date is String ? date : '（未知日期）';
      case 'score_record_logs':
        final content = row['content'];
        final action = row['action_type'];
        return (content is String && content.isNotEmpty)
            ? content
            : '${action ?? '变动'}';
      default:
        return labelOf(table);
    }
  }

  /// 逐字段比对两端，只返回**不同**的字段。
  ///
  /// 两边先各自规范成可读文本再比：这样「本地 group_id=3」与
  /// 「云端 group_uid=9f3a」只要能翻到同一个组名，就不算冲突。
  static Future<List<ConflictFieldDiff>> diff(
    String table, {
    Map<String, Object?>? local,
    Map<String, Object?>? remote,
  }) async {
    final localView = local == null
        ? <String, String>{}
        : await render(table, local);
    final remoteView = remote == null
        ? <String, String>{}
        : await render(table, remote);
    final labels = <String>{...localView.keys, ...remoteView.keys}.toList();
    final diffs = <ConflictFieldDiff>[];
    for (final label in labels) {
      final a = localView[label];
      final b = remoteView[label];
      if (a == b) continue;
      diffs.add(
        ConflictFieldDiff(
          label: label,
          localText: a ?? '—',
          remoteText: remote == null ? '（云端已删除）' : (b ?? '—'),
        ),
      );
    }
    return diffs;
  }

  // ---- 内部：把一个值翻成人话 ----

  static Future<String> _renderValue(
    String table,
    String column,
    Object? value,
    _Col? col,
    Map<String, Object?> row,
  ) async {
    if (value == null) return '—';
    if (col?.boolLike == true) {
      final flag = value is int ? value != 0 : value == true;
      return flag ? '是' : '否';
    }
    if (col?.weekday == true) {
      final day = value is int ? value : int.tryParse('$value');
      if (day == null) return '$value';
      const names = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
      if (day == 0) return '当天无课';
      return day >= 1 && day <= 6 ? names[day] : '$value';
    }
    if (col != null && (col.ref != null || col.refDynamic)) {
      final target = col.refDynamic ? _dynamicTargetTable(row) : col.ref!;
      return _renderRef(target, value);
    }
    return '$value';
  }

  /// `score_records.target_id` 指向哪张表由 `target_type` 决定。
  static String _dynamicTargetTable(Map<String, Object?> row) =>
      row['target_type'] == 'group' ? 'groups' : 'students';

  /// 外键：本地是行号、云端是 uid，两种都要能翻。
  static Future<String> _renderRef(String target, Object? value) async {
    try {
      int? localId;
      if (value is int) {
        localId = value;
      } else if (value is String && value.isNotEmpty) {
        // uid：先翻成本地行号，再取名字。
        localId = await DatabaseHelper.instance.localIdOf(target, value);
        if (localId == null) {
          // 对端引用的行本地还没有（还没同步到），照实说，不要装作有。
          return '另一台设备上的记录';
        }
      }
      if (localId == null || localId == 0) return '（无）';
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        target,
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      if (rows.isEmpty) return '（已删除）';
      final name = rows.first['name'];
      if (name is String && name.isNotEmpty) return name;
      if (target == 'score_records') {
        final reason = rows.first['reason'];
        return reason is String && reason.isNotEmpty ? reason : '评分记录';
      }
      return '记录 $localId';
    } catch (_) {
      return '$value';
    }
  }
}

/// 一列的元信息。
class _Col {
  const _Col(
    this.label, {
    this.ref,
    this.refDynamic = false,
    this.boolLike = false,
    this.weekday = false,
  });

  final String label;

  /// 固定指向某张表的外键。
  final String? ref;

  /// 指向哪张表由同一行的别的列决定（评分记录的 target_type）。
  final bool refDynamic;
  final bool boolLike;
  final bool weekday;
}

import 'package:flutter/foundation.dart';
import '../models/score_record.dart';
import '../database/database_helper.dart';
import '../services/backup_service.dart';

class ScoreProvider extends ChangeNotifier {
  List<ScoreRecord> _records = [];
  List<ScoreRecord> get records => _records;

  List<Map<String, dynamic>> _recordsWithName = [];
  List<Map<String, dynamic>> get recordsWithName => _recordsWithName;

  // Statistics data
  List<Map<String, dynamic>> _groupTotalScores = [];
  List<Map<String, dynamic>> get groupTotalScores => _groupTotalScores;

  List<Map<String, dynamic>> _studentTotalScores = [];
  List<Map<String, dynamic>> get studentTotalScores => _studentTotalScores;

  int? _filterGroupId;
  int? get filterGroupId => _filterGroupId;

  /// 「查询」Tab 是否在前台。由 [StatisticsAnalysisPage] 通过
  /// [setAnalysisVisible] 维护；默认 true（独立使用 / 单测里行为不变）。
  bool _analysisVisible = true;

  /// 记录/榜单数据是否已经落后于数据库。
  ///
  /// 记分发生在「评分」Tab，而 [_recordsWithName] 与两份榜单**只被「查询」
  /// Tab 读取**——用户在评分页记分时它们根本没人看。以前每次记分都照样跑
  /// [loadRecords] + [loadStatistics]（四次查询，其中一次是把整期记录全取
  /// 出来），既白费一次整表扫描，又让「查询」Tab 的右栏在不可见时重建一遍。
  /// 现在不可见时只置脏标记，等用户真的切过去再补。
  bool _analysisStale = false;

  /// 记录/榜单数据是否落后（「查询」Tab 切回来时据此决定要不要补一次刷新）。
  bool get analysisStale => _analysisStale;

  // 当前评分周期
  int _currentPeriod = 1;
  int get currentPeriod => _currentPeriod;

  // ---- 计分规则（全局设置） ----
  double _studentInitialScore = 0;
  double _groupInitialScore = 0;
  String _groupScoreMode = 'sum'; // 'sum' | 'group_init' | 'avg'

  // 允许分值范围：'only_add' | 'only_deduct' | 'unlimited' | 'custom'
  String _scoreRangeMode = 'unlimited';
  double _scoreRangeMin = 0;
  double _scoreRangeMax = 0;

  double get studentInitialScore => _studentInitialScore;
  double get groupInitialScore => _groupInitialScore;
  String get groupScoreMode => _groupScoreMode;
  String get scoreRangeMode => _scoreRangeMode;
  double get scoreRangeMin => _scoreRangeMin;
  double get scoreRangeMax => _scoreRangeMax;

  // 默认是否使用快速评分（默认为关）
  bool _defaultQuickScoring = false;
  bool get defaultQuickScoring => _defaultQuickScoring;

  // 统计报表是否合并同名次（默认为开）
  bool _mergeSameRank = true;
  bool get mergeSameRank => _mergeSameRank;

  // 统计报表是否使用标准比赛名次（并列后跳号，默认为开）
  bool _competitionRanking = true;
  bool get competitionRanking => _competitionRanking;

  // 当前加载记录时使用的筛选状态，用于 add/delete 后保持筛选
  String? _lastRecordTargetType;
  int? _lastRecordTargetId;
  int? _lastRecordGroupId;

  // 高级查询 - 周期范围筛选
  int? _advancedStartPeriod;
  int? _advancedEndPeriod;
  int? _advancedGroupId;
  bool _advancedShowGroup = false;
  List<Map<String, dynamic>> _advancedResults = [];
  Map<String, String?>? _advancedTimeRange;

  /// 小组查询是否把「不参与小组量化评分」的学生也计入小组总分。
  ///
  /// 默认关：与统计报表、小组总分计算保持一致（这类学生既不贡献分值，
  /// 也不计入「人均得分」的分母）。打开后小组总分等价于「全班学生都算」。
  bool _advancedCountExcludedStudents = false;

  int? get advancedStartPeriod => _advancedStartPeriod;
  int? get advancedEndPeriod => _advancedEndPeriod;
  int? get advancedGroupId => _advancedGroupId;
  bool get advancedShowGroup => _advancedShowGroup;
  List<Map<String, dynamic>> get advancedResults => _advancedResults;
  Map<String, String?>? get advancedTimeRange => _advancedTimeRange;
  bool get advancedCountExcludedStudents => _advancedCountExcludedStudents;

  void setAdvancedPeriodRange(int? start, int? end) {
    _advancedStartPeriod = start;
    _advancedEndPeriod = end;
  }

  void setAdvancedGroupId(int? groupId) {
    _advancedGroupId = groupId;
  }

  void setAdvancedShowGroup(bool showGroup) {
    _advancedShowGroup = showGroup;
  }

  /// 切换小组查询是否计入「不参与小组量化评分」的学生。
  void setAdvancedCountExcludedStudents(bool value) {
    if (_advancedCountExcludedStudents == value) return;
    _advancedCountExcludedStudents = value;
    notifyListeners();
  }

  /// 执行高级查询：获取指定周期范围内的排名
  Future<void> executeAdvancedQuery() async {
    if (_advancedStartPeriod == null || _advancedEndPeriod == null) {
      _advancedResults = [];
      _advancedTimeRange = null;
      notifyListeners();
      return;
    }

    if (_advancedShowGroup) {
      // 查询小组排名
      final rawGroups = await DatabaseHelper.instance
          .getGroupTotalScoresByPeriodRange(
            startPeriod: _advancedStartPeriod,
            endPeriod: _advancedEndPeriod,
            countExcludedStudents: _advancedCountExcludedStudents,
          );
      // 「未分组」是系统内置的兜底分组：没有学生时它只是一条空壳，
      // 混在小组排名里既突兀又占位，因此成员数为 0 时不显示。
      _advancedResults = rawGroups.where((g) {
        if ((g['name'] as String?) != '未分组') return true;
        return ((g['member_count'] as num?)?.toInt() ?? 0) > 0;
      }).toList();
    } else {
      // 查询学生排名
      _advancedResults = await DatabaseHelper.instance
          .getStudentTotalScoresByPeriodRange(
            startPeriod: _advancedStartPeriod,
            endPeriod: _advancedEndPeriod,
            groupId: _advancedGroupId,
          );
    }

    // 获取时间范围
    _advancedTimeRange = await DatabaseHelper.instance
        .getScoreTimeRangeByPeriod(
          startPeriod: _advancedStartPeriod,
          endPeriod: _advancedEndPeriod,
        );

    notifyListeners();
  }

  /// 清除高级查询结果（连带把「计入不参与量化评分的学生」开关复位）
  void clearAdvancedQuery() {
    _advancedStartPeriod = null;
    _advancedEndPeriod = null;
    _advancedGroupId = null;
    _advancedCountExcludedStudents = false;
    _advancedResults = [];
    _advancedTimeRange = null;
    notifyListeners();
  }

  // 初始化 - 加载当前周期设置
  Future<void> init() async {
    final settings = await DatabaseHelper.instance.getSettings(const [
      'current_period',
      'default_quick_scoring',
    ]);
    _currentPeriod = int.tryParse(settings['current_period'] ?? '1') ?? 1;
    _defaultQuickScoring = settings['default_quick_scoring'] == 'true';
    await loadScoreConfig();
  }

  /// 整库数据被替换 / 清空（重置、导入、恢复快照）后，丢弃缓存并重新读取
  /// 周期、计分规则、记录列表与统计报表——保证仪表盘 / 查询页不残留旧数据。
  Future<void> reloadFromDatabase() async {
    await init();
    await loadRecords(resetFilters: true, notify: false);
    await loadStatistics(groupId: _filterGroupId, notify: false);
    _advancedStartPeriod = null;
    _advancedEndPeriod = null;
    _advancedGroupId = null;
    _advancedCountExcludedStudents = false;
    _advancedResults = [];
    _advancedTimeRange = null;
    _analysisStale = false;
    notifyListeners();
  }

  /// 加载评分记录。支持按 targetType + targetId 筛选，也支持按 groupId 筛选（查小组内所有成员记录）。
  /// 如果不传任何参数，则使用上次 loadRecords 的筛选条件重新加载。
  ///
  /// [notify] = false 时只刷新内存数据、不发通知：供
  /// [_reloadAfterScoreMutation] 把「记录 + 统计」两次查询合并成一次通知用。
  Future<void> loadRecords({
    String? targetType,
    int? targetId,
    int? groupId,
    bool resetFilters = false,
    bool notify = true,
  }) async {
    if (resetFilters) {
      _lastRecordTargetType = null;
      _lastRecordTargetId = null;
      _lastRecordGroupId = null;
    }

    // 如果传入了筛选条件中的任意一个，更新保存的状态
    final hasNewFilter =
        targetType != null || targetId != null || groupId != null;
    if (hasNewFilter) {
      _lastRecordTargetType = targetType;
      _lastRecordTargetId = targetId;
      _lastRecordGroupId = groupId;
    }

    // 使用保存的筛选条件（参数优先，回退到保存值）
    final effectiveTargetType = hasNewFilter
        ? targetType
        : _lastRecordTargetType;
    final effectiveTargetId = hasNewFilter ? targetId : _lastRecordTargetId;
    final effectiveGroupId = hasNewFilter ? groupId : _lastRecordGroupId;

    List<Map<String, dynamic>> maps;
    if (effectiveGroupId != null) {
      maps = await DatabaseHelper.instance.getScoreRecordsAdvanced(
        targetType: 'group',
        targetId: effectiveGroupId,
        period: _currentPeriod,
      );
    } else {
      maps = await DatabaseHelper.instance.getScoreRecords(
        targetType: effectiveTargetType,
        targetId: effectiveTargetId,
        period: _currentPeriod,
      );
    }
    _recordsWithName = maps;
    _records = maps.map((m) => ScoreRecord.fromMap(m)).toList();
    if (notify) notifyListeners();
  }

  Future<void> addScoreRecord({
    required String targetType,
    required int targetId,
    required double score,
    String? reason,
    int? scoreItemId,
    String? customName,
    bool isQuick = false,
  }) async {
    BackupService.instance.scheduleBackup();
    final map = <String, dynamic>{
      'target_type': targetType,
      'target_id': targetId,
      'score': score,
      'reason': reason ?? '',
      'create_time': DateTime.now().toIso8601String(),
      'period': _currentPeriod, // 当前周期
      'is_quick': isQuick ? 1 : 0,
    };
    if (scoreItemId != null) map['score_item_id'] = scoreItemId;
    if (customName != null && customName.isNotEmpty) {
      map['custom_name'] = customName;
    }
    final id = await DatabaseHelper.instance.insertScoreRecord(map);
    await _logRecordCreate(id, map);
    await _reloadAfterScoreMutation();
  }

  /// 批量评分：为多个学生（target type = 'student'）一次性添加评分记录
  /// 返回成功插入的记录数
  Future<int> batchAddScoreRecords({
    required List<int> targetIds,
    required double score,
    String? reason,
    int? scoreItemId,
    String? customName,
    bool isQuick = false,
  }) async {
    BackupService.instance.scheduleBackup();
    final now = DateTime.now().toIso8601String();
    final records = <Map<String, dynamic>>[];
    for (final targetId in targetIds) {
      final map = <String, dynamic>{
        'target_type': 'student',
        'target_id': targetId,
        'score': score,
        'reason': reason ?? '',
        'create_time': now,
        'period': _currentPeriod, // 添加当前周期
        'is_quick': isQuick ? 1 : 0,
      };
      if (scoreItemId != null) map['score_item_id'] = scoreItemId;
      if (customName != null && customName.isNotEmpty) {
        map['custom_name'] = customName;
      }
      records.add(map);
    }
    final ids = await DatabaseHelper.instance.insertScoreRecordsReturningIds(
      records,
    );
    // 一次写完这批「新增」历史：以前是每条「查 uid + 插日志」两次往返，
    // 60 人就是 120 次（低配机上接近半秒的干等）。写进去的行完全一致。
    await DatabaseHelper.instance.insertScoreRecordLogs([
      for (var i = 0; i < ids.length; i++)
        if (i < records.length) _createLogRow(ids[i], records[i]),
    ]);
    await _reloadAfterScoreMutation();
    return ids.length;
  }

  /// 补充/更新评分记录的变动原因
  Future<void> updateScoreRecordReason(int id, String reason) async {
    await BackupService.instance.createBackup();
    await _updateRecordFieldsWithLog(
      id: id,
      values: {'reason': reason},
      action: 'supplement',
    );
    await _reloadAfterScoreMutation();
  }

  /// 批量删除评分记录：移入回收站（保留 7 天，可恢复），并清理过期回收站。
  /// 返回本次新产生的回收站条目 id（供「撤销」直接恢复；空表示没有归档任何记录）。
  Future<List<int>> deleteScoreRecords(List<int> ids) async {
    if (ids.isEmpty) return const [];
    // 移入回收站仍是「可能丢数据」的动作（7 天后永久清除）：先落快照再动手。
    await BackupService.instance.createBackup(force: true);
    await DatabaseHelper.instance.purgeExpiredArchives(
      now: DateTime.now(),
      retention: _archiveRetention,
    );
    final deletedAt = DateTime.now().toIso8601String();
    await DatabaseHelper.instance.archiveScoreRecords(
      ids,
      deletedAt,
    );
    // 归档用同一个 deletedAt 时间戳；按它取回本批新条目，避免误抓旧的同 record_id 归档。
    final archived = await DatabaseHelper.instance.getArchivedRecords();
    final newArchiveIds = archived
        .where(
          (a) =>
              a['deleted_at'] == deletedAt &&
              ids.contains(a['record_id']),
        )
        .map((a) => a['id'] as int)
        .toList();
    await _reloadAfterScoreMutation();
    return newArchiveIds;
  }

  /// 批量补充/修改变动原因。
  /// [scoreItemId] 非空时将该记录绑定到预设评分项；否则视为自定义（[customName] 可为空串）。
  /// 自定义且 [customName] 为空时仅写原因、不改变分值/来源标记。
  Future<void> batchUpdateRecordComplements({
    required List<int> ids,
    required String reason,
    int? scoreItemId,
    String? customName,
    double? presetScore,
    bool applyPresetScore = false,
  }) async {
    if (ids.isEmpty) return;
    await BackupService.instance.createBackup();
    for (final id in ids) {
      final values = <String, dynamic>{'reason': reason};
      if (scoreItemId != null) {
        // 绑定预设评分项：作为普通（非快速）记录，原因可另附文字说明
        values['score_item_id'] = scoreItemId;
        values['custom_name'] = '';
        values['is_quick'] = 0;
        if (applyPresetScore && presetScore != null) {
          values['score'] = presetScore;
        }
      } else {
        // 自定义：写入自定义名称（可为空串），清除已绑定的预设项，不改变分值
        values['custom_name'] = customName ?? '';
        values['score_item_id'] = null;
        if (customName != null && customName.isNotEmpty) {
          values['is_quick'] = 0;
        }
      }
      await _updateRecordFieldsWithLog(
        id: id,
        values: values,
        action: 'supplement',
      );
    }
    await _reloadAfterScoreMutation();
  }

  /// 单条记录补充/修改变动原因（复用批量逻辑）
  Future<void> updateRecordComplement({
    required int id,
    required String reason,
    int? scoreItemId,
    String? customName,
    double? presetScore,
    bool applyPresetScore = false,
  }) async {
    await batchUpdateRecordComplements(
      ids: [id],
      reason: reason,
      scoreItemId: scoreItemId,
      customName: customName,
      presetScore: presetScore,
      applyPresetScore: applyPresetScore,
    );
  }

  /// 切换到下一个评分周期
  /// 会清空新周期的所有评分记录
  Future<void> switchToNextPeriod() async {
    // 切周期会删掉目标周期的全部评分记录：必须**先**有快照。
    await BackupService.instance.createBackup(force: true);

    // 获取新周期号
    final nextPeriod = _currentPeriod + 1;

    // 删除新周期的所有评分记录（如果存在）
    final db = await DatabaseHelper.instance.database;
    await db.delete(
      'score_records',
      where: 'period = ?',
      whereArgs: [nextPeriod],
    );

    // 更新当前周期设置
    await DatabaseHelper.instance.setSetting(
      'current_period',
      nextPeriod.toString(),
    );

    // 更新内存中的值
    _currentPeriod = nextPeriod;
    notifyListeners();

    // 重新加载评分记录
    await _reloadAfterScoreMutation();
  }

  /// 切换到上一个评分周期
  Future<void> switchToPreviousPeriod() async {
    if (_currentPeriod <= 1) return;

    await BackupService.instance.createBackup();

    // 获取上一周期号
    final prevPeriod = _currentPeriod - 1;

    // 更新当前周期设置
    await DatabaseHelper.instance.setSetting(
      'current_period',
      prevPeriod.toString(),
    );

    // 更新内存中的值
    _currentPeriod = prevPeriod;
    notifyListeners();

    // 重新加载评分记录
    await _reloadAfterScoreMutation();
  }

  Future<void> deleteScoreRecord(int id) async {
    await deleteScoreRecords([id]);
  }

  // ---- 修改记录历史 / 编辑 / 回收站 ----

  /// 回收站保留时长：7 天。
  static const Duration _archiveRetention = Duration(days: 7);

  String _scoreLabel(double v) {
    if (v > 0) return '+${v.toStringAsFixed(1)}';
    if (v < 0) return v.toStringAsFixed(1);
    return '0.0';
  }

  /// 拼一行「新增」修改历史（不含 uid：uid 由写入方按行号现查现带）。
  ///
  /// 记录此刻还在，uid 必须现在取：等发布时这行可能已被删除，那时
  /// sync_entity_index 里的映射已被触发器抹掉，再翻只能得到 null。
  Map<String, dynamic> _createLogRow(int id, Map<String, dynamic> map) {
    final score = (map['score'] as num).toDouble();
    return {
      'record_id': id,
      'action_type': 'create',
      'field': null,
      'old_value': null,
      'new_value': null,
      'content': '新增评分记录（分值 ${_scoreLabel(score)}）',
      'log_time':
          (map['create_time'] as String?) ?? DateTime.now().toIso8601String(),
    };
  }

  /// 记录一条“新增”历史（单条路径：内部同样走批量写入，只有 3 次往返）。
  Future<void> _logRecordCreate(int id, Map<String, dynamic> map) async {
    await DatabaseHelper.instance.insertScoreRecordLogs([
      _createLogRow(id, map),
    ]);
  }

  /// 通用：更新单条评分记录字段，并在变更时写入修改历史。
  /// [action] 'supplement'=补充/修改变动原因；'update'=编辑记录。
  Future<void> _updateRecordFieldsWithLog({
    required int id,
    required Map<String, dynamic> values,
    required String action,
  }) async {
    final dbh = DatabaseHelper.instance;
    final before = await dbh.getScoreRecordRaw(id);
    if (before == null) return;

    final logTime = DateTime.now().toIso8601String();
    final changed = <String>[];
    Map<String, dynamic>? extra;

    if (values.containsKey('score')) {
      final o = (before['score'] as num).toDouble();
      final n = (values['score'] as num).toDouble();
      if (o != n) {
        changed.add('分值 ${_scoreLabel(o)} → ${_scoreLabel(n)}');
        extra = {
          'field': 'score',
          'old_value': _scoreLabel(o),
          'new_value': _scoreLabel(n),
        };
      }
    }
    if (values.containsKey('reason')) {
      final o = (before['reason'] as String? ?? '');
      final n = (values['reason'] as String? ?? '');
      if (o != n) {
        if (o.isEmpty && n.isNotEmpty) {
          changed.add('补充变动原因：$n');
        } else if (n.isEmpty) {
          changed.add('清空变动原因');
        } else {
          changed.add('修改变动原因：$n');
        }
      }
    }
    if (values.containsKey('score_item_id') ||
        values.containsKey('custom_name')) {
      final oItem = before['score_item_id'] as int?;
      final oCustom = (before['custom_name'] as String? ?? '');
      final nItem = values.containsKey('score_item_id')
          ? values['score_item_id'] as int?
          : oItem;
      final nCustom = values.containsKey('custom_name')
          ? (values['custom_name'] as String? ?? '')
          : oCustom;
      final oLabel = oItem != null
          ? '关联预设评分项'
          : (oCustom.isNotEmpty ? '自定义：$oCustom' : '');
      final nLabel = nItem != null
          ? '关联预设评分项'
          : (nCustom.isNotEmpty ? '自定义：$nCustom' : '');
      if (oLabel != nLabel) {
        if (oLabel.isEmpty) {
          changed.add('设置$nLabel');
        } else if (nLabel.isEmpty) {
          changed.add('清除$oLabel');
        } else {
          changed.add('$oLabel → $nLabel');
        }
      }
    }

    // 改动前先取 uid：这条记录后续可能被删除，届时映射会被触发器抹掉。
    final recordUid = await dbh.entityUidOf('score_records', id);
    await dbh.updateScoreRecordFields(id, values);
    if (changed.isEmpty) return;
    await dbh.insertScoreRecordLog({
      'record_id': id,
      'action_type': action,
      'field': extra?['field'],
      'old_value': extra?['old_value'],
      'new_value': extra?['new_value'],
      'content': changed.join('；'),
      'log_time': logTime,
    }, recordUid: recordUid);
  }

  /// 编辑单条评分记录：可修改分值、变动原因以及评分项关联（预设或自定义）。
  /// 分值允许范围校验由调用方负责，此处仅落库并写“修改”历史。
  Future<void> editScoreRecord({
    required int id,
    required double score,
    String reason = '',
    int? scoreItemId,
    String customName = '',
  }) async {
    await BackupService.instance.createBackup();
    final before = await DatabaseHelper.instance.getScoreRecordRaw(id);
    if (before == null) return;

    final values = <String, dynamic>{'score': score, 'reason': reason};
    if (scoreItemId != null) {
      values['score_item_id'] = scoreItemId;
      values['custom_name'] = '';
      values['is_quick'] = 0;
    } else {
      values['score_item_id'] = null;
      values['custom_name'] = customName;
      if (customName.isNotEmpty) values['is_quick'] = 0;
    }

    await _updateRecordFieldsWithLog(id: id, values: values, action: 'update');
    await _reloadAfterScoreMutation();
  }

  /// 读取某条评分记录的修改历史（最新在前）。
  Future<List<Map<String, dynamic>>> getRecordLogs(int recordId) {
    return DatabaseHelper.instance.getScoreRecordLogs(recordId);
  }

  /// 读取回收站记录。
  Future<List<Map<String, dynamic>>> fetchArchivedRecords() {
    return DatabaseHelper.instance.getArchivedRecords();
  }

  /// 恢复回收站记录到列表（其目标被删则无法恢复，返回 0）。
  Future<int> restoreRecordFromArchive(int archiveId) async {
    await BackupService.instance.createBackup();
    final restored = await DatabaseHelper.instance.restoreArchivedRecord(
      archiveId,
    );
    if (restored > 0) {
      await _reloadAfterScoreMutation();
    }
    return restored;
  }

  /// 永久删除回收站记录。
  Future<int> permanentlyDeleteArchivedRecords(List<int> archiveIds) async {
    if (archiveIds.isEmpty) return 0;
    // 永久删除不可恢复：先落快照。
    await BackupService.instance.createBackup(force: true);
    return DatabaseHelper.instance.permanentlyDeleteArchivedRecords(archiveIds);
  }

  /// 清理回收站中超过 7 天的记录。
  Future<int> purgeExpiredArchives() async {
    return DatabaseHelper.instance.purgeExpiredArchives(
      now: DateTime.now(),
      retention: _archiveRetention,
    );
  }

  // Statistics
  /// [notify] = false 只刷新内存数据、不发通知（见 [_reloadAfterScoreMutation]）。
  Future<void> loadStatistics({int? groupId, bool notify = true}) async {
    final rawGroupScores = await DatabaseHelper.instance.getGroupTotalScores(
      period: _currentPeriod,
    );
    // 获取每个小组的成员数量，过滤掉"未分组"且没有成员的组
    final allStudents = await DatabaseHelper.instance.getStudents();
    final groupMemberCount = <int, int>{};
    for (final s in allStudents) {
      final gid = s['group_id'] as int;
      groupMemberCount[gid] = (groupMemberCount[gid] ?? 0) + 1;
    }
    _groupTotalScores = rawGroupScores.where((g) {
      final name = g['name'] as String;
      final id = g['id'] as int;
      if (name == '未分组') {
        return (groupMemberCount[id] ?? 0) > 0;
      }
      return true;
    }).toList();
    _studentTotalScores = await DatabaseHelper.instance.getStudentTotalScores(
      groupId: groupId,
      period: _currentPeriod,
    );
    _filterGroupId = groupId;
    if (notify) notifyListeners();
  }

  /// 评分记录发生变化后，同时刷新记录列表与统计报表。
  ///
  /// 查询页左栏榜单读取的是 *_TotalScores，右栏读取的是 recordsWithName；
  /// 因此新增、删除、编辑、恢复记录等操作不能只调用 loadRecords，
  /// 否则已经打开过的查询页左栏会显示旧名次。
  ///
  /// **只发一次通知**：以前这里的两次 await 各自 notify。仪表盘（首页）是
  /// 直接 addListener 监听本 Provider 的，两次通知就是两轮完整的仪表盘重载
  /// ——每轮六条查询（今日课表 / 今日记录 / 最近记录 / 小组 / 学生 / 分布），
  /// 低配一体机上刚记完一次分就要连跑十二次 SQLite 查询。现在先把两份数据都
  /// 查完，再统一通知一次。
  Future<void> _reloadAfterScoreMutation() async {
    if (!_analysisVisible) {
      // 「查询」Tab 不在前台：两份数据没人看，先记账，切过去再补。
      // 仍然要 notifyListeners —— 评分页自己的窄订阅（周期/计分规则）和
      // 其它监听者需要知道「有一次写操作发生了」。
      _analysisStale = true;
      notifyListeners();
      return;
    }
    await loadRecords(notify: false);
    await loadStatistics(groupId: _filterGroupId, notify: false);
    _analysisStale = false;
    notifyListeners();
  }

  /// 由「查询」Tab 上报自己的可见性。
  ///
  /// **不在这里自动补刷新**：页面自己会在切回来时调用 [refreshAnalysisIfStale]，
  /// 这样刷新的时机由页面掌控（切换动画结束后再查，别和动画抢帧）。
  void setAnalysisVisible(bool visible) {
    if (_analysisVisible == visible) return;
    _analysisVisible = visible;
  }

  /// 「查询」Tab 切回前台时补一次刷新；数据不脏就什么都不做（零查询）。
  Future<void> refreshAnalysisIfStale() async {
    if (!_analysisStale) return;
    _analysisStale = false;
    await loadRecords(notify: false);
    await loadStatistics(groupId: _filterGroupId, notify: false);
    notifyListeners();
  }

  // ---- 计分规则配置 ----
  /// 从数据库加载计分规则全局设置
  ///
  /// 一次 `IN` 查询取回全部键；以前这里是 8 次串行 [getSetting]，
  /// 且每次记分后的 `_reloadAfterScoreMutation` 不重读配置、只在启动/进设置页时读，
  /// 因此这次优化主要缩短启动与切页的等待。
  Future<void> loadScoreConfig() async {
    final db = DatabaseHelper.instance;
    final settings = await db.getSettings(const [
      'student_initial_score',
      'group_initial_score',
      'group_score_mode',
      'default_quick_scoring',
      'merge_same_rank',
      'competition_ranking',
      'score_range_mode',
      'score_range_min',
      'score_range_max',
    ]);
    String? read(String key) => settings[key];

    _studentInitialScore = double.tryParse(read('student_initial_score') ?? '') ?? 0.0;
    _groupInitialScore = double.tryParse(read('group_initial_score') ?? '') ?? 0.0;
    _groupScoreMode = read('group_score_mode') ?? 'sum';
    _defaultQuickScoring = read('default_quick_scoring') == 'true';
    // 同名次合并默认开启：只有显式存过 'false' 才视为关闭
    // （与 default_quick_scoring 默认关闭的 == 'true' 判定不同）。
    _mergeSameRank = read('merge_same_rank') != 'false';
    // 标准比赛名次默认开启：只有显式存过 'false' 才切换为紧凑名次。
    _competitionRanking = read('competition_ranking') != 'false';
    _scoreRangeMode = read('score_range_mode') ?? 'unlimited';
    _scoreRangeMin = double.tryParse(read('score_range_min') ?? '') ?? 0;
    _scoreRangeMax = double.tryParse(read('score_range_max') ?? '') ?? 0;
    notifyListeners();
  }

  /// 设置是否默认使用快速评分（持久化到设置）
  Future<void> setDefaultQuickScoring(bool value) async {
    await DatabaseHelper.instance.setSetting(
      'default_quick_scoring',
      value.toString(),
    );
    _defaultQuickScoring = value;
    notifyListeners();
  }

  /// 设置统计报表是否合并同名次（持久化到设置）
  Future<void> setMergeSameRank(bool value) async {
    await DatabaseHelper.instance.setSetting(
      'merge_same_rank',
      value.toString(),
    );
    _mergeSameRank = value;
    notifyListeners();
  }

  /// 设置并列名次是否按标准比赛名次跳号（持久化到设置）。
  ///
  /// true：100、99、99、98 → 第1、第2、第2、第4名；
  /// false：紧凑编号 → 第1、第2、第2、第3名。
  Future<void> setCompetitionRanking(bool value) async {
    await DatabaseHelper.instance.setSetting(
      'competition_ranking',
      value.toString(),
    );
    _competitionRanking = value;
    notifyListeners();
  }

  /// 设置学生初始分（统一值）
  Future<void> setStudentInitialScore(double value) async {
    BackupService.instance.scheduleBackup();
    await DatabaseHelper.instance.setSetting(
      'student_initial_score',
      value.toString(),
    );
    _studentInitialScore = value;
    notifyListeners();
  }

  /// 设置小组初始分（统一值）
  Future<void> setGroupInitialScore(double value) async {
    BackupService.instance.scheduleBackup();
    await DatabaseHelper.instance.setSetting(
      'group_initial_score',
      value.toString(),
    );
    _groupInitialScore = value;
    notifyListeners();
  }

  /// 设置小组总分计算方式：'sum' | 'group_init' | 'avg'
  Future<void> setGroupScoreMode(String mode) async {
    BackupService.instance.scheduleBackup();
    await DatabaseHelper.instance.setSetting('group_score_mode', mode);
    _groupScoreMode = mode;
    notifyListeners();
  }

  /// 设置允许分值范围模式：'only_add' | 'only_deduct' | 'unlimited' | 'custom'
  Future<void> setScoreRangeMode(String mode) async {
    BackupService.instance.scheduleBackup();
    await DatabaseHelper.instance.setSetting('score_range_mode', mode);
    _scoreRangeMode = mode;
    notifyListeners();
  }

  /// 设置自定义允许分值范围：n1 <= 分值 <= n2
  Future<void> setScoreRange(double min, double max) async {
    BackupService.instance.scheduleBackup();
    await DatabaseHelper.instance.setSetting('score_range_min', min.toString());
    await DatabaseHelper.instance.setSetting('score_range_max', max.toString());
    _scoreRangeMin = min;
    _scoreRangeMax = max;
    notifyListeners();
  }

  /// 根据允许分值范围规则判断某个分值是否允许使用。
  bool isScoreAllowed(double score) {
    switch (_scoreRangeMode) {
      case 'only_add':
        return score >= 0;
      case 'only_deduct':
        return score <= 0;
      case 'custom':
        return score >= _scoreRangeMin && score <= _scoreRangeMax;
      case 'unlimited':
      default:
        return true;
    }
  }
}

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../database/database_helper.dart';
import 'sync_config_store.dart';
import 'sync_conflict.dart';
import 'sync_models.dart';

/// 一条待发布的事件（来自 sync_change_log，已按行折叠）。
class PendingEvent {
  PendingEvent({
    required this.table,
    required this.rowId,
    required this.op,
    required this.uid,
    required this.originTime,
  });

  final String table;
  final int rowId;
  final String op;
  final String? uid;
  final int originTime;
}

/// readPending 的结果：折叠后的事件 + 本次真正看到的日志上界。
class PendingRead {
  const PendingRead({required this.events, required this.cutoffId});

  final List<PendingEvent> events;
  final int cutoffId;

  bool get isEmpty => events.isEmpty;
}

/// 同步的数据库侧操作。
///
/// 这里**只碰数据库**：不联网、不读文件、不碰界面。所有方法都可以在
/// 单测里用临时库直接调用，这也是「同步逻辑可验证」的前提。
class SyncRepository {
  SyncRepository._();

  static final SyncRepository instance = SyncRepository._();

  // ---- 水位线 ----

  static const String kPushedSeq = 'sync_pushed_seq';
  static const String kPulledSeq = 'sync_pulled_seq';
  static const String kLastSyncAt = 'sync_last_at';
  static const String kSnapshotSeq = 'sync_snapshot_seq';

  /// 本机已经「认下」的云端世代（见 [SyncPointer.epoch]）。
  ///
  /// 与云端不一致时同步必须停下来问用户，这是「别人的库被换掉」唯一可靠
  /// 的信号：seq 只增不减，换内容也可能恰好接着编号，靠水位判不出来。
  static const String kBoundEpoch = 'sync_bound_epoch';

  Future<int> readInt(String key) async {
    final raw = await DatabaseHelper.instance.readSyncMeta(key);
    return int.tryParse(raw ?? '') ?? 0;
  }

  Future<void> writeInt(String key, int value) =>
      DatabaseHelper.instance.writeSyncMeta(key, '$value');

  Future<String> readString(String key) async =>
      await DatabaseHelper.instance.readSyncMeta(key) ?? '';

  Future<void> writeString(String key, String value) =>
      DatabaseHelper.instance.writeSyncMeta(key, value);

  // ---- 变更日志 ----

  /// 读取待发布的变更，按 (表, 行) 折叠。
  /// 读出待发布变更。
  ///
  /// 返回值带 [PendingRead.cutoffId]（本次真正看到的最后一条日志 id）。
  /// 发布完成后只能删到这条为止——上传可能持续几十秒，这期间用户还在记分；
  /// 若用「上传结束时的最大 id」去删，就会把那段时间的新变更一起抹掉，
  /// 表现为「对端永远少几条记录」，且不报任何错。
  Future<PendingRead> readPending({int limit = 5000}) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'sync_change_log',
      where: 'pending = 1',
      orderBy: 'id ASC',
      limit: limit,
    );
    final folded = <String, PendingEvent>{};
    var cutoff = 0;
    for (final row in rows) {
      final id = row['id'] as int;
      if (id > cutoff) cutoff = id;
      final table = row['table_name'] as String;
      final rowId = row['row_id'] as int;
      final entry = PendingEvent(
        table: table,
        rowId: rowId,
        op: row['op'] as String,
        uid: row['entity_uid'] as String?,
        originTime: row['origin_time'] as int,
      );
      folded.remove('$table#$rowId');
      folded['$table#$rowId'] = entry;
    }
    return PendingRead(events: folded.values.toList(), cutoffId: cutoff);
  }
  /// 待发布条数（界面「待上传 N 条」）。
  Future<int> pendingCount() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM sync_change_log WHERE pending = 1',
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 把一批日志标记为已发布，并推进水位线。
  Future<void> markPublished(int maxLogId, int pushedSeq) async {
    final db = await DatabaseHelper.instance.database;
    await db.delete('sync_change_log', where: 'id <= ?', whereArgs: [maxLogId]);
    await writeInt(kPushedSeq, pushedSeq);
  }

  Future<int> maxLogId() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      'SELECT COALESCE(MAX(id), 0) AS m FROM sync_change_log',
    );
    return (rows.first['m'] as int?) ?? 0;
  }

  // ---- 首次同步：把既有数据整体播一遍 ----

  /// 生成「全量种子事件」。
  ///
  /// 第一次接上云端时，本地可能已有好几个学期的数据，而它们从来没有产生过
  /// 变更日志（那时同步还没开）。直接发增量会让对端拿到一群外键悬空的记录，
  /// 所以首同步发全量。这里只读不写，绝不会动业务数据。
  Future<List<SyncEvent>> buildSeedEvents() async {
    final db = await DatabaseHelper.instance.database;
    // 一次性把「行号 → uid」全读进内存。
    //
    // 以前每一行都单独查一次 entityUidOf，一条 score_records 还要再为两个
    // 外键各查一次——120 万行的库就是三十多万次串行查询，主 isolate 上
    // 干等几十秒，而这段时间没有任何网络活动：用户看到的正是「首同步卡住」。
    // uid 绑在 (表, 行号) 上、永不变更，所以整表读一次与逐行读结果完全一致。
    final uidCache = <String, Map<int, String>>{};
    for (final table in DatabaseHelper.syncTables) {
      uidCache[table] = await _uidsOfTable(table);
    }
    final events = <SyncEvent>[];
    for (final table in DatabaseHelper.syncTables) {
      final rows = await db.query(table, orderBy: 'id ASC');
      final uids = uidCache[table]!;
      for (final row in rows) {
        final uid = uids[row['id']];
        if (uid == null) continue;
        events.add(
          SyncEvent(
            table: table,
            uid: uid,
            op: SyncOp.insert,
            row: await encodeRow(table, row, uidCache: uidCache),
          ),
        );
      }
    }
    return events;
  }

  /// 一次查出某张表全部「行号 → uid」。
  Future<Map<int, String>> _uidsOfTable(String table) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'sync_entity_index',
      columns: ['local_id', 'entity_uid'],
      where: 'table_name = ?',
      whereArgs: [table],
    );
    return {
      for (final row in rows)
        (row['local_id'] as int): row['entity_uid'] as String,
    };
  }

  /// 读取需要跨机同步的计分口径设置。
  Future<Map<String, String>> readSyncedSettings() async {
    final config = await DatabaseHelper.instance.getSettings(
      SyncBatch.syncedSettingKeys,
    );
    return Map<String, String>.from(config);
  }

  /// 把一行序列化成「可跨设备传递」的内容。
  ///
  /// 外键一律翻译成对方的 uid：行号只在各自的库里成立，直接传会让对端把学生
  /// 挂到别的组上（这类错误不会报错，只会悄悄弄乱数据）。
  ///
  /// **优先用行上自带的持久化 uid 列**（v12 加的）：回收站记录与修改历史引用
  /// 的行通常已经被删除，那时 sync_entity_index 里查不到映射，只有当初留在
  /// 自己这一行上的 uid 还在。行上没有才回退查映射（兼容 v12 之前的老数据）。
  Future<Map<String, Object?>> encodeRow(
    String table,
    Map<String, Object?> row, {
    Map<String, Map<int, String>>? uidCache,
  }) async {
    final out = Map<String, Object?>.from(row);
    switch (table) {
      case 'students':
        out['group_uid'] = await _uidOf(
          'groups',
          row['group_id'],
          uidCache: uidCache,
        );
        out.remove('group_id');
      case 'score_records':
        final type = row['target_type'];
        out['target_uid'] = await _uidOf(
          type == 'group' ? 'groups' : 'students',
          row['target_id'],
          uidCache: uidCache,
        );
        out.remove('target_id');
        out['score_item_uid'] = await _uidOf(
          'score_items',
          row['score_item_id'],
          uidCache: uidCache,
        );
        out.remove('score_item_id');
      case 'score_record_logs':
        out['record_uid'] = await _uidOf(
          'score_records',
          row['record_id'],
          uidCache: uidCache,
          carried: row['record_uid'],
        );
        out.remove('record_id');
      case 'score_record_archives':
        // 回收站记录的 target_id 同样是**本机行号**，必须一起翻译。
        // （2026-12-04 云端实测：以前只翻了 record_id，target_id 原样上传，
        //  对端会把 A 的扣分挂到 B 名下，恢复时直接写回错误的学生。）
        final type = row['target_type'];
        out['target_uid'] = await _uidOf(
          type == 'group' ? 'groups' : 'students',
          row['target_id'],
          uidCache: uidCache,
          carried: row['target_uid'],
        );
        out.remove('target_id');
        out['score_item_uid'] = await _uidOf(
          'score_items',
          row['score_item_id'],
          uidCache: uidCache,
          carried: row['score_item_uid'],
        );
        out.remove('score_item_id');
        out['record_uid'] = await _uidOf(
          'score_records',
          row['record_id'],
          uidCache: uidCache,
          carried: row['record_uid'],
        );
        out.remove('record_id');
    }
    return out;
  }

  Future<String?> _uidOf(
    String table,
    Object? id, {
    Map<String, Map<int, String>>? uidCache,
    Object? carried,
  }) async {
    // 行上已经留了 uid：被引用的行删没删都能翻出来。
    if (carried is String && carried.isNotEmpty) return carried;
    if (id is! int) return null;
    final cached = uidCache?[table];
    if (cached != null) return cached[id];
    return DatabaseHelper.instance.entityUidOf(table, id);
  }

  // ---- 应用远端事件 ----

  /// 上一批里「未能应用」的条数（唯一索引撞车、脏数据等），供界面提示。
  ///
  /// 这些事件**不会被丢弃**：它们留在云端的 journal 里，本机水位照常推进，
  /// 下一次别的设备把同一条内容补回来时还能落库。
  int lastSkippedEvents = 0;

  Future<int> applyBatch(SyncBatch batch) async {
    final db = await DatabaseHelper.instance.database;
    final device = await DatabaseHelper.instance.syncDeviceId();
    final sourceDevice = batch.sourceDevice.isEmpty
        ? device
        : batch.sourceDevice;

    // 记下「回放之前捕获是开的吗」，回放结束后要原样恢复。
    //
    // 这里必须同时看**同步是否开启**，而不只是捕获开关：捕获开关单独被关掉
    // 之后如果进程崩了 / 被强杀，库里会留下 enabled='0'，而同步设置仍是开的
    // ——之后所有的记分都不再被记账、也永远不会上传，界面上一切正常。
    // 判据取「同步开启」或「捕获开启」，任一是开就恢复成开。
    final syncEnabled = await SyncConfigStore.instance.isEnabled();
    final wasCapturing =
        syncEnabled || await DatabaseHelper.instance.isSyncCaptureEnabled();
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    var applied = 0;
    var skipped = 0;
    try {
      await db.transaction((txn) async {
        // 先按「被引用 → 引用方」排一遍：外键要在被引用行存在后才能翻译。
        final ordered = _orderForForeignKeys(batch.events);
        for (var index = 0; index < ordered.length; index++) {
          final event = ordered[index];
          // 每条事件一个 SAVEPOINT。
          //
          // 这一层是止血，不是洁癖：students.student_number 上有唯一索引，
          // 而两台设备的自动学号都从 1 开始（MAX+1），所以「两台机器各自离线
          // 加了一名学号 1 的学生」这种日常操作必然撞车。撞了的后果曾经是
          // 灾难性的：整批事务回滚 → 一条都没应用 → kPulledSeq 不推进 →
          // 下次再拉同一段再撞 → 永久卡在 error 且不会自愈，
          // 界面只显示「同步失败」，用户完全无从理解。
          //
          // 现在一条坏事件只回滚自己，其余照常落库，水位照常推进，
          // 界面能说清「N 条未能应用」，也不会再把自己锁死。
          final savepoint = 'sync_evt_$index';
          await txn.execute('SAVEPOINT $savepoint');
          var ok = false;
          try {
            ok = await _applyOne(
              txn,
              event,
              sourceDevice: sourceDevice,
              originTime: batch.originTime,
            );
          } catch (error) {
            await txn.execute('ROLLBACK TO $savepoint');
            if (_isUniqueViolation(error)) {
              ok = await _repairUniqueCollision(
                txn,
                event,
                sourceDevice: sourceDevice,
                originTime: batch.originTime,
              );
            } else {
              skipped++;
              debugPrint(
                '同步：应用远端 ${event.table}/${event.uid} 失败'
                '（已跳过，不影响其余条）：$error',
              );
            }
          }
          await txn.execute('RELEASE $savepoint');
          if (ok) applied++;
        }
        // 计分口径也要跨机一致，否则同一份数据在两端算出不同总分。
        // 只覆盖既有键，不新增、不动设备偏好。
        for (final entry in batch.settings.entries) {
          await txn.insert('app_settings', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
    } finally {
      await DatabaseHelper.instance.setSyncCaptureEnabled(wasCapturing);
    }
    lastSkippedEvents = skipped;
    return applied;
  }

  /// 是否是唯一索引冲突。
  ///
  /// 按错误码认而不按异常类型认：sqflite 的上层异常类型随后端变化
  /// （ffi 会再包一层 SqfliteFfiException），错误码才稳定。
  /// 2067 = SQLITE_CONSTRAINT_UNIQUE，1555 = SQLITE_CONSTRAINT_PRIMARYKEY。
  static bool _isUniqueViolation(Object error) {
    final text = error.toString();
    return text.contains('UNIQUE constraint failed') ||
        text.contains('2067') ||
        text.contains('1555');
  }

  /// 唯一索引撞车后的补救：能补的补，补不了的留痕并跳过。
  ///
  /// 目前只对 students.student_number 做自动补救——它是「自动编号的学号」，
  /// 撞了换下一个可用号即可，语义不变（学生的身份是 uid，不是学号）。
  /// 其他唯一列（如 schedule_adjustment.date）撞了意味着两边对同一天有不同
  /// 安排，改期等于篡改语义，只能留痕让用户自己看。
  Future<bool> _repairUniqueCollision(
    Transaction txn,
    SyncEvent event, {
    required String sourceDevice,
    required int originTime,
  }) async {
    if (event.op != SyncOp.delete &&
        event.table == 'students' &&
        event.row != null) {
      final retryRow = Map<String, Object?>.from(event.row!);
      retryRow['student_number'] = await _nextFreeStudentNumber(txn);
      // 补救本身也可能失败（外键悬空等），用第二层 savepoint 兜住，
      // 保证「补救失败」不会把外层事务搞脏。
      await txn.execute('SAVEPOINT sync_repair');
      try {
        final ok = await _applyOne(
          txn,
          SyncEvent(
            table: event.table,
            uid: event.uid,
            op: event.op,
            row: retryRow,
          ),
          sourceDevice: sourceDevice,
          originTime: originTime,
        );
        await txn.execute('RELEASE sync_repair');
        return ok;
      } catch (error) {
        await txn.execute('ROLLBACK TO sync_repair');
        await txn.execute('RELEASE sync_repair');
        debugPrint('同步：学号改号重试仍失败，改为留痕跳过：$error');
      }
    }
    await _recordSkippedConflict(txn, event, originTime: originTime);
    return false;
  }

  /// 事务内取下一个可用学号（沿用 getNextStudentNumber 的 CAST 口径）。
  Future<String> _nextFreeStudentNumber(Transaction txn) async {
    final rows = await txn.rawQuery(
      'SELECT MAX(CAST(student_number AS INTEGER)) AS m FROM students',
    );
    final max = rows.first['m'];
    final base = max is int ? max : 0;
    return (base + 1).toString();
  }

  /// 把「跳过」这件事记进 sync_conflict，绝不让它无声消失。
  Future<void> _recordSkippedConflict(
    Transaction txn,
    SyncEvent event, {
    required int originTime,
  }) async {
    await txn.insert('sync_conflict', {
      'table_name': event.table,
      'entity_uid': event.uid,
      'local_payload': null,
      'remote_payload': jsonEncode(event.row ?? const <String, Object?>{}),
      'local_time': null,
      'remote_time': originTime,
      'created_at': DateTime.now().toIso8601String(),
      'resolution': 'skipped',
    });
  }

  /// 外键依赖排序：被引用的表先应用。
  ///
  /// 只在同一批内排序（跨批靠 seq 天然有序）。
  static List<SyncEvent> _orderForForeignKeys(List<SyncEvent> events) {
    const order = {
      'groups': 0,
      'score_items': 1,
      'students': 2,
      'course_schedule': 3,
      'schedule_adjustment': 4,
      'score_records': 5,
      'score_record_logs': 6,
      'score_record_archives': 7,
    };
    final sorted = List<SyncEvent>.from(events);
    sorted.sort(
      (a, b) => (order[a.table] ?? 99).compareTo(order[b.table] ?? 99),
    );
    return sorted;
  }

  Future<bool> _applyOne(
    Transaction txn,
    SyncEvent event, {
    required String sourceDevice,
    required int originTime,
  }) async {
    // app_settings 之外的表都以整数 id 为主键。
    final localId = await _localIdFor(txn, event.table, event.uid);

    if (event.op == SyncOp.delete) {
      if (localId == null) return false;
      // 本地对这一行还有**未发布**的改动时，远端来的删除不能直接生效。
      //
      // 场景很日常：A 机改了某学生的名字还没传上去，B 机把这个人删了。
      // 以前的实现直接 delete，本地刚改的内容连同这一行一起消失，而且
      // 变更日志里那条记录之后只能变成一次「删除」发出去，用户永远不知道
      // 自己刚改的东西去哪了。这里按更新冲突的同一套规则处理：保留本地、
      // 留痕，让用户在「同步冲突」里看得见。
      final localTime = await _pendingLocalWrite(txn, event.table, event.uid);
      if (localTime != null) {
        final existing = await txn.query(
          event.table,
          where: 'id = ?',
          whereArgs: [localId],
          limit: 1,
        );
        await txn.insert('sync_conflict', {
          'table_name': event.table,
          'entity_uid': event.uid,
          'local_payload': existing.isEmpty ? null : jsonEncode(existing.first),
          'remote_payload': null,
          'local_time': localTime,
          'remote_time': originTime,
          'created_at': DateTime.now().toIso8601String(),
          'resolution': 'local_kept',
        });
        return false;
      }
      await txn.delete(event.table, where: 'id = ?', whereArgs: [localId]);
      await txn.delete(
        'sync_entity_index',
        where: 'table_name = ? AND entity_uid = ?',
        whereArgs: [event.table, event.uid],
      );
      return true;
    }

    final row = event.row;
    if (row == null) return false;
    final normalized = await _decodeRow(txn, event.table, row);

    if (localId == null) {
      // 本地对这个 uid 有未发布的改动（最典型的是「本机刚删掉」）：不能再把它
      // 插回来。以前会插——用户刚删掉的学生被对端一个旧改动「复活」，
      // 而且 uid 会被重新绑到新行号上，本地那条删除日志随后就指向了别人。
      // 这里一律让本地状态优先，并把这次远端事件留痕。
      final pendingTime = await _pendingLocalWrite(txn, event.table, event.uid);
      if (pendingTime != null) {
        await txn.insert('sync_conflict', {
          'table_name': event.table,
          'entity_uid': event.uid,
          'local_payload': null,
          'remote_payload': jsonEncode(row),
          'local_time': pendingTime,
          'remote_time': originTime,
          'created_at': DateTime.now().toIso8601String(),
          'resolution': 'local_kept',
        });
        return false;
      }
      // 远端新建：**必须**让 SQLite 自己分配本地行号。
      // 远端行号只在本库有意义（两台机器上 id=5 是完全不同的两个人），
      // 直接沿用会与学生表里已有的本地行撞主键，轻则插不进去、重则覆盖别人。
      // 跨设备的身份由 uid 承担，行号各管各的。
      final remoteRowId = normalized.remove('id');
      final id = await txn.insert(event.table, normalized);
      await txn.insert('sync_entity_index', {
        'table_name': event.table,
        'entity_uid': event.uid,
        'local_id': id,
        'origin_device': sourceDevice,
        'origin_row_id': remoteRowId,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    }

    // 本地已有：按「远端更晚才覆盖」处理，否则留痕不改，绝不静默丢数据。
    final existing = await txn.query(
      event.table,
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    if (existing.isEmpty) return false;
    // 冲突判据：本地对同一行有**尚未发布**的改动。已经发布出去的改动，
    // 远端在算 seq 时一定看得见（seq 全局递增），顺序本身就能决定谁赢，
    // 不需要再比时间——比时间反而会引入时钟偏差这个新变量。
    final localTime = await _pendingLocalWrite(txn, event.table, event.uid);
    if (localTime != null) {
      await txn.insert('sync_conflict', {
        'table_name': event.table,
        'entity_uid': event.uid,
        'local_payload': jsonEncode(existing.first),
        'remote_payload': jsonEncode(row),
        'local_time': localTime,
        'remote_time': originTime,
        'created_at': DateTime.now().toIso8601String(),
        'resolution': 'local_kept',
      });
      return false;
    }
    final values = Map<String, Object?>.from(normalized)..remove('id');
    await txn.update(event.table, values, where: 'id = ?', whereArgs: [localId]);
    return true;
  }

  /// 本地是否有这一行「尚未发布」的改动；有则返回其时刻，否则 null。
  Future<int?> _pendingLocalWrite(
    Transaction txn,
    String table,
    String uid,
  ) async {
    final rows = await txn.rawQuery('''
      SELECT MAX(origin_time) AS t FROM sync_change_log
      WHERE table_name = ? AND entity_uid = ? AND pending = 1
    ''', [table, uid]);
    final value = rows.first['t'];
    return value is int ? value : null;
  }

  Future<int?> _localIdFor(
    Transaction txn,
    String table,
    String uid,
  ) async {
    final rows = await txn.query(
      'sync_entity_index',
      columns: ['local_id'],
      where: 'table_name = ? AND entity_uid = ?',
      whereArgs: [table, uid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['local_id'] as int?;
  }

  /// 把远端行还原成本地表结构：外键从 uid 翻回本地行号。
  Future<Map<String, Object?>> _decodeRow(
    Transaction txn,
    String table,
    Map<String, Object?> row,
  ) async {
    final out = Map<String, Object?>.from(row);
    final uid = row['uid'];

    switch (table) {
      case 'students':
        out['group_id'] = await _resolveAlias(
          txn,
          'groups',
          out.remove('group_uid'),
        );
      case 'score_records':
        final type = row['target_type'];
        out['target_id'] = await _resolveAlias(
          txn,
          type == 'group' ? 'groups' : 'students',
          out.remove('target_uid'),
        );
        out['score_item_id'] = await _resolveAlias(
          txn,
          'score_items',
          out.remove('score_item_uid'),
        );
      case 'score_record_logs':
        // 远端传来的 record_uid **原样留在本行上**：它指向的那条评分记录
        // 在本机很可能已被删（修改历史本来就是给已删记录看的），映射查不到。
        // 留一份在本行上，将来恢复记录时才能把身份接回去。
        final logRecordUid = out['record_uid'];
        out['record_id'] = await _resolveAlias(
          txn,
          'score_records',
          out.remove('record_uid'),
        );
        if (logRecordUid is String && logRecordUid.isNotEmpty) {
          out['record_uid'] = logRecordUid;
        } else {
          out.remove('record_uid');
        }
      case 'score_record_archives':
        final type = row['target_type'];
        final archiveTargetUid = out['target_uid'];
        final archiveItemUid = out['score_item_uid'];
        final archiveRecordUid = out['record_uid'];
        out['target_id'] = await _resolveAlias(
          txn,
          type == 'group' ? 'groups' : 'students',
          out.remove('target_uid'),
        );
        out['score_item_id'] = await _resolveAlias(
          txn,
          'score_items',
          out.remove('score_item_uid'),
        );
        out['record_id'] = await _resolveAlias(
          txn,
          'score_records',
          out.remove('record_uid'),
        );
        // 同上：uid 留在本行上，被引用的行删了也还能接回去。
        if (archiveTargetUid is String && archiveTargetUid.isNotEmpty) {
          out['target_uid'] = archiveTargetUid;
        } else {
          out.remove('target_uid');
        }
        if (archiveItemUid is String && archiveItemUid.isNotEmpty) {
          out['score_item_uid'] = archiveItemUid;
        } else {
          out.remove('score_item_uid');
        }
        if (archiveRecordUid is String && archiveRecordUid.isNotEmpty) {
          out['record_uid'] = archiveRecordUid;
        } else {
          out.remove('record_uid');
        }
    }
    // 远端行号只在对方库里成立，交回调用方单独记录（origin_row_id），
    // 绝不能留在要写进本地表的 values 里。
    out.remove('uid');
    if (uid is String && uid.isNotEmpty) {
      // 什么都不做：uid 由 sync_entity_index 承载，不进业务表。
    }
    return out;
  }

  /// uid → 本地行号；解析不到返回 0（悬浮外键）。
  ///
  /// 返回 0 而不是抛异常：某一行先到、被引用的行后到时不至于让整批失败，
  /// 该行会在被引用行到位后再被下一批更新修正（seq 顺序保证了这一点）。
  Future<int> _resolveAlias(
    Transaction txn,
    String table,
    Object? uid,
  ) async {
    if (uid is! String || uid.isEmpty) return 0;
    final rows = await txn.query(
      'sync_entity_index',
      columns: ['local_id'],
      where: 'table_name = ? AND entity_uid = ?',
      whereArgs: [table, uid],
      limit: 1,
    );
    return rows.isEmpty ? 0 : (rows.first['local_id'] as int? ?? 0);
  }


  // ---- 冲突 ----

  Future<int> conflictCount() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM sync_conflict');
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 按表统计还有多少条没处理（界面分组用）。
  Future<Map<String, int>> conflictCountByTable() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      'SELECT table_name, COUNT(*) AS c FROM sync_conflict GROUP BY table_name',
    );
    return {
      for (final row in rows)
        (row['table_name'] as String): (row['c'] as int?) ?? 0,
    };
  }

  Future<List<SyncConflictEntry>> listConflicts({int limit = 200}) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'sync_conflict',
      orderBy: 'id DESC',
      limit: limit,
    );
    return [
      for (final row in rows)
        if (SyncConflictEntry.fromRow(Map<String, Object?>.from(row)) != null)
          SyncConflictEntry.fromRow(Map<String, Object?>.from(row))!,
    ];
  }

  /// 取一条冲突（处理单个条目时用，避免拿列表里的旧快照）。
  Future<SyncConflictEntry?> getConflict(int id) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'sync_conflict',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return SyncConflictEntry.fromRow(Map<String, Object?>.from(rows.first));
  }

  /// 只丢弃留痕，**不动业务数据**（「这条我知道，别再提醒我」）。
  Future<void> dismissConflict(int id) async {
    final db = await DatabaseHelper.instance.database;
    await db.delete('sync_conflict', where: 'id = ?', whereArgs: [id]);
  }

  /// 处理一条冲突：保留本机 / 采用云端 / 双向都留。
  ///
  /// 这是本类里**唯一会写业务表**的方法。三条路径的语义必须各自说清，
  /// 尤其是「本地那条待发布的改动要不要留」——这件事弄反了会静默丢数据：
  ///
  /// - [ConflictResolution.keepLocal]：本地内容就是结论。**本地那条待发布的
  ///   改动必须原样留着**，下一次发布会把它推到云端，于是全端都变成这份。
  ///   只删掉这条留痕即可（这一步绝不动业务表、也不动变更日志）。
  /// - [ConflictResolution.keepRemote]：云端那份成为结论。要把云端内容落下来
  ///   （可能是一次删除），并且**结清本地那条待发布的改动**——不结清的话，
  ///   下次发布会把用户刚刚放弃的本地内容再推上去，等于这个选择没做。
  /// - [ConflictResolution.keepBoth]：云端留在原记录上，本地那份另起一条**新
  ///   记录**（新 uid 由原 uid 派生，两端各点一次也只会得到同一条，幂等）。
  ///   同时结清原 uid 的本地待发布改动，并为新记录补一条待发布日志，
  ///   让它在下一轮同步里被推出去。
  ///
  /// 返回 null 表示成功，否则是可读的失败原因。
  Future<String?> resolveConflict(
    int conflictId,
    ConflictResolution resolution,
  ) async {
    final entry = await getConflict(conflictId);
    if (entry == null) return '这条冲突已经处理过了';
    final db = await DatabaseHelper.instance.database;

    /// 结清这一行在本地**未发布**的改动（用户在界面上已经做了取舍）。
    Future<void> settleLocalChange(Transaction txn) async {
      await txn.delete(
        'sync_change_log',
        where: 'table_name = ? AND entity_uid = ?',
        whereArgs: [entry.table, entry.entityUid],
      );
    }

    /// 为新记录登记一条待发布日志（捕获开关此刻是关的，得手动补）。
    ///
    /// 没有这一步，新记录只存在于本机：其余设备永远看不到它，
    /// 而用户以为「两份都留」已经生效了。
    ///
    /// [device] 必须**在事务外**读好传进来：事务打开期间再向
    /// DatabaseHelper 发查询会拿同一条连接，直接死锁（sqflite 的事务是
    /// 独占连接，不是嵌套队列）。这一点同样适用于本方法里其它
    /// `DatabaseHelper.instance.xxx` 调用。
    Future<void> queuePublish(
      Transaction txn,
      String device,
      String uid,
      int localRowId,
    ) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await txn.insert('sync_change_log', {
        'source_device': device,
        'origin_time': now,
        'table_name': entry.table,
        'row_id': localRowId,
        'entity_uid': uid,
        'op': SyncOp.insert,
        'pending': 1,
      });
    }

    Future<void> dropConflict(Transaction txn) async {
      await txn.delete(
        'sync_conflict',
        where: 'id = ?',
        whereArgs: [conflictId],
      );
    }

    // 下面的事务里**不能再碰 DatabaseHelper**（同一条连接会死锁），
    // 所以需要的值全在这里读好。
    final device = await DatabaseHelper.instance.syncDeviceId();

    // 业务写不能触发新的变更记账：处理冲突本身不是一次新的编辑，
    // 否则刚处理完又会冒出一条「本机有未发布改动」。
    final wasCapturing = await DatabaseHelper.instance.isSyncCaptureEnabled();
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    try {
      switch (resolution) {
        case ConflictResolution.keepLocal:
          // 只丢留痕。本地业务表与变更日志都不动：那条改动正是「本机内容」，
          // 下次发布会把它推到云端。
          await db.transaction(dropConflict);
          return null;

        case ConflictResolution.keepRemote:
          return await db.transaction<String?>((txn) async {
            final localId = await _localIdFor(
              txn,
              entry.table,
              entry.entityUid,
            );
            final remote = entry.remoteRow;
            if (remote == null) {
              // 云端是一次删除 → 本地也删掉。
              if (localId != null) {
                await txn.delete(
                  entry.table,
                  where: 'id = ?',
                  whereArgs: [localId],
                );
              }
              await txn.delete(
                'sync_entity_index',
                where: 'table_name = ? AND entity_uid = ?',
                whereArgs: [entry.table, entry.entityUid],
              );
            } else {
              final normalized = await _decodeRow(txn, entry.table, remote);
              if (localId == null) {
                final remoteRowId = normalized.remove('id');
                final newId = await txn.insert(entry.table, normalized);
                await txn.insert('sync_entity_index', {
                  'table_name': entry.table,
                  'entity_uid': entry.entityUid,
                  'local_id': newId,
                  'origin_row_id': remoteRowId,
                }, conflictAlgorithm: ConflictAlgorithm.replace);
              } else {
                normalized.remove('id');
                await txn.update(
                  entry.table,
                  normalized,
                  where: 'id = ?',
                  whereArgs: [localId],
                );
              }
            }
            await settleLocalChange(txn);
            await dropConflict(txn);
            return null;
          });

        case ConflictResolution.keepBoth:
          // 先判「有没有两份可留」，再谈怎么留。
          //
          // 顺序有讲究：像调休这一类「未能自动落库」的冲突，留痕里根本没有
          // 本地那份（local_payload 是 null），如果先判 localRow 为空就会
          // 报「本机这一条已经不存在了」——文不对题，用户看到只会更糊涂。
          if (entry.table == 'schedule_adjustment') {
            // 日期唯一，改期等于篡改语义，这两份没法并列存在。
            return '「同一天有两份不同的调休安排」没法并列保留，'
                '请在这两条里选一个';
          }
          return await db.transaction<String?>((txn) async {
            final localRow = entry.localRow;
            if (localRow == null) {
              return '本机这一条已经不存在了，无法保留两份';
            }
            final localId = await _localIdFor(
              txn,
              entry.table,
              entry.entityUid,
            );

            // ① 原记录归云端那份。
            //
            // 忘了这一步就是「两份都留」变成「一份都不动」：原记录还留着
            // 本机内容，云端内容根本没落下来，用户以为两边都在。
            final remote = entry.remoteRow;
            if (remote == null) {
              if (localId != null) {
                await txn.delete(
                  entry.table,
                  where: 'id = ?',
                  whereArgs: [localId],
                );
              }
            } else if (localId != null) {
              final normalized = await _decodeRow(txn, entry.table, remote)
                ..remove('id');
              await txn.update(
                entry.table,
                normalized,
                where: 'id = ?',
                whereArgs: [localId],
              );
            }

            // ② 本机那份另起一条新记录。
            //
            // 外键在业务表里本来就是本地行号，插回同一张表直接沿用。
            final copy = Map<String, Object?>.from(localRow)..remove('id');
            // 学号全局唯一：直接复制必然撞索引。给后来的一条换一个当前可用的
            // 号，语义不变（学生的身份是 uid，不是学号）。
            if (entry.table == 'students') {
              copy['student_number'] = await _nextFreeStudentNumber(txn);
            }
            final newRowId = await txn.insert(entry.table, copy);
            final uid = _branchUid(entry.entityUid);
            await txn.insert('sync_entity_index', {
              'table_name': entry.table,
              'entity_uid': uid,
              'local_id': newRowId,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            // 原记录的本地改动到此为止（原记录已归云端那份）。
            await settleLocalChange(txn);
            // 新记录要能被推出去，否则只有本机看得到。
            await queuePublish(txn, device, uid, newRowId);
            await dropConflict(txn);
            return null;
          });
      }
    } catch (error) {
      return '处理失败：$error';
    } finally {
      await DatabaseHelper.instance.setSyncCaptureEnabled(wasCapturing);
    }
  }

  /// 「保留两份」时新建那一行用的 uid。
  ///
  /// 必须是**可推导**的而不是随机的：两台设备各自点一次「保留两份」时，
  /// 如果用新随机 uid，同步一次就会互相插进来，变成四条。这里只由原 uid
  /// 派生（**不带设备号**），两边算出的就是同一个 uid，后到的那个落到
  /// 已经存在的行上，幂等。
  ///
  /// 末尾加一个分隔字符是为了不与真实 uid 撞：真实 uid 是
  /// 「时间戳 + 序号 + 随机数」的 base36，不会出现这个标记。
  static String _branchUid(String baseUid) => '$baseUid~copy';

  /// 全部清空（批量丢弃留痕，不动业务数据）。
  Future<void> clearConflicts() async {
    final db = await DatabaseHelper.instance.database;
    await db.delete('sync_conflict');
  }
}

/// 用户对一条冲突的选择。
enum ConflictResolution {
  /// 保留本机这一份（云端那次改动放弃）。
  keepLocal,

  /// 采用云端这一份（本机那次改动放弃，可能是删除）。
  keepRemote,

  /// 两份都留：同一份内容另建一条新记录。
  keepBoth,
}

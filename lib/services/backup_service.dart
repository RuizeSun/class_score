import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../database/database_helper.dart';
import 'heavy_compute.dart';
import 'sync/sync_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, DatabaseExecutor, OpenDatabaseOptions, databaseFactoryFfi;

/// 备份节流器：决定「这次要不要真的复制一份库」。
///
/// 备份是写入前的安全网，不是撤销栈：同一份数据在几分钟内几乎一样，而一次
/// 备份要复制整个库文件——评分高峰期每点一次就整库复制一次，既慢又费盘。
/// 拆成独立的纯逻辑类（不碰文件系统、时钟可注入），便于单测覆盖
/// 「首次 / 间隔内 / 超过间隔 / 强制」四种情形。
class BackupThrottle {
  BackupThrottle({required this.minInterval, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// 两次自动备份之间的最短间隔。
  final Duration minInterval;

  final DateTime Function() _clock;

  DateTime? _lastRunAt;

  /// 现在是否应该备份。
  ///
  /// [force] 表示「用户显式要求」或「整库级破坏性操作」（导出、导入、重置、
  /// 覆盖导入），不受节流限制。
  bool shouldRun({bool force = false}) {
    if (force) return true;
    final last = _lastRunAt;
    if (last == null) return true;
    return _clock().difference(last) >= minInterval;
  }

  /// 记录一次真正开始的备份时刻。
  void markRun() => _lastRunAt = _clock();

  /// 清除「上次备份时刻」（测试用：单例节流器状态会跨用例残留）。
  @visibleForTesting
  void resetForTest() => _lastRunAt = null;
}

class BackupService {
  static final BackupService instance = BackupService._();
  BackupService._();

  static const int maxBackups = 50;

  /// 自动备份的最短间隔（见 [BackupThrottle]）。
  static const Duration minInterval = Duration(minutes: 3);

  /// 备份目录覆盖（测试用；默认是数据库同级的 `../backups`）。
  @visibleForTesting
  static String? backupDirOverride;

  final BackupThrottle _throttle = BackupThrottle(minInterval: minInterval);

  /// 正在进行的备份：并发调用等同一份结果，避免两次「快照 / 复制」交错。
  Future<String?>? _inFlight;

  /// 已排进延后队列、尚未开始的备份（见 [scheduleBackup]）。
  bool _scheduled = false;

  /// 延后队列的定时器。必须持有句柄：退出程序时要能把这次备份**立刻补上**，
  /// 否则「写完就退出」会连唯一一份快照一起丢掉。
  Timer? _scheduledTimer;

  /// [scheduleBackup] 的延后时长：让评分提交后的重载查询先跑完。
  static const Duration scheduledDelay = Duration(milliseconds: 400);

  String get backupDir {
    return backupDirOverride ??
        p.join(DatabaseHelper.instance.dbDir, '..', 'backups');
  }

  Future<void> ensureBackupDir() async {
    final dir = Directory(backupDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  }

  /// 创建一份整库备份，返回备份文件路径（被节流跳过或失败时返回 null）。
  ///
  /// **不关库**：优先用 SQLite 的 `VACUUM INTO` 在现有连接上做一致性快照，
  /// 因此备份期间其它查询照常可用——旧实现是「关库 → 复制文件 → 重开」，
  /// 每次写操作都跑一遍，既慢又会让并发查询撞上「数据库已关闭」。
  /// 节流见 [minInterval]；导入 / 重置 / 导出等显式操作请传 [force]。
  Future<String?> createBackup({bool force = false}) {
    final running = _inFlight;
    if (running != null) return running;
    if (!_throttle.shouldRun(force: force)) {
      return Future<String?>.value(null);
    }
    final future = _createBackup();
    _inFlight = future;
    return future.whenComplete(() => _inFlight = null);
  }

  /// 在指定目录生成一份强制快照（更新前降级兜底用：标准备份目录不可写时换目录/换盘）。
  ///
  /// 返回快照文件路径；失败返回 null。内部仍走 VACUUM INTO → 关库复制两级兜底，
  /// 并校验落盘文件存在且非空。该目录只保留最近 5 份 backup_*.db，避免无限堆积。
  Future<String?> createSnapshotIn(String directory) async {
    try {
      final dir = Directory(directory);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final path = p.join(directory, 'backup_$stamp.db');
      if (!await _snapshot(path)) return null;
      final file = File(path);
      if (!await file.exists() || await file.length() == 0) return null;
      _throttle.markRun();
      try {
        final old = (await dir.list().toList())
            .whereType<File>()
            .where((f) =>
                p.basename(f.path).startsWith('backup_') &&
                f.path.endsWith('.db'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
        for (final stale in old.take(old.length > 5 ? old.length - 5 : 0)) {
          try {
            await stale.delete();
          } catch (_) {}
        }
      } catch (_) {}
      return path;
    } catch (error) {
      debugPrint('备用位置快照失败：$error');
      return null;
    }
  }

  /// 日常写入（记分 / 改规则 / 增删学生…）用的备份入口：**不阻塞调用方**。
  ///
  /// 为什么要延后而不是直接 `unawaited(createBackup())`：
  /// 评分提交的顺序是「写记录 → 重载列表 → 重载统计」，三步都排在数据库那条连接
  /// 上。`VACUUM INTO` 是整库重写，如果它抢在重载查询之前排队，用户看到的就是
  /// 「点完确认，界面先冻一下再出结果」——这正是掉帧的主因。
  /// 这里把备份推到下一帧之后、再延后 [scheduledDelay]，让重载查询先跑完；
  /// 备份本身照常执行，只是不再挡在提交路径上。
  ///
  /// 节流与单飞语义与 [createBackup] 一致：一次排队期间再次调用只算一次。
  /// 不做 `force`——真正需要「先有备份再动手」的破坏性操作请显式 await
  /// [createBackup] `force: true`。
  void scheduleBackup() {
    if (_scheduled) return;
    if (!_throttle.shouldRun()) return;
    _scheduled = true;
    // 只用一个定时器，**不依赖帧回调**。
    //
    // 提交评分时紧随其后还要跑「重载记录 + 重载统计」两批查询，它们都已经排在
    // 数据库连接上；这里延后 [scheduledDelay] 就能保证那些查询先执行完，快照
    // 排在它们之后。为什么不用 addPostFrameCallback：窗口闲置（没有动画、没有
    // 交互）时 Flutter 不调度新帧，帧回调可能迟迟不触发，备份就被无限拖延了。
    _scheduledTimer?.cancel();
    _scheduledTimer = Timer(scheduledDelay, () {
      _scheduledTimer = null;
      _scheduled = false;
      unawaited(createBackup());
    });
    // 数据变过 → 让同步引擎在后台接手（只打一个内存标记，不等网络）。
    // 挂在延后备份这里是因为所有写路径都已经汇到 BackupService 的两个入口上，
    // 不必再去三十个写方法里各塞一行。
    SyncService.instance.onLocalMutation();
  }

  /// 是否有备份还排着队（退出前判断要不要等它）。
  bool get hasPendingBackup => _scheduledTimer != null;

  /// 立刻执行排队中的备份（退出程序前调用），返回是否真的补了一次。
  ///
  /// 延后队列是为「不卡提交」设计的：如果把等待留到进程结束时，exit(0) 会
  /// 连同这份快照一起丢掉。因此退出路径必须显式 flush 一次。
  Future<bool> flushPendingBackup() async {
    final timer = _scheduledTimer;
    if (timer == null) return false;
    timer.cancel();
    _scheduledTimer = null;
    _scheduled = false;
    await createBackup(force: true);
    return true;
  }

  /// 重置节流与排队状态（测试用：单例状态会跨用例残留）。
  @visibleForTesting
  void resetForTest() {
    // 定时器也要撤掉：否则上一个用例排队的备份会落进下一个用例的目录，
    // 让「延后时长过后备份真的出现」变成假通过。
    _scheduledTimer?.cancel();
    _scheduledTimer = null;
    _throttle.resetForTest();
    _scheduled = false;
  }

  Future<String?> _createBackup() async {
    try {
      await ensureBackupDir();
      final backupPath = _newBackupPath();
      if (!await _snapshot(backupPath)) return null;
      _throttle.markRun();
      SyncService.instance.onLocalMutation();
      // Cleanup old backups
      await _cleanupOldBackups();
      return backupPath;
    } catch (e) {
      debugPrint('创建备份失败：$e');
      return null;
    }
  }

  /// 备份文件名：时间戳精确到毫秒，避免同一秒内的两次备份互相覆盖。
  String _newBackupPath() {
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    return p.join(backupDir, 'backup_$timestamp.db');
  }

  /// 一致性地把当前库落成 [backupPath]；失败返回 false（不留半成品文件）。
  Future<bool> _snapshot(String backupPath) async {
    if (await _snapshotWithVacuumInto(backupPath)) return true;
    return _snapshotByFileCopy(backupPath);
  }

  /// `VACUUM INTO`：在线快照，不需要关库，也不会阻塞其它查询。
  Future<bool> _snapshotWithVacuumInto(String backupPath) async {
    try {
      final db = await DatabaseHelper.instance.database;
      await db.execute('VACUUM INTO ?', [backupPath]);
      return true;
    } catch (error) {
      debugPrint('VACUUM INTO 备份失败，改用文件复制：$error');
      // 失败可能留下半成品文件，复制前先清掉，免得占着目标文件名。
      await _deleteIfExists(backupPath);
      return false;
    }
  }

  /// 兜底：老 SQLite（< 3.27）不支持 `VACUUM INTO`，退回「关库 → 复制 → 重开」。
  /// 这条路径会让并发查询短暂看到「库已关闭」，因此只作兜底，不再每写一次就跑。
  Future<bool> _snapshotByFileCopy(String backupPath) async {
    try {
      await DatabaseHelper.instance.closeDatabase();
      await File(DatabaseHelper.instance.dbPath).copy(backupPath);
      return true;
    } catch (error) {
      debugPrint('复制数据库文件备份失败：$error');
      return false;
    } finally {
      // 无论成败都要把库开回来，否则后续读写都会卡在「已关闭」上。
      await DatabaseHelper.instance.database;
    }
  }

  Future<void> _deleteIfExists(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// List all backup files sorted by modification time (newest first)
  Future<List<FileSystemEntity>> listBackups() async {
    await ensureBackupDir();
    final dir = Directory(backupDir);
    // 只列出真正的自动备份（backup_*.db）：同目录下的「曾舍弃的数据库」
    // （discarded-*.db）是用户显式保留的永久存档，不能混进普通备份列表。
    final files = (await dir.list().toList())
        .where((entity) => entity is File && _isRegularBackup(entity.path))
        .toList();
    // 逐个 await 取修改时间，再排序。
    //
    // 旧实现在 sort 比较器里调 statSync()：一次排序会触发 O(n log n) 次同步
    // 系统调用，全部阻塞在 UI isolate 上；备份文件多起来（上限 50 份）时
    // 打开备份列表会明显顿一下。
    final modified = <FileSystemEntity, DateTime>{};
    for (final file in files) {
      modified[file] = await _modifiedTime(file);
    }
    files.sort((a, b) => modified[b]!.compareTo(modified[a]!));
    return files;
  }

  /// 异步取实体修改时间（File 才有 `lastModified`，目录退化到 `stat`）。
  static Future<DateTime> _modifiedTime(FileSystemEntity entity) async {
    if (entity is File) return entity.lastModified();
    return (await entity.stat()).modified;
  }

  /// Restore from a backup file.
  ///
  /// 恢复是**整库替换**，所以顺序必须是：先把当前库留档 → 校验备份可用 →
  /// 关库 → 清掉 -wal/-shm → 覆盖 → 重开。任何一步失败都把原库放回去，
  /// 绝不会出现「恢复到一半，两边都不完整」。
  ///
  /// [archivePrevious] 为 true 时，被替换掉的原库会被**存档**到备份目录
  /// （`discarded-<时间>.db`），而不是失败回滚时临时用的 .before-restore。
  /// 多端同步里「仅保留云端」必须走这条路：我们承诺过用户可以再把本机那份
  /// 数据找回来，那就不能像默认路径那样成功后把它删掉。
  Future<bool> restoreBackup(
    String backupPath, {
    bool archivePrevious = false,
  }) async {
    final dbPath = DatabaseHelper.instance.dbPath;
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final previous = archivePrevious
        ? p.join(backupDir, 'discarded-$stamp.db')
        : '$dbPath.before-restore-$stamp';

    // 存档要写进备份目录，先保证目录在（restoreBackup 平时不走这条路，
    // 只有「仅保留云端」这类要长期保住旧库的场景才需要）。
    if (archivePrevious) await ensureBackupDir();

    // 1. 校验备份本身：打不开或完整性检查不过的直接拒绝，别拿坏文件去覆盖。
    if (!await _isUsableDatabase(backupPath)) {
      debugPrint('备份文件不可用，已取消恢复：$backupPath');
      return false;
    }

    bool hadPrevious = false;
    try {
      // 2. 当前库留档（关库后再复制，保证是落盘状态）。
      await DatabaseHelper.instance.closeDatabase();
      final current = File(dbPath);
      if (await current.exists()) {
        await current.copy(previous);
        hadPrevious = true;
      }
      await _deleteSidecars(dbPath);

      // 3. 覆盖并重开。
      await File(backupPath).copy(dbPath);
      await _deleteSidecars(dbPath);
      await DatabaseHelper.instance.database;
      await DatabaseHelper.instance.reloadAll();

      // 只有「不需要存档」的临时留档才删；用户显式要求保留的必须留着，
      // 否则我们承诺的「舍弃后仍可恢复」就是一句空话。
      if (hadPrevious && !archivePrevious) {
        try {
          await File(previous).delete();
        } catch (_) {}
      }
      return true;
    } catch (e) {
      debugPrint('恢复备份失败，正在回滚：$e');
      // 4. 回滚：把刚才留档的原库放回去，尽量让用户回到恢复前的状态。
      try {
        await DatabaseHelper.instance.closeDatabase();
        await _deleteSidecars(dbPath);
        if (hadPrevious && await File(previous).exists()) {
          await File(previous).copy(dbPath);
          await _deleteSidecars(dbPath);
        }
      } catch (rollbackError) {
        debugPrint('回滚原库失败：$rollbackError');
      }
      try {
        await DatabaseHelper.instance.database;
      } catch (openError) {
        debugPrint('回滚后重开数据库失败：$openError');
      }
      return false;
    }
  }

  /// 备份文件是否是能打开、且完整性检查通过的真实数据库。
  Future<bool> _isUsableDatabase(String path) async {
    if (!await File(path).exists()) return false;
    Database? probe;
    try {
      probe = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      final rows = await probe.rawQuery('PRAGMA integrity_check');
      if (rows.isEmpty) return false;
      return '${rows.first.values.first}'.toLowerCase() == 'ok';
    } catch (error) {
      debugPrint('校验备份失败：$path（$error）');
      return false;
    } finally {
      try {
        await probe?.close();
      } catch (_) {}
    }
  }

  /// 删掉主库旁的 -wal / -shm / -journal：整库替换时必须清干净，否则旧日志
  /// 会把刚换上的库改回损坏状态。
  Future<void> _deleteSidecars(String dbPath) async {
    for (final suffix in ['-wal', '-shm', '-journal']) {
      try {
        final file = File('$dbPath$suffix');
        if (await file.exists()) await file.delete();
      } catch (error) {
        debugPrint('清理 $suffix 失败：$error');
      }
    }
  }

  /// 「曾舍弃的数据库」存档（同步里选择「仅保留云端」时留下的本机旧库）。
  ///
  /// 与普通自动备份分开放、单独命名，是为了**不让它们被 50 份滚动上限
  /// 清掉**：用户之所以敢点「舍弃本机数据」，凭的就是这份文件还在。
  Future<List<File>> listDiscardedBackups() async {
    await ensureBackupDir();
    final dir = Directory(backupDir);
    if (!await dir.exists()) return const [];
    final files = <File>[];
    await for (final entity in dir.list()) {
      if (entity is File && p.basename(entity.path).startsWith('discarded-')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// 删除全部备份文件
  Future<void> clearAllBackups() async {
    await ensureBackupDir();
    final dir = Directory(backupDir);
    final files = await dir.list().toList();
    for (final file in files) {
      // 只清普通自动备份；discarded-*.db 是用户「舍弃数据」时承诺永久保留的
      // 存档，导出目录里的其它用户文件也不该被顺手删掉。
      if (file is File && _isRegularBackup(file.path)) {
        await file.delete();
      }
    }
  }

  /// Delete a specific backup file
  Future<void> deleteBackup(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<void> _cleanupOldBackups() async {
    final dir = Directory(backupDir);
    if (!await dir.exists()) return;

    // 只有 backup_*.db 参与 50 份滚动上限；discarded-* 永久存档与用户导出
    // 的 scores_*.csv 不在此列（旧实现按目录内所有文件排序删除，会把它们
    // 连同刚导出的表格一起清掉）。
    final files = (await dir.list().toList())
        .where((entity) => entity is File && _isRegularBackup(entity.path))
        .toList();
    // 同 listBackups：不在排序比较器里做同步 stat。
    final modified = <FileSystemEntity, DateTime>{};
    for (final file in files) {
      modified[file] = await _modifiedTime(file);
    }
    files.sort((a, b) => modified[a]!.compareTo(modified[b]!));

    while (files.length > maxBackups) {
      await files.first.delete();
      files.removeAt(0);
    }
  }

  static bool _isRegularBackup(String path) {
    final name = p.basename(path);
    return name.startsWith('backup_') && name.toLowerCase().endsWith('.db');
  }

  // ---- 导出 / 导入（整库 .db）----

  /// 把整库导出成一份独立的 `.db` 文件（用户选择的路径，允许覆盖）。
  ///
  /// 用 `VACUUM INTO` 写临时文件（一致性快照，不关库、不阻塞查询），成功后再
  /// 替换目标文件，绝不留下半成品。失败会抛异常——调用方必须能把错误报出来，
  /// 不能像旧实现那样把 `null` 当成功路径显示。
  Future<String> exportDatabaseToFile(String targetPath) async {
    final tmp = '$targetPath.exporting-${DateTime.now().microsecondsSinceEpoch}';
    try {
      final db = await DatabaseHelper.instance.database;
      await _deleteIfExists(tmp);
      await db.execute('VACUUM INTO ?', [tmp]);
      final target = File(targetPath);
      await target.parent.create(recursive: true);
      if (await target.exists()) await target.delete();
      await File(tmp).rename(targetPath);
      return targetPath;
    } finally {
      await _deleteIfExists(tmp);
    }
  }

  /// 读取全部评分记录原始行（导出表格用，不走整库 JSON 编解码）。
  Future<List<Map<String, Object?>>> allScoreRecords() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('score_records', orderBy: 'create_time, id');
    return [for (final row in rows) Map<String, Object?>.from(row)];
  }

  /// 把全部评分记录写成 CSV 文件（UTF-8 BOM + RFC4180 转义）。
  ///
  /// 返回 false 表示没有任何记录（不写只有表头的空文件）。
  ///
  /// * BOM：Windows 版 Excel 对无 BOM 的 UTF-8 CSV 按 ANSI 解码，中文会乱码；
  /// * 转义：变动原因里可能含逗号 / 引号 / 换行（见 HeavyCompute.buildScoresCsv）。
  Future<bool> exportScoresCsv(String targetPath) async {
    final rows = await allScoreRecords();
    final csv = await HeavyCompute.buildScoresCsv(rows);
    if (csv.isEmpty) return false;
    await File(targetPath).writeAsString('\uFEFF$csv', flush: true);
    return true;
  }

  // ---- JSON Export/Import ----
  /// 导出整库业务表为 JSON（旧版兼容格式）。
  ///
  /// 表数据从数据库读出来后，缩进美化编码放到后台 isolate：几万条记录的库
  /// 光 `JsonEncoder.withIndent` 就能吃掉上百毫秒的主 isolate 时间。
  ///
  /// 包含全部 8 张业务表（含预设评分项、回收站与修改历史）：旧实现只导出 5 张，
  /// 导入后 score_records.score_item_id 指向不存在的评分项，回收站/历史也丢了。
  Future<String> exportToJson() async {
    final db = await DatabaseHelper.instance.database;
    final data = <String, Object?>{
      'format': 'class_score.data-json',
      'version': 1,
      'groups': await db.query('groups'),
      'students': await db.query('students'),
      'score_items': await db.query('score_items'),
      'score_records': await db.query('score_records'),
      'score_record_logs': await db.query('score_record_logs'),
      'score_record_archives': await db.query('score_record_archives'),
      'course_schedule': await db.query('course_schedule'),
      'schedule_adjustment': await db.query('schedule_adjustment'),
      'export_time': DateTime.now().toIso8601String(),
    };
    return HeavyCompute.encodeJsonPretty(data);
  }

  /// 导入 JSON 快照（整库业务数据覆盖式导入，不动 app_settings / usb_keys）。
  ///
  /// 整段导入放在**一个事务**里：要么全部生效，要么原样保留。
  ///
  /// 相对旧实现修掉的三处数据错误：
  /// 1. **不再丢弃 id**。旧实现 `map.remove('id')` 让数据库重新自增编号，
  ///    而 score_records.target_id / students.group_id / score_item_id 仍然
  ///    指着旧行号——导入完成后所有评分记录都挂到了不存在的学生身上。
  /// 2. **导入前先校验结构**：JSON 不是对象、某张表不是对象数组时直接返回
  ///    false，一个字段都不删；旧实现遇到 `{}` 也会清空 5 张表并报成功。
  /// 3. **备份失败就中止**：拿不到快照时不做任何删除。
  ///
  /// 注意：调用方应先关闭多端同步（整库替换后旧的同步身份已作废）。
  Future<bool> importFromJson(String jsonStr) async {
    try {
      // 整库 JSON 的解码同样搬到后台 isolate。
      final decoded = await HeavyCompute.decodeJson(jsonStr);
      if (decoded is! Map) return false;
      final data = Map<String, dynamic>.from(decoded);

      // 写入顺序按外键依赖：组 → 学生 → 评分项 → 记录 → 历史/回收站。
      const tables = <String>[
        'groups',
        'students',
        'score_items',
        'score_records',
        'score_record_logs',
        'score_record_archives',
        'course_schedule',
        'schedule_adjustment',
      ];
      // 至少要包含一张可识别的业务表，不能拿一份毫不相干的 JSON 把库清空。
      if (!tables.any(data.containsKey)) return false;

      final rowsByTable = <String, List<Map<String, dynamic>>>{};
      for (final table in tables) {
        final raw = data[table];
        if (raw == null) {
          rowsByTable[table] = const [];
          continue;
        }
        if (raw is! List) return false;
        final rows = <Map<String, dynamic>>[];
        for (final row in raw) {
          if (row is! Map) return false;
          rows.add(Map<String, dynamic>.from(row));
        }
        rowsByTable[table] = rows;
      }

      final backup = await createBackup(force: true);
      if (backup == null) return false;

      final db = await DatabaseHelper.instance.database;
      await db.transaction((txn) async {
        // 先清空（顺序与外键相反），再按依赖顺序写回。
        for (final table in tables.reversed) {
          await txn.delete(table);
        }
        // 整库业务数据被替换：旧的行号↔uid 身份映射、待发布日志与冲突留痕
        // 都已作废，不清掉的话新行会顶着旧身份被同步到对端。
        await txn.delete('sync_entity_index');
        await txn.delete('sync_change_log');
        await txn.delete('sync_conflict');
        for (final table in tables) {
          for (final row in rowsByTable[table]!) {
            await txn.insert(table, row);
          }
        }
      });

      await DatabaseHelper.instance.reloadAll();
      return true;
    } catch (e) {
      debugPrint('导入 JSON 失败（原数据保持不变）：$e');
      return false;
    }
  }

  // ---- Reset Operations ----

  /// 破坏性操作前的强制快照：必须真的拿到一份备份才允许继续。
  ///
  /// 旧实现只 `await createBackup(force: true)` 而丢弃返回值——备份失败
  /// （磁盘满 / 被占用）时照样继续删数据，安全网形同虚设。
  Future<String> _requireBackupBeforeDestructive(String action) async {
    final path = await createBackup(force: true);
    if (path == null) {
      throw StateError('无法创建备份，已取消$action（未改动任何数据）');
    }
    return path;
  }

  /// 清空业务表 + 释放同步身份（业务行都已删除，旧 uid 映射不能再复用）。
  ///
  /// 若同步开着，DELETE 触发器会先为每行记下删除事件并清掉身份；这里的
  /// `DELETE FROM sync_entity_index` 只是幂等兜底（同步关闭时触发器不跑，
  /// 旧身份会残留并被之后新插入的同号行错误继承）。
  Future<void> _clearBusinessTables(
    DatabaseExecutor tx,
    List<String> tables, {
    bool clearSyncState = false,
  }) async {
    for (final table in tables) {
      await tx.delete(table);
    }
    for (final table in tables) {
      await tx.delete(
        'sync_entity_index',
        where: 'table_name = ?',
        whereArgs: [table],
      );
    }
    if (clearSyncState) {
      await tx.delete('sync_entity_index');
      await tx.delete('sync_change_log');
      await tx.delete('sync_conflict');
      await tx.update(
        'sync_meta',
        {'v': '0'},
        where: 'k = ?',
        whereArgs: ['enabled'],
      );
    }
  }

  /// 清除全部评分记录：记录、回收站、修改历史一起清（否则清完还能从回收站
  /// 恢复出记录，修改历史也成了指向不存在记录的孤儿行）。
  Future<void> resetScoreRecords() async {
    await _requireBackupBeforeDestructive('清除评分记录');
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _clearBusinessTables(txn, const [
        'score_record_logs',
        'score_record_archives',
        'score_records',
      ]);
    });
    await DatabaseHelper.instance.reloadAll();
  }

  Future<void> resetGroups() async {
    await _requireBackupBeforeDestructive('重置分组');
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _clearBusinessTables(txn, const [
        'score_record_logs',
        'score_record_archives',
        'score_records',
        'students',
        'groups',
      ]);
    });
    await DatabaseHelper.instance.reloadAll();
  }

  /// 重置数据库：清空全部班级业务数据（分组、学生、预设评分项、评分记录及
  /// 回收站/历史、课程表与调休），**保留**设置与解锁凭据（PIN、主题、计分规则、
  /// 同步配置、USB 密钥）。
  ///
  /// 同步开着时删除会被变更捕获记录下来并传播到云端——这是「重置」的应有
  /// 语义；调用方必须在确认文案里提醒用户这一点。
  Future<void> resetAll() async {
    await _requireBackupBeforeDestructive('重置数据库');
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _clearBusinessTables(txn, const [
        'score_record_logs',
        'score_record_archives',
        'score_records',
        'students',
        'groups',
        'score_items',
        'course_schedule',
        'schedule_adjustment',
      ]);
    });
    await DatabaseHelper.instance.reloadAll();
  }

  /// 重置全部设置（恢复出厂）：清空全部业务数据 + 全部设置 + 已登记的 USB
  /// 密钥，并作废同步配置与身份。
  ///
  /// **不动备份目录**：重置前生成的那份快照必须保留，否则一旦误点就再也回不来
  /// （旧实现 `resetAll()` 后紧跟 `clearAllBackups()`，把刚做的备份和
  /// 永久保留的 discarded-* 存档一起删了）。调用方应先关闭同步。
  Future<void> resetAllSettings() async {
    await _requireBackupBeforeDestructive('重置全部设置');
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _clearBusinessTables(txn, const [
        'score_record_logs',
        'score_record_archives',
        'score_records',
        'students',
        'groups',
        'score_items',
        'course_schedule',
        'schedule_adjustment',
        'usb_keys',
        'app_settings',
      ], clearSyncState: true);
      // 业务表都删了，再补清一次（上面的每表 sync 索引清理已覆盖业务表，
      // 这里把可能的孤儿索引全部清掉）。
      await txn.delete('sync_entity_index');
    });
    await DatabaseHelper.instance.reloadAll();
  }
}

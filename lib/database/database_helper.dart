import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart' as p;

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._();
  DatabaseHelper._();

  /// 缓存的是「打开数据库」这个 Future，而不是打开后的 Database。
  ///
  /// 多个 Provider 在首帧后会同时首次访问数据库；如果只缓存结果，第一个
  /// openDatabase 还没返回时其他调用会各自再开一次同一个文件，造成锁竞争和
  /// 重复迁移，直接把 UI isolate 卡住。缓存 Future 后所有调用共享同一次打开。
  Future<Database>? _databaseFuture;

  /// 数据库目录覆盖（测试用）。
  ///
  /// 默认目录取自 `Platform.resolvedExecutable`（exe 同级的 `data/`）；在
  /// `flutter test` 下那是 flutter_tester 所在目录，测试若不覆盖就会把库写到
  /// Flutter SDK 目录里，因此留出这个注入点。
  @visibleForTesting
  static String? dbDirOverride;

  static bool _ffiInitialized = false;

  /// 在主 isolate 上提前加载 sqlite3.dll。
  ///
  /// Windows 版 sqfliteFfiInit() 会同步 `sqlite3.openInMemory()`（包里注明
  /// 必须留在主 isolate，放到后台 isolate 会坏），这一步会卡住当前 isolate。
  /// 由 main() 在 runApp 之前调用，加载页就不会被 DLL 初始化拖住。
  static void initializeFfi() {
    if (_ffiInitialized) return;
    sqfliteFfiInit();
    _ffiInitialized = true;
  }

  String get dbDir {
    final override = dbDirOverride;
    if (override != null) return override;
    final exePath = Platform.resolvedExecutable;
    final exeDir = p.dirname(exePath);
    return p.join(exeDir, 'data');
  }

  String get dbPath => p.join(dbDir, 'score.db');

  Future<Database> get database {
    final existing = _databaseFuture;
    if (existing != null) return existing;
    final opening = _initDatabase();
    _databaseFuture = opening;
    // 打开失败时允许下次重试，不要把失败的 Future 永久缓存下去。
    return opening.catchError((Object error, StackTrace stack) {
      if (identical(_databaseFuture, opening)) _databaseFuture = null;
      return Future<Database>.error(error, stack);
    });
  }

  /// 最近一次打开数据库失败的原因（UI 可据此提示，而不是一直转圈）。
  String? lastOpenError;

  Future<Database> _initDatabase() async {
    final dir = Directory(dbDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    initializeFfi();
    final options = OpenDatabaseOptions(
      version: 13,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    try {
      final db = await databaseFactoryFfi.openDatabase(dbPath, options: options);
      lastOpenError = null;
      return db;
    } catch (error) {
      // 打开失败（库被占用 / 文件损坏 / 迁移中途断电）不能让 App 永久卡在
      // 加载页：先保住原文件，再尽量从最近的备份恢复，最后才重开一个空库。
      // 失败原因记录下来供 UI 提示，绝不静默丢数据。
      lastOpenError = '$error';
      final text = '$error'.toLowerCase();
      // 只有「文件本身坏了」才允许动手换库。被占用 / 只读 / 没权限时绝不能
      // 把一份完好、可能正被别的实例使用的库改名或覆盖——那才是真的丢数据。
      // 坏库的判据：SQLITE_NOTADB(26)、CORRUPT(11)、malformed 之类。
      final corrupt =
          text.contains('sqlite_error: 26') ||
          text.contains('sqlite_error: 11') ||
          text.contains('file is not a database') ||
          text.contains('malformed') ||
          text.contains('database disk image is corrupted');
      if (!corrupt) {
        debugPrint('数据库打不开（非损坏，可能是被占用 / 权限），保留原文件：$error');
        rethrow;
      }
      debugPrint('打开数据库失败，尝试自愈：$error');
      final recovered = await _recoverDatabase(error, options);
      if (recovered != null) return recovered;
      rethrow;
    }
  }

  /// 自愈：把坏文件留证 → 用最新可用备份顶替 → 仍不行就建空库。
  ///
  /// 返回 null 表示连「建空库」都失败（例如目录只读），由调用方重新抛出。
  Future<Database?> _recoverDatabase(
    Object cause,
    OpenDatabaseOptions options,
  ) async {
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');

    // 1. 保住现场：损坏 / 异常的原库改名留档，绝不覆盖删除。
    try {
      final file = File(dbPath);
      if (await file.exists()) {
        await file.rename('$dbPath.broken-$stamp');
      }
    } catch (error) {
      debugPrint('留档坏库失败：$error');
    }
    await _deleteSidecars();

    // 2. 用最新的备份顶替（逐个试，直到有一个能打开且完整性检查通过）。
    for (final candidate in await _candidateBackups()) {
      try {
        final probe = await databaseFactoryFfi.openDatabase(candidate);
        final rows = await probe.rawQuery('PRAGMA integrity_check');
        final ok =
            rows.isNotEmpty &&
            '${rows.first.values.first}'.toLowerCase() == 'ok';
        await probe.close();
        if (!ok) continue;

        await File(candidate).copy(dbPath);
        await _deleteSidecars();
        final db = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: options,
        );
        lastOpenError = '已从备份恢复（原库已留档）';
        debugPrint('数据库已从备份恢复：$candidate');
        return db;
      } catch (error) {
        debugPrint('备份不可用：$candidate（$error）');
      }
    }

    // 3. 没有可用备份：建一个全新的空库，至少保证 App 能启动。
    try {
      await _deleteSidecars();
      final db = await databaseFactoryFfi.openDatabase(dbPath, options: options);
      lastOpenError = '数据库损坏且没有可用备份，已新建空库（原库已留档）';
      debugPrint('数据库损坏且无备份，已新建空库（原因：$cause）');
      return db;
    } catch (error) {
      debugPrint('重建空库失败：$error');
      return null;
    }
  }

  /// 备份候选（新 → 旧）：数据库同级的上层 `backups/` 目录。
  Future<List<String>> _candidateBackups() async {
    try {
      final dir = Directory(p.join(dbDir, '..', 'backups'));
      if (!await dir.exists()) return const [];
      final files = (await dir.list().toList())
          .whereType<File>()
          .where((file) => file.path.toLowerCase().endsWith('.db'))
          .toList();
      files.sort(
        (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
      );
      return files.map((file) => file.path).toList();
    } catch (error) {
      debugPrint('列出备份失败：$error');
      return const [];
    }
  }

  /// 删掉主库旁的 -wal / -shm / -journal：替换或重建库文件时必须清干净，
  /// 否则旧日志会把新库改回损坏状态。
  Future<void> _deleteSidecars() async {
    for (final suffix in ['-wal', '-shm', '-journal']) {
      for (final base in [dbPath, p.join(dbDir, 'score.db')]) {
        try {
          final file = File('$base$suffix');
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE groups (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE students (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        student_number TEXT NOT NULL DEFAULT '',
        group_id INTEGER NOT NULL,
        FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_student_number ON students(student_number)',
    );
    await db.execute('''
      CREATE TABLE score_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        target_type TEXT NOT NULL,
        target_id INTEGER NOT NULL,
        score REAL NOT NULL,
        reason TEXT,
        score_item_id INTEGER,
        custom_name TEXT,
        create_time TEXT NOT NULL,
        period INTEGER NOT NULL DEFAULT 1
      )
    ''');
    await _createV2Tables(db);
    await _createV3Tables(db);
    await _createV4Tables(db);
    await _createV5Tables(db);
    await _createV6Tables(db);
    await _createV7Tables(db);
    await _createV8Tables(db);
    await _createV9Tables(db);
    await _createV10Tables(db);
    await _createV11Tables(db);
    await _createV12Tables(db);
    await _createV13Indexes(db);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _createV2Tables(db);
    }
    if (oldVersion < 3) {
      await _createV3Tables(db);
    }
    if (oldVersion < 4) {
      await _createV4Tables(db);
      // Add new columns to score_records
      try {
        await db.execute(
          'ALTER TABLE score_records ADD COLUMN score_item_id INTEGER',
        );
      } catch (_) {}
      try {
        await db.execute(
          'ALTER TABLE score_records ADD COLUMN custom_name TEXT',
        );
      } catch (_) {}
    }
    if (oldVersion < 5) {
      await _createV5Tables(db);
    }
    if (oldVersion < 6) {
      await _createV6Tables(db);
    }
    if (oldVersion < 7) {
      await _createV7Tables(db);
    }
    if (oldVersion < 8) {
      await _createV8Tables(db);
    }
    if (oldVersion < 9) {
      await _createV9Tables(db);
    }
    if (oldVersion < 10) {
      await _createV10Tables(db);
    }
    if (oldVersion < 11) {
      await _createV11Tables(db);
    }
    if (oldVersion < 12) {
      await _createV12Tables(db);
    }
    if (oldVersion < 13) {
      await _createV13Indexes(db);
    }
  }

  Future<void> _createV6Tables(Database db) async {
    // 为 score_records 表添加 period 字段
    try {
      await db.execute(
        'ALTER TABLE score_records ADD COLUMN period INTEGER NOT NULL DEFAULT 1',
      );
    } catch (_) {}
    // 为已有的记录设置 period = 1（这些是旧数据）
    try {
      await db.execute(
        'UPDATE score_records SET period = 1 WHERE period IS NULL',
      );
    } catch (_) {}
    // 初始化默认周期设置为 1
    try {
      await db.insert('app_settings', {
        'key': 'current_period',
        'value': '1',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  Future<void> _createV7Tables(Database db) async {
    // 为 score_records 表添加 is_quick 字段，用于标识快速评分产生的记录
    try {
      await db.execute(
        'ALTER TABLE score_records ADD COLUMN is_quick INTEGER NOT NULL DEFAULT 0',
      );
    } catch (_) {}
  }

  Future<void> _createV8Tables(Database db) async {
    // 回收站：保存被删除的评分记录，供“恢复/永久删除/7天后自动清理”
    await db.execute('''
      CREATE TABLE IF NOT EXISTS score_record_archives (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL,
        target_type TEXT NOT NULL,
        target_id INTEGER NOT NULL,
        score REAL NOT NULL,
        reason TEXT,
        score_item_id INTEGER,
        custom_name TEXT,
        create_time TEXT NOT NULL,
        period INTEGER NOT NULL DEFAULT 1,
        is_quick INTEGER NOT NULL DEFAULT 0,
        deleted_at TEXT NOT NULL
      )
    ''');
    // 单条评分记录的修改历史（新增/补充变动原因/修改/删除）
    await db.execute('''
      CREATE TABLE IF NOT EXISTS score_record_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL,
        action_type TEXT NOT NULL,
        field TEXT,
        old_value TEXT,
        new_value TEXT,
        content TEXT,
        log_time TEXT NOT NULL
      )
    ''');
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_score_record_logs_record_id ON score_record_logs(record_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_score_record_archives_deleted_at ON score_record_archives(deleted_at)',
      );
    } catch (_) {}
  }

  Future<void> _createV9Tables(Database db) async {
    // 学生是否参与其小组总分统计：1 参与（默认），0 不参与
    try {
      await db.execute(
        'ALTER TABLE students ADD COLUMN include_in_group_total INTEGER NOT NULL DEFAULT 1',
      );
    } catch (_) {}
  }

  // ---- V11：多端同步（S3）----
  //
  // 只**新增**表与触发器，不动任何既有表——升级对老数据是纯新增操作，
  // 中途失败只是整体回滚，业务数据毫发无损。这是「不能丢数据」的底线。
  //
  // 变更捕获用 SQLite 触发器，而不是逐个改三十个写方法：
  //   ① 触发器与业务写在同一个事务里，不可能出现「写了业务没记账」；
  //   ② 不用在 database_helper 里铺三十处调用，改动面小、也不会漏；
  //   ③ 将来加新写方法无需补钩子（多窗口写入同样被覆盖）。
  //
  // 触发器**只记事件（表 / 行号 / 操作），不记行内容**：行内容由发布端在
  // 发布那一刻按行号现读。这样既躲开「SQLite 编译时可能没带 json1」的
  // 风险，也天然把同一行的多次连改折叠成一次。
  Future<void> _createV11Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_meta (
        k TEXT PRIMARY KEY,
        v TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_entity_index (
        table_name TEXT NOT NULL,
        entity_uid TEXT NOT NULL,
        local_id INTEGER NOT NULL,
        origin_device TEXT,
        origin_row_id INTEGER,
        PRIMARY KEY (table_name, entity_uid)
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_entity_local
        ON sync_entity_index(table_name, local_id)
    ''');
    // 远端行身份：把「某台设备的某个行号」映射到本地行号。
    // 外键（students.group_id / score_records.target_id …）里带的是对方设备的
    // 行号，回放时必须先翻译成本地行号，否则会把学生挂到别的组上。
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_entity_origin
        ON sync_entity_index(table_name, origin_device, origin_row_id)
    ''');
    // pending=1 表示尚未发布；回放远端事件期间总开关被临时关掉，
    // 所以回放既不会重复记账、也不会把自己刚应用的内容再传回去（防回声）。
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_change_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source_device TEXT NOT NULL,
        origin_time INTEGER NOT NULL,
        table_name TEXT NOT NULL,
        row_id INTEGER NOT NULL,
        entity_uid TEXT,
        op TEXT NOT NULL,
        pending INTEGER NOT NULL DEFAULT 1
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sync_log_pending
        ON sync_change_log(pending, id)
    ''');
    // 冲突留痕：远端与本地都改过同一行时把两边都留下来给人看，绝不静默丢。
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_conflict (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        table_name TEXT NOT NULL,
        entity_uid TEXT NOT NULL,
        local_payload TEXT,
        remote_payload TEXT,
        local_time INTEGER,
        remote_time INTEGER,
        created_at TEXT NOT NULL,
        resolution TEXT NOT NULL DEFAULT 'local_kept'
      )
    ''');
    await db.execute(
      "INSERT OR IGNORE INTO sync_meta (k, v) VALUES ('enabled', '0')",
    );
    await db.execute(
      "INSERT OR IGNORE INTO sync_meta (k, v) "
      "VALUES ('device', lower(hex(randomblob(4))))",
    );
    for (final table in syncTables) {
      await _createSyncTriggersFor(db, table);
    }
  }

  /// v12：给「引用已删除行」的两张表加**持久化 uid 列**。
  ///
  /// 起因（2026-12-04 云端实测发现）：回收站记录与修改历史的外键，在发布时
  /// 一律翻成 null。根因是**时序**——归档/写日志时引用的是 score_records 的
  /// 行号，而删除触发器会立刻 DELETE FROM sync_entity_index 把这行的 uid
  /// 销毁；等到真正发布（encodeRow）时再按行号去翻，映射早没了。
  ///
  /// 结论：uid 不能只在 sync_entity_index 里维护，引用方必须**在自己这一行上
  /// 留一份**。否则任何「先删行、后发事件」的路径都会永久丢失引用。
  ///
  /// - record_uid：指向 score_records 的 uid（可能已删，故不建外键）。
  /// - target_uid / score_item_uid：回收站记录指向学生/小组与评分项的 uid。
  ///
  /// **迁移只加列，绝不 UPDATE 任何既有行。** 这一点是实测出来的：v11 的
  /// sync_* 触发器是「AFTER UPDATE + 总开关」，给 1366 行补值会一次性打出
  /// 1370 条伪变更——用户什么都没做，云端却多出 1370 条「update」，对端
  /// 回放时又会把这些行再改一遍。补值本身也没有收益：能补上的值，发布时
  /// 的回退分支（按行号查 sync_entity_index）同样查得到；补不上的（被引用
  /// 行已删）回退分支也查不到。
  ///
  /// **幂等**：ALTER TABLE 失败（列已存在）一律吞掉，重跑无副作用。
  Future<void> _createV12Tables(Database db) async {
    const added = <String, List<String>>{
      'score_record_logs': ['record_uid'],
      'score_record_archives': ['record_uid', 'target_uid', 'score_item_uid'],
    };
    for (final entry in added.entries) {
      for (final column in entry.value) {
        try {
          await db.execute('ALTER TABLE ${entry.key} ADD COLUMN ${column} TEXT');
        } catch (_) {
          // 列已存在：重复升级 / 备份回滚后重跑都安全。
        }
      }
    }
    // **加列失败必须让整次迁移失败**：否则库里没有这列、版本却已经升到 12，
    // 之后每条引用该列的 SQL 都会报 "no such column" —— 升级「成功」了，
    // 功能却是坏的，而且用户毫无察觉（直到同步时才炸）。
    //
    // 抛出去之后：sqflite 把 onUpgrade 整体包在事务里 → 异常 → 事务回滚 →
    // 库停在旧版原样（连半截列都不会留），启动页提示失败；用户修掉原因
    // （磁盘满 / 文件只读 / 被占用）后下次启动重新升级即可。
    //
    // 这也是「迁移失败绝不做破坏性操作」的实现：这里只抛错，不改名、不换库。
    for (final entry in added.entries) {
      final info = await db.rawQuery('PRAGMA table_info("${entry.key}")');
      final names = info.map((row) => row['name'] as String).toSet();
      for (final column in entry.value) {
        if (!names.contains(column)) {
          throw StateError(
            '数据库迁移失败：${entry.key} 缺少新列 $column（库版本保持不变，'
            '请检查磁盘空间/文件权限后重新启动应用）',
          );
        }
      }
    }
  }

  /// 仅供测试：重跑一次 v12 迁移，验证它幂等。
  @visibleForTesting
  Future<void> debugRunV12Migration() async =>
      _createV12Tables(await database);

  /// v13：给 score_records 补两条业务索引。
  ///
  /// 起因（2026-12-08 性能实测）：这张表**一条业务索引都没有**，而它上面跑的
  /// 全是「按学生/小组汇总分数」的聚合查询。每个学生的总分都靠一次全表扫描
  /// 才能关联出他的记录，班里有几个学生就扫几遍。
  ///
  /// 实测（1800 学生 / 12 万行 / 每期 3 万行，已预热取单次）：
  ///   · 学生总分聚合：51ms → 25ms（`target_type, target_id, period`）
  ///   · 小组总分聚合：55ms → 29ms
  ///   · 「最近 N 条」分页：16ms → 0ms（`period, create_time`）
  ///   · 整期记录列表（3 万行全取）：121ms → 93ms
  /// 建索引一次性开销：12 万行约 96ms + 79ms（只在升级那一次）。
  ///
  /// 两条索引各有分工，缺一不可：
  ///   · `target` 服务 LEFT JOIN 的谓词（target_type/target_id/period 三段全等）
  ///   · `period_time` 服务「按周期取、按时间倒序、只取前 N 条」——SQLite 可以
  ///     顺着索引走 N 行就停，不必把整期排完序再截断
  ///
  /// **只加索引，不动任何数据。** 索引是纯结构变更：不加列、不 UPDATE 行，
  /// 因此不会触发 v11 的 `*_sync_au` 触发器（云端不会凭空多出伪变更）。
  ///
  /// **幂等**：`IF NOT EXISTS`，重复执行无副作用（备份回滚后重跑也安全）。
  Future<void> _createV13Indexes(Database db) async {
    const indexes = <String, String>{
      'idx_score_records_target':
          'CREATE INDEX IF NOT EXISTS idx_score_records_target '
              'ON score_records(target_type, target_id, period)',
      'idx_score_records_period_time':
          'CREATE INDEX IF NOT EXISTS idx_score_records_period_time '
              'ON score_records(period, create_time)',
    };
    for (final statement in indexes.values) {
      await db.execute(statement);
    }
    // **建索引失败必须让整次迁移失败**：和 v12 加列同理——吞掉异常就会
    // 「版本升到 13、索引却不在」，之后每次聚合都退化成全表扫描，用户只会
    // 觉得「这版还是卡」，而没有任何地方报错。
    //
    // 抛出去之后：sqflite 把 onUpgrade 整体包在事务里 → 异常 → 事务回滚 →
    // 库停在旧版原样（索引一条都不会留下），启动页提示失败；用户腾出磁盘
    // 空间后下次启动重新升级即可。这里只抛错，不改名、不换库。
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' "
      "AND name IN (${indexes.keys.map((n) => "'$n'").join(',')})",
    );
    final created = rows.map((r) => r['name'] as String).toSet();
    final missing = indexes.keys.toSet().difference(created);
    if (missing.isNotEmpty) {
      throw StateError(
        '数据库迁移失败：score_records 缺少索引 $missing（库版本保持不变，'
        '请检查磁盘空间/文件权限后重新启动应用）',
      );
    }
  }

  /// 仅供测试：重跑一次 v13 迁移，验证它幂等。
  @visibleForTesting
  Future<void> debugRunV13Migration() async => _createV13Indexes(await database);

  /// 参与同步的业务表（全部以整数 id 为主键）。
  ///
  /// **不含** app_settings：它是文本主键的键值表，按「整份设置」比对差异更合适
  /// （由发布端处理）。**不含** usb_keys 与 pin 相关：解锁凭据不跨机复制。
  static const List<String> syncTables = [
    'groups',
    'students',
    'score_items',
    'score_records',
    'score_record_logs',
    'score_record_archives',
    'course_schedule',
    'schedule_adjustment',
  ];

  /// 建某张表的三个变更捕获触发器（幂等：先 DROP 再建）。
  ///
  /// 总开关关闭时触发器立刻返回——关掉同步后业务写是零额外开销。
  Future<void> _createSyncTriggersFor(Database db, String table) async {
    const guard = "(SELECT v FROM sync_meta WHERE k='enabled') = '1'";
    const device = "(SELECT v FROM sync_meta WHERE k='device')";
    const now =
        "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)";

    for (final suffix in ['_sync_ai', '_sync_au', '_sync_ad']) {
      await db.execute('DROP TRIGGER IF EXISTS $table$suffix');
    }

    // 新增：顺手分配稳定身份（行号 → uid），供多端识别同一行。
    await db.execute('''
      CREATE TRIGGER ${table}_sync_ai AFTER INSERT ON $table
      WHEN $guard
      BEGIN
        INSERT INTO sync_entity_index (table_name, entity_uid, local_id)
        SELECT '$table', lower(hex(randomblob(10))), NEW.id
        WHERE NOT EXISTS (
          SELECT 1 FROM sync_entity_index
          WHERE table_name = '$table' AND local_id = NEW.id
        );
        INSERT INTO sync_change_log
          (source_device, origin_time, table_name, row_id, entity_uid, op, pending)
        VALUES
          ($device, $now, '$table', NEW.id,
           (SELECT entity_uid FROM sync_entity_index
             WHERE table_name = '$table' AND local_id = NEW.id),
           'insert', 1);
      END
    ''');

    // 修改：老行可能是开同步之前就存在的，这里补建身份（幂等）。
    await db.execute('''
      CREATE TRIGGER ${table}_sync_au AFTER UPDATE ON $table
      WHEN $guard
      BEGIN
        INSERT INTO sync_entity_index (table_name, entity_uid, local_id)
        SELECT '$table', lower(hex(randomblob(10))), NEW.id
        WHERE NOT EXISTS (
          SELECT 1 FROM sync_entity_index
          WHERE table_name = '$table' AND local_id = NEW.id
        );
        INSERT INTO sync_change_log
          (source_device, origin_time, table_name, row_id, entity_uid, op, pending)
        VALUES
          ($device, $now, '$table', NEW.id,
           (SELECT entity_uid FROM sync_entity_index
             WHERE table_name = '$table' AND local_id = NEW.id),
           'update', 1);
      END
    ''');

    // 删除：先取走 uid（远端据此删同一行），再把身份登记一并清掉。
    await db.execute('''
      CREATE TRIGGER ${table}_sync_ad AFTER DELETE ON $table
      WHEN $guard
      BEGIN
        INSERT INTO sync_change_log
          (source_device, origin_time, table_name, row_id, entity_uid, op, pending)
        VALUES
          ($device, $now, '$table', OLD.id,
           (SELECT entity_uid FROM sync_entity_index
             WHERE table_name = '$table' AND local_id = OLD.id),
           'delete', 1);
        DELETE FROM sync_entity_index
        WHERE table_name = '$table' AND local_id = OLD.id;
      END
    ''');
  }

  Future<void> _createV10Tables(Database db) async {
    // 调休：把某个日期临时切换成课表中另一天的课程安排（weekday = 0 表示当天无课）
    await db.execute('''
      CREATE TABLE IF NOT EXISTS schedule_adjustment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        date TEXT NOT NULL UNIQUE,
        weekday INTEGER NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    try {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_schedule_adjustment_date ON schedule_adjustment(date)',
      );
    } catch (_) {}
  }

  Future<void> _createV2Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS usb_keys (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        token TEXT NOT NULL,
        label TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
      ''');
  }

  Future<void> _createV5Tables(Database db) async {
    try {
      await db.execute(
        'ALTER TABLE students ADD COLUMN student_number TEXT NOT NULL DEFAULT \'\'',
      );
    } catch (_) {}
    try {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_student_number ON students(student_number)',
      );
    } catch (_) {}
  }

  Future<void> _createV3Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS course_schedule (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        weekday INTEGER NOT NULL,
        course_name TEXT NOT NULL,
        start_time TEXT NOT NULL,
        end_time TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createV4Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS score_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        default_score REAL NOT NULL,
        description TEXT NOT NULL
      )
    ''');
  }

  // ---- 同步支撑（V11）----

  /// 本机设备标识（首启随机生成，用于 journal 归属与快照命名）。
  Future<String> syncDeviceId() async {
    final db = await database;
    final rows = await db.query(
      'sync_meta',
      where: 'k = ?',
      whereArgs: ['device'],
      limit: 1,
    );
    if (rows.isNotEmpty) return rows.first['v'] as String;
    return 'unknown';
  }

  Future<String?> readSyncMeta(String key) async {
    final db = await database;
    final rows = await db.query(
      'sync_meta',
      where: 'k = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['v'] as String?;
  }

  Future<void> writeSyncMeta(String key, String value) async {
    final db = await database;
    await db.insert('sync_meta', {
      'k': key,
      'v': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 打开 / 关闭变更捕获。
  ///
  /// 回放远端事件前必须置为 false：既避免把远端内容当成「本机新变更」再传回去
  /// （回声），也避免触发器在回放过程中给行重新分配身份。
  Future<void> setSyncCaptureEnabled(bool enabled) async {
    final db = await database;
    await db.insert('sync_meta', {
      'k': 'enabled',
      'v': enabled ? '1' : '0',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> isSyncCaptureEnabled() async =>
      (await readSyncMeta('enabled')) == '1';

  /// 给还没有稳定身份的既有行补发 uid（开同步时跑一次，幂等）。
  ///
  /// 一次事务内完成：要么全部补上，要么原样不动。**不改任何 id、不动业务表结构**，
  /// 因此这一步本身不可能破坏数据。
  Future<int> backfillEntityUids({Iterable<String>? tables}) async {
    final db = await database;
    var total = 0;
    await db.transaction((txn) async {
      for (final table in tables ?? syncTables) {
        final rows = await txn.rawQuery('''
          SELECT t.id AS id FROM $table t
          WHERE NOT EXISTS (
            SELECT 1 FROM sync_entity_index i
            WHERE i.table_name = ? AND i.local_id = t.id
          )
        ''', [table]);
        for (final row in rows) {
          // 用 insert 的返回值计数，而不是无脑 total++：uid 万一撞了，
          // ignore 会静默丢掉这条，行就没有身份、也就永远不会被同步出去。
          // （真踩过：早期 uid 由「微秒时间戳 + hashCode」拼成，循环里几乎全撞，
          // 30620 行只补上 1801 个身份，数据悄悄少了。）
          final inserted = await txn.insert('sync_entity_index', {
            'table_name': table,
            'entity_uid': _newUid(),
            'local_id': row['id'],
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          if (inserted > 0) total++;
        }
      }
    });
    return total;
  }

  /// uid 序号：进程内单调递增，保证批量补身份时绝不重复。
  ///
  /// **不要**退回「时间戳 + hashCode」：批量循环里微秒时间戳会重复、
  /// hashCode 也不够散，实测 30620 行几乎全撞成同一个 uid，再配上
  /// ConflictAlgorithm.ignore 就是**静默丢行**（数据看着在，却永远同步不出去）。
  static int _uidCounter = 0;

  static String _newUid() {
    final now = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final seq = (_uidCounter++).toRadixString(36).padLeft(6, '0');
    final rand = Random().nextInt(1 << 32).toRadixString(36);
    return '$now$seq$rand';
  }

  /// 行 → uid。
  Future<String?> entityUidOf(String table, Object rowId) async {
    final db = await database;
    final rows = await db.query(
      'sync_entity_index',
      columns: ['entity_uid'],
      where: 'table_name = ? AND local_id = ?',
      whereArgs: [table, rowId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['entity_uid'] as String?;
  }

  /// uid → 本地行号。
  Future<int?> localIdOf(String table, String uid) async {
    final db = await database;
    final rows = await db.query(
      'sync_entity_index',
      columns: ['local_id'],
      where: 'table_name = ? AND entity_uid = ?',
      whereArgs: [table, uid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['local_id'] as int?;
  }

  /// 登记一行身份（回放远端数据时用；正常写入由触发器负责）。
  Future<void> bindEntityUid(String table, String uid, Object rowId) async {
    final db = await database;
    await db.insert('sync_entity_index', {
      'table_name': table,
      'entity_uid': uid,
      'local_id': rowId,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 读一行（同步发布时按行号取最新内容）。
  Future<Map<String, Object?>?> rawRow(String table, Object rowId) async {
    final db = await database;
    final rows = await db.query(
      table,
      where: 'id = ?',
      whereArgs: [rowId],
      limit: 1,
    );
    return rows.isEmpty ? null : Map<String, Object?>.from(rows.first);
  }

  Future<void> closeDatabase() async {
    final opening = _databaseFuture;
    if (opening == null) return;
    _databaseFuture = null;
    try {
      final db = await opening;
      await db.close();
    } catch (error) {
      // 关库失败（例如打开本来就在失败）不该连锁抛出：置空缓存后下次重新打开。
      debugPrint('关闭数据库失败：$error');
    }
  }

  /// Reload all data after restore/reset - triggers lazy re-initialization
  Future<Database> reloadAll() async {
    await closeDatabase();
    return database;
  }

  // ---- Settings ----
  Future<String?> getSetting(String key) async {
    final db = await database;
    final result = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
    );
    if (result.isNotEmpty) {
      // 历史库 / 手工改过的库里 value 可能是 NULL：直接 as String 会抛类型
      // 错误，而这里被所有 Provider 在启动路径上调用，一个坏键就会让整个
      // 启动失败。统一降级成 null（调用方本来就有默认值）。
      final value = result.first['value'];
      return value?.toString();
    }
    return null;
  }

  Future<void> setSetting(String key, String value) async {
    final db = await database;
    await db.insert('app_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 一次性读取多个设置项（`WHERE key IN (...)`）。
  ///
  /// 启动路径上各 Provider 会连读十几个设置项，逐个 [getSetting] 就是十几次
  /// 串行往返。返回值只包含**库里真实存在**的键，缺失的键由调用方按默认值处理。
  Future<Map<String, String>> getSettings(Iterable<String> keys) async {
    final keyList = keys.toList();
    if (keyList.isEmpty) return const {};
    final db = await database;
    final placeholders = List.filled(keyList.length, '?').join(', ');
    final rows = await db.query(
      'app_settings',
      where: 'key IN ($placeholders)',
      whereArgs: keyList,
    );
    return {
      for (final row in rows)
        if (row['value'] != null)
          row['key'] as String: row['value'].toString(),
    };
  }

  // ---- Score Config ----
  /// 读取计分规则全局设置（学生初始分、小组初始分、小组总分计算方式）
  ///
  /// 一次 `IN` 查询取回三个键。以前是三次串行 [getSetting]，而它又被
  /// [getGroupTotalScores] / [getStudentTotalScores] 等每次刷新各调一遍——
  /// 一次榜单刷新光读配置就要六次往返。
  Future<({double studentInitial, double groupInitial, String mode})>
  _getScoreConfig() async {
    final settings = await getSettings(const [
      'student_initial_score',
      'group_initial_score',
      'group_score_mode',
    ]);
    final studentInitial =
        double.tryParse(settings['student_initial_score'] ?? '') ?? 0.0;
    final groupInitial =
        double.tryParse(settings['group_initial_score'] ?? '') ?? 0.0;
    final mode = settings['group_score_mode'] ?? 'sum';
    return (
      studentInitial: studentInitial,
      groupInitial: groupInitial,
      mode: mode,
    );
  }

  /// 根据小组总分计算方式生成 SQL 表达式（针对已按小组聚合的子查询 m）
  /// m.member_count：小组人数（含不参与小组总分的学生，仅用于展示）；
  /// m.scoring_member_count：参与小组总分统计的人数（总分与人均只按这部分人算）；
  /// m.score_sum：参与统计的成员当期积分变动总和。
  String _groupTotalExpr({
    required ({double studentInitial, double groupInitial, String mode}) config,
  }) {
    final si = config.studentInitial;
    final gi = config.groupInitial;
    // 公式中的「人数」只统计参与小组总分的学生：不参与的学生既不贡献分值，
    // 也不影响「人均得分」的分母与「学生得分总和」的初始分累加。
    final mc = 'COALESCE(m.scoring_member_count, 0)';
    final ss = 'COALESCE(m.score_sum, 0)';
    switch (config.mode) {
      case 'group_init':
        // 小组自定初始分：小组总分 = 小组初始分 + 成员当期积分变动总和
        return '$ss + $gi';
      case 'avg':
        // 人均得分：小组总分 = (成员数 × 学生初始分 + 成员当期积分变动总和) ÷ 成员数
        return 'CASE WHEN $mc > 0 THEN ($mc * $si + $ss) / $mc ELSE 0 END';
      case 'sum':
      default:
        // 学生得分总和：小组总分 = 成员数 × 学生初始分 + 成员当期积分变动总和
        return '$mc * $si + $ss';
    }
  }

  // ---- USB Keys ----
  Future<List<Map<String, dynamic>>> getUsbKeys() async {
    final db = await database;
    return db.query('usb_keys', orderBy: 'id');
  }

  Future<int> insertUsbKey(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('usb_keys', map);
  }

  Future<int> deleteUsbKey(int id) async {
    final db = await database;
    return db.delete('usb_keys', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> updateUsbKeyLabel(int id, String label) async {
    final db = await database;
    return db.update(
      'usb_keys',
      {'label': label},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ---- Course Schedule ----
  Future<List<Map<String, dynamic>>> getCourseSchedules() async {
    final db = await database;
    return db.query('course_schedule', orderBy: 'weekday, start_time');
  }

  Future<List<Map<String, dynamic>>> getCourseSchedulesByWeekday(
    int weekday,
  ) async {
    final db = await database;
    return db.query(
      'course_schedule',
      where: 'weekday = ?',
      whereArgs: [weekday],
      orderBy: 'start_time',
    );
  }

  Future<int> insertCourseSchedule(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('course_schedule', map);
  }

  Future<int> updateCourseSchedule(int id, Map<String, dynamic> map) async {
    final db = await database;
    return db.update('course_schedule', map, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> deleteCourseSchedule(int id) async {
    final db = await database;
    return db.delete('course_schedule', where: 'id = ?', whereArgs: [id]);
  }

  /// Replace the whole course schedule table with [rows] in one transaction.
  /// Used by the table editor and the "overwrite" import mode.
  Future<void> replaceAllCourseSchedules(
    List<Map<String, dynamic>> rows,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('course_schedule');
      for (final row in rows) {
        await txn.insert('course_schedule', row);
      }
    });
  }

  /// Append multiple course schedules in one transaction.
  Future<void> insertCourseSchedules(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      for (final row in rows) {
        await txn.insert('course_schedule', row);
      }
    });
  }

  // ---- Schedule Adjustment (调休) ----

  Future<List<Map<String, dynamic>>> getScheduleAdjustments() async {
    final db = await database;
    return db.query('schedule_adjustment', orderBy: 'date');
  }

  /// 新增或覆盖某一天的调休设置（date 唯一）。
  Future<void> upsertScheduleAdjustment(Map<String, dynamic> map) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'schedule_adjustment',
        where: 'date = ?',
        whereArgs: [map['date']],
      );
      await txn.insert('schedule_adjustment', map);
    });
  }

  Future<int> deleteScheduleAdjustment(String date) async {
    final db = await database;
    return db.delete(
      'schedule_adjustment',
      where: 'date = ?',
      whereArgs: [date],
    );
  }

  /// 删除 [dateKey]（yyyy-MM-dd）之前（含当天之前）的调休记录，返回删除条数。
  Future<int> deleteScheduleAdjustmentsBefore(String dateKey) async {
    final db = await database;
    return db.delete(
      'schedule_adjustment',
      where: 'date < ?',
      whereArgs: [dateKey],
    );
  }

  // ---- Groups ----
  Future<List<Map<String, dynamic>>> getGroups() async {
    final db = await database;
    return db.query('groups', orderBy: 'id');
  }

  /// 获取默认分组“未分组”的 id；如果不存在则自动创建并返回新 id。
  Future<int> getOrCreateDefaultGroupId() async {
    final db = await database;
    final rows = await db.query(
      'groups',
      columns: ['id'],
      where: 'name = ?',
      whereArgs: ['未分组'],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return rows.first['id'] as int;
    }
    return db.insert('groups', {'name': '未分组'});
  }

  /// 获取下一个递增的学号（作为字符串），如果表中没有学号则返回 '1'。
  Future<String> getNextStudentNumber() async {
    final db = await database;
    // 使用 CAST 将 student_number 转为整数进行比较，忽略非数字的情况。
    final result = await db.rawQuery(
      'SELECT MAX(CAST(student_number AS INTEGER)) as max_num FROM students',
    );
    final maxNum = result.first['max_num'] as int?;
    final nextNum = (maxNum ?? 0) + 1;
    return nextNum.toString();
  }

  Future<int> insertGroup(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('groups', map);
  }

  Future<int> updateGroup(int id, Map<String, dynamic> map) async {
    final db = await database;
    return db.update('groups', map, where: 'id = ?', whereArgs: [id]);
  }

  /// 删除小组：组内学生一并删除（及其评分记录归档）。
  ///
  /// 必须走 [deleteStudents] 的那条路，而不是直接 `DELETE FROM students`：
  /// 后者会把组内学生的评分记录留成孤儿（`target_id` 指向不存在的学生），
  /// 启用同步后这些孤儿会被当作正常数据上传到对端。
  Future<int> deleteGroup(int id) async {
    final db = await database;
    final students = await db.query(
      'students',
      columns: ['id'],
      where: 'group_id = ?',
      whereArgs: [id],
    );
    if (students.isNotEmpty) {
      await deleteStudents(students.map((r) => r['id'] as int).toList());
    }
    return db.delete('groups', where: 'id = ?', whereArgs: [id]);
  }

  // ---- Students ----
  Future<List<Map<String, dynamic>>> getStudents({int? groupId}) async {
    final db = await database;
    if (groupId != null) {
      return db.query(
        'students',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'id',
      );
    }
    return db.query('students', orderBy: 'id');
  }

  Future<List<Map<String, dynamic>>> getStudentsWithGroupName({
    int? groupId,
  }) async {
    final db = await database;
    String query = '''
      SELECT students.*, groups.name as group_name
      FROM students
      LEFT JOIN groups ON students.group_id = groups.id
    ''';
    List<dynamic>? whereArgs;
    if (groupId != null) {
      query += ' WHERE students.group_id = ?';
      whereArgs = [groupId];
    }
    query += ' ORDER BY students.id';
    return db.rawQuery(query, whereArgs);
  }

  Future<int> insertStudent(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('students', map);
  }

  Future<int> updateStudent(int id, Map<String, dynamic> map) async {
    final db = await database;
    return db.update('students', map, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> deleteStudent(int id) async {
    return deleteStudents([id]);
  }

  /// 批量删除学生（一条语句删完，避免逐条往返）。
  ///
  /// **连同他们的评分记录一起处理**：以前这里只删 students 行，留下的
  /// score_records 成了孤儿（`target_id` 指向不存在的学生）。单机时代它只是
  /// 看不见的脏数据，**启用多端同步后会变成一条会被正常上传、被对端正常回放
  /// 的数据**——而回放时外键要从 uid 翻回本地行号，翻不到会落 0，于是两端对
  /// 同一条记录的理解都不一样（一边 target_id=3，一边 target_id=0）。
  ///
  /// 记录不是物理删除，而是先进回收站（score_record_archives，保留 7 天），
  /// 与「删除评分记录」走同一套语义：删错了还能恢复，且学生删掉后
  /// restoreArchivedRecord 会因为目标不存在而拒绝恢复，不会复活孤儿。
  ///
  /// 不打开 `PRAGMA foreign_keys` 来做级联：那会改变既有库**所有**删除路径的
  /// 语义（含 import / 恢复备份），风险远大于收益。
  Future<int> deleteStudents(List<int> ids) async {
    if (ids.isEmpty) return 0;
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(', ');
    int deleted = 0;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'students',
        where: 'id IN ($placeholders)',
        whereArgs: ids,
      );
      if (rows.isNotEmpty) {
        final studentIds = rows.map((r) => r['id'] as int).toList();
        final recordPlaceholders = List.filled(studentIds.length, '?').join(', ');
        final records = await txn.query(
          'score_records',
          where: "target_type = 'student' AND target_id IN ($recordPlaceholders)",
          whereArgs: studentIds,
        );
        if (records.isNotEmpty) {
          await _archiveRecordsInTransaction(
            txn,
            records,
            DateTime.now().toIso8601String(),
          );
        }
      }
      deleted = await txn.delete(
        'students',
        where: 'id IN ($placeholders)',
        whereArgs: ids,
      );
    });
    return deleted;
  }

  /// 在**已有事务内**把若干条评分记录移入回收站（与 [archiveScoreRecords] 同语义）。
  ///
  /// 抽出来是因为级联删除学生时必须在同一个事务里完成「归档记录 + 删学生」，
  /// 否则中途失败会留下「学生没了、记录还在」的中间态。
  Future<void> _archiveRecordsInTransaction(
    Transaction txn,
    List<Map<String, Object?>> records,
    String deletedAt,
  ) async {
    for (final r in records) {
      final id = r['id'] as int;
      // uid 必须在**删除 score_records 之前**取：删除触发器会立刻抹掉
      // 这行在 sync_entity_index 里的映射，之后再按行号翻只会得到 null。
      final recordUid = await _entityUidInTxn(txn, 'score_records', id);
      final targetUid = await _entityUidInTxn(
        txn,
        r['target_type'] == 'group' ? 'groups' : 'students',
        r['target_id'],
      );
      final itemUid = await _entityUidInTxn(
        txn,
        'score_items',
        r['score_item_id'],
      );
      await txn.insert('score_record_archives', {
        'record_id': id,
        'record_uid': recordUid,
        'target_type': r['target_type'],
        'target_id': r['target_id'],
        'target_uid': targetUid,
        'score': r['score'],
        'reason': r['reason'],
        'score_item_id': r['score_item_id'],
        'score_item_uid': itemUid,
        'custom_name': r['custom_name'],
        'create_time': r['create_time'],
        'period': r['period'],
        'is_quick': r['is_quick'] ?? 0,
        'deleted_at': deletedAt,
      });
      await txn.insert('score_record_logs', {
        'record_id': id,
        'record_uid': recordUid,
        'action_type': 'delete',
        'field': null,
        'old_value': null,
        'new_value': null,
        'content': '所属学生已删除，记录移入回收站',
        'log_time': deletedAt,
      });
      await txn.delete('score_records', where: 'id = ?', whereArgs: [id]);
    }
  }

  /// 事务内取某行的 uid（[rowId] 不是整数时返回 null）。
  ///
  /// 事务内**不能**调 DatabaseHelper.instance.xxx：sqflite 的事务独占同一条
  /// 连接，在事务里再发查询会直接死锁。
  static Future<String?> _entityUidInTxn(
    Transaction txn,
    String table,
    Object? rowId,
  ) async {
    if (rowId is! int) return null;
    final rows = await txn.query(
      'sync_entity_index',
      columns: ['entity_uid'],
      where: 'table_name = ? AND local_id = ?',
      whereArgs: [table, rowId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['entity_uid'] as String?;
  }

  // ---- Score Records ----
  /// 查询评分记录（按时间倒序）。
  ///
  /// [startDate] / [endDate] 为 ISO 时间串，用于把「只要今天 / 某段日期」的过滤
  /// 下推到 SQL——仪表盘以前是把整个周期的记录全读进内存再用 Dart 过滤。
  /// [limit] 直接加到 SQL 的 LIMIT 上（例如「最近 5 条」）。
  Future<List<Map<String, dynamic>>> getScoreRecords({
    String? targetType,
    int? targetId,
    int? period,
    String? startDate,
    String? endDate,
    int? limit,
  }) async {
    final db = await database;
    String query = '''
      SELECT score_records.*,
             CASE
               WHEN score_records.target_type = 'group' THEN groups.name
               WHEN score_records.target_type = 'student' THEN students.name
             END as target_name,
             CASE
               WHEN score_records.target_type = 'student' THEN students.student_number
             END as target_student_number,
             CASE
               WHEN score_records.target_type = 'student' THEN students.include_in_group_total
             END as target_include_in_group_total,
             score_items.name as score_item_name
       FROM score_records
       LEFT JOIN groups ON score_records.target_type = 'group' AND score_records.target_id = groups.id
       LEFT JOIN students ON score_records.target_type = 'student' AND score_records.target_id = students.id
       LEFT JOIN score_items ON score_records.score_item_id = score_items.id
     ''';
    List<dynamic> whereArgs = [];
    List<String> conditions = [];

    // 按周期过滤
    if (period != null) {
      conditions.add('score_records.period = ?');
      whereArgs.add(period);
    }

    if (targetType != null) {
      conditions.add('score_records.target_type = ?');
      whereArgs.add(targetType);
      if (targetId != null) {
        conditions.add('score_records.target_id = ?');
        whereArgs.add(targetId);
      }
    }

    // 日期范围：create_time 是固定宽度的 ISO 串，字符串比较即时间比较。
    if (startDate != null) {
      conditions.add('score_records.create_time >= ?');
      whereArgs.add(startDate);
    }
    if (endDate != null) {
      conditions.add('score_records.create_time <= ?');
      whereArgs.add(endDate);
    }

    if (conditions.isNotEmpty) {
      query += ' WHERE ${conditions.join(' AND ')}';
    }

    query += ' ORDER BY score_records.create_time DESC';
    if (limit != null) {
      query += ' LIMIT ${limit.clamp(1, 100000)}';
    }
    return db.rawQuery(query, whereArgs);
  }

  Future<int> insertScoreRecord(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('score_records', map);
  }

  /// 批量插入评分记录（使用事务保证原子性）
  /// 返回成功插入的记录数
  Future<int> batchInsertScoreRecords(
    List<Map<String, dynamic>> records,
  ) async {
    final db = await database;
    int count = 0;
    await db.transaction((txn) async {
      for (final record in records) {
        await txn.insert('score_records', record);
        count++;
      }
    });
    return count;
  }

  Future<int> deleteScoreRecord(int id) async {
    final db = await database;
    return db.delete('score_records', where: 'id = ?', whereArgs: [id]);
  }

  /// 批量删除评分记录（事务保证原子性）
  Future<int> deleteScoreRecords(List<int> ids) async {
    if (ids.isEmpty) return 0;
    final db = await database;
    int count = 0;
    await db.transaction((txn) async {
      for (final id in ids) {
        await txn.delete('score_records', where: 'id = ?', whereArgs: [id]);
        count++;
      }
    });
    return count;
  }

  /// 通用更新 score_records 指定字段（用于补充/修改变动原因时绑定预设项/分值等）
  Future<int> updateScoreRecordFields(
    int id,
    Map<String, dynamic> values,
  ) async {
    if (values.isEmpty) return 0;
    final db = await database;
    return db.update('score_records', values, where: 'id = ?', whereArgs: [id]);
  }

  /// 更新评分记录的变动原因（用于快速评分记录补充原因）
  Future<int> updateScoreRecordReason(int id, String? reason) async {
    final db = await database;
    return db.update(
      'score_records',
      {'reason': reason ?? ''},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ---- Score Record Logs / Archive (回收站与修改历史) ----

  /// 读取单条评分记录（不含连表），用于写库前计算变更历史。
  Future<Map<String, dynamic>?> getScoreRecordRaw(int id) async {
    final db = await database;
    final rows = await db.query(
      'score_records',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入一条修改记录历史。actionType: create/supplement/update/delete。
  ///
  /// [recordUid] 由调用方传入：修改历史引用的是评分记录，**发布时那一刻
  /// 记录可能已经被删掉**（uid 映射被删除触发器抹掉），届时再按 record_id
  /// 去翻只会得到 null。所以 uid 要在写日志的当下就留一份在本行上。
  Future<int> insertScoreRecordLog(
    Map<String, dynamic> map, {
    String? recordUid,
  }) async {
    final db = await database;
    final data = Map<String, dynamic>.from(map);
    if (recordUid != null && recordUid.isNotEmpty) {
      data['record_uid'] = recordUid;
    }
    return db.insert('score_record_logs', data);
  }

  /// 批量写入修改历史（[logs] 每项必须带 record_id）。
  ///
  /// 与 [insertScoreRecordLog] 写进去的行完全一致，只是把「逐条查 uid +
  /// 逐条插入」压成「一次 IN 查 uid + 一次 batch 插入」：批量记 60 人时，
  /// 原来是 120 次跨 isolate 往返，现在是 3 次。
  ///
  /// uid 仍然按 sync_entity_index 现取（理由见 [insertScoreRecordLog] 的注释：
  /// 发布那一刻记录可能已被删除，所以必须在写日志的当下留一份在本行上）。
  Future<int> insertScoreRecordLogs(List<Map<String, dynamic>> logs) async {
    if (logs.isEmpty) return 0;
    final db = await database;
    final ids = [
      for (final log in logs)
        if (log['record_id'] is int) log['record_id'] as int,
    ];
    final uids = <int, String>{};
    if (ids.isNotEmpty) {
      final rows = await db.query(
        'sync_entity_index',
        columns: ['local_id', 'entity_uid'],
        where:
            "table_name = 'score_records' "
            'AND local_id IN (${List.filled(ids.length, '?').join(',')})',
        whereArgs: ids,
      );
      for (final row in rows) {
        final localId = row['local_id'];
        final uid = row['entity_uid'];
        if (localId is int && uid is String) uids[localId] = uid;
      }
    }
    final batch = db.batch();
    for (final log in logs) {
      final data = Map<String, dynamic>.from(log);
      final recordId = data['record_id'];
      final uid = recordId is int ? uids[recordId] : null;
      if (uid != null && uid.isNotEmpty) data['record_uid'] = uid;
      batch.insert('score_record_logs', data);
    }
    final results = await batch.commit();
    return results.length;
  }

  /// 获取某条评分记录的修改历史（按时间倒序，最新在前）。
  Future<List<Map<String, dynamic>>> getScoreRecordLogs(int recordId) async {
    final db = await database;
    return db.query(
      'score_record_logs',
      where: 'record_id = ?',
      whereArgs: [recordId],
      orderBy: 'id DESC',
    );
  }

  /// 批量插入评分记录并返回每条新记录的主键 id（用于写入“新增”历史）。
  ///
  /// **用 Batch 而不是在 transaction 里逐条 insert**：一次记分给全班 60 人
  /// 批量加分时，逐条 insert 要发 60 次跨 isolate 消息（sqflite_common_ffi
  /// 的每条操作都是一次消息往返），表现为「点完批量记分要干等半秒」。
  /// Batch 把整批操作打包成**一次** batch 调用（内部仍在一个事务里，中途
  /// 失败整体回滚），触发器的可见性与逐条写完全一样。
  Future<List<int>> insertScoreRecordsReturningIds(
    List<Map<String, dynamic>> records,
  ) async {
    if (records.isEmpty) return const [];
    final db = await database;
    final batch = db.batch();
    for (final record in records) {
      batch.insert('score_records', record);
    }
    final results = await batch.commit();
    return [
      for (final result in results)
        if (result is int) result else 0,
    ];
  }

  /// 将指定评分记录移入回收站（同时写“删除”历史），并物理移出 score_records。
  /// 返回实际归档的数量。
  Future<int> archiveScoreRecords(List<int> ids, String deletedAt) async {
    if (ids.isEmpty) return 0;
    final db = await database;
    int count = 0;
    await db.transaction((txn) async {
      for (final id in ids) {
        final rows = await txn.query(
          'score_records',
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final r = rows.first;
        // uid 必须在**删除 score_records 之前**取：删除触发器会立刻抹掉
        // 这行在 sync_entity_index 里的映射，之后再按行号翻只会得到 null。
        final recordUid = await _entityUidInTxn(txn, 'score_records', id);
        final targetUid = await _entityUidInTxn(
          txn,
          r['target_type'] == 'group' ? 'groups' : 'students',
          r['target_id'],
        );
        final itemUid = await _entityUidInTxn(
          txn,
          'score_items',
          r['score_item_id'],
        );
        await txn.insert('score_record_archives', {
          'record_id': id,
          'record_uid': recordUid,
          'target_type': r['target_type'],
          'target_id': r['target_id'],
          'target_uid': targetUid,
          'score': r['score'],
          'reason': r['reason'],
          'score_item_id': r['score_item_id'],
          'score_item_uid': itemUid,
          'custom_name': r['custom_name'],
          'create_time': r['create_time'],
          'period': r['period'],
          'is_quick': r['is_quick'] ?? 0,
          'deleted_at': deletedAt,
        });
        await txn.insert('score_record_logs', {
          'record_id': id,
          'record_uid': recordUid,
          'action_type': 'delete',
          'field': null,
          'old_value': null,
          'new_value': null,
          'content': '记录已删除，进入回收站',
          'log_time': deletedAt,
        });
        await txn.delete('score_records', where: 'id = ?', whereArgs: [id]);
        count++;
      }
    });
    return count;
  }

  /// 从回收站恢复指定记录到 score_records（保留原主键，从而延续其修改历史）。
  /// 若其目标学生/小组已被删除则无法恢复，返回 0。
  Future<int> restoreArchivedRecord(int archiveId) async {
    final db = await database;
    int restored = 0;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'score_record_archives',
        where: 'id = ?',
        whereArgs: [archiveId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final a = rows.first;
      final targetType = a['target_type'] as String;
      final targetId = a['target_id'] as int;

      // 校验目标对象是否仍存在，避免恢复成“未知”对象
      bool targetExists;
      if (targetType == 'student') {
        targetExists = (await txn.query(
          'students',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [targetId],
          limit: 1,
        )).isNotEmpty;
      } else if (targetType == 'group') {
        targetExists = (await txn.query(
          'groups',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [targetId],
          limit: 1,
        )).isNotEmpty;
      } else {
        targetExists = true;
      }
      if (!targetExists) return;

      // 恢复时要把**原来的 uid 重新绑回这一行**，而不是让触发器另发一个新身份。
      //
      // 否则这条记录在两端会变成两个人：对端按旧 uid 删掉了自己那份，
      // 本机恢复出来的却是新 uid，两边的「同一条记录」从此对不上；
      // 而修改历史里留的 record_uid 还指着旧 uid，成了悬空引用。
      //
      // 触发器是 AFTER INSERT + WHERE NOT EXISTS，所以**必须先登记再插行**：
      // 先登记后，触发器会发现身份已存在、不会再造新的。
      final recordUid = a['record_uid'];
      if (recordUid is String && recordUid.isNotEmpty) {
        final taken = await txn.query(
          'sync_entity_index',
          columns: ['local_id'],
          where: 'table_name = ? AND entity_uid = ?',
          whereArgs: ['score_records', recordUid],
          limit: 1,
        );
        // 已被别的行占用（极罕见：同一条记录被恢复过两次）就不再抢，
        // 交给触发器发新身份——宁可身份变新，也不能覆盖别人的绑定。
        if (taken.isEmpty) {
          await txn.insert('sync_entity_index', {
            'table_name': 'score_records',
            'entity_uid': recordUid,
            'local_id': a['record_id'],
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }

      await txn.insert('score_records', {
        'id': a['record_id'],
        'target_type': targetType,
        'target_id': targetId,
        'score': a['score'],
        'reason': a['reason'],
        'score_item_id': a['score_item_id'],
        'custom_name': a['custom_name'],
        'create_time': a['create_time'],
        'period': a['period'],
        'is_quick': a['is_quick'] ?? 0,
      });
      await txn.delete(
        'score_record_archives',
        where: 'id = ?',
        whereArgs: [archiveId],
      );
      restored = 1;
    });
    return restored;
  }

  /// 永久删除回收站记录（同时清除其修改历史）。返回删除的数量。
  Future<int> permanentlyDeleteArchivedRecords(List<int> archiveIds) async {
    if (archiveIds.isEmpty) return 0;
    final db = await database;
    int count = 0;
    await db.transaction((txn) async {
      for (final archiveId in archiveIds) {
        final rows = await txn.query(
          'score_record_archives',
          columns: ['record_id'],
          where: 'id = ?',
          whereArgs: [archiveId],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final recordId = rows.first['record_id'] as int;
        await txn.delete(
          'score_record_logs',
          where: 'record_id = ?',
          whereArgs: [recordId],
        );
        await txn.delete(
          'score_record_archives',
          where: 'id = ?',
          whereArgs: [archiveId],
        );
        count++;
      }
    });
    return count;
  }

  /// 清理回收站中超过保留期（默认 7 天）的记录，同时清除其修改历史。
  Future<int> purgeExpiredArchives({
    required DateTime now,
    required Duration retention,
  }) async {
    final db = await database;
    final cutoff = now.subtract(retention).toIso8601String();
    final rows = await db.query(
      'score_record_archives',
      columns: ['id', 'record_id'],
      where: 'deleted_at < ?',
      whereArgs: [cutoff],
    );
    if (rows.isEmpty) return 0;
    final archiveIds = rows.map((r) => r['id'] as int).toList();
    final recordIds = rows.map((r) => r['record_id'] as int).toList();
    int count = 0;
    await db.transaction((txn) async {
      for (final recordId in recordIds) {
        await txn.delete(
          'score_record_logs',
          where: 'record_id = ?',
          whereArgs: [recordId],
        );
      }
      for (final archiveId in archiveIds) {
        await txn.delete(
          'score_record_archives',
          where: 'id = ?',
          whereArgs: [archiveId],
        );
        count++;
      }
    });
    return count;
  }

  /// 读取回收站记录（含被删除记录的目标名/学号/评分项名）。
  Future<List<Map<String, dynamic>>> getArchivedRecords() async {
    final db = await database;
    return db.rawQuery('''
      SELECT a.*,
             CASE
               WHEN a.target_type = 'group' THEN g.name
               WHEN a.target_type = 'student' THEN s.name
             END as target_name,
             CASE
               WHEN a.target_type = 'student' THEN s.student_number
             END as target_student_number,
             CASE
               WHEN a.target_type = 'student' THEN s.include_in_group_total
             END as target_include_in_group_total,
             si.name as score_item_name
      FROM score_record_archives a
      LEFT JOIN groups g ON a.target_type = 'group' AND a.target_id = g.id
      LEFT JOIN students s ON a.target_type = 'student' AND a.target_id = s.id
      LEFT JOIN score_items si ON a.score_item_id = si.id
      ORDER BY a.deleted_at DESC
    ''');
  }

  // ---- Score Items ----
  Future<List<Map<String, dynamic>>> getScoreItems() async {
    final db = await database;
    return db.query('score_items', orderBy: 'id');
  }

  Future<int> insertScoreItem(Map<String, dynamic> map) async {
    final db = await database;
    return db.insert('score_items', map);
  }

  Future<int> updateScoreItem(int id, Map<String, dynamic> map) async {
    final db = await database;
    return db.update('score_items', map, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> deleteScoreItem(int id) async {
    final db = await database;
    return db.delete('score_items', where: 'id = ?', whereArgs: [id]);
  }

  // ---- Advanced Queries ----
  /// 排除"不参与小组总分"（students.include_in_group_total = 0）的学生评分记录。
  /// 仅用于小组维度的「汇总统计」（扇形图分布、总加分/扣分、日均等）；
  /// 「评分变动记录」列表始终完整展示这些学生的记录，不做排除。
  /// 记录目标为小组类型、或目标学生已不存在时不受影响。
  static const String _excludeNotInGroupTotalFilter =
      "(score_records.target_type <> 'student' OR score_records.target_id IN "
      "(SELECT id FROM students WHERE include_in_group_total = 1))";

  /// 查询评分记录明细（用于「评分变动记录」列表）。
  /// 不做"不参与小组总分"过滤：这些学生的记录也要展示，只是不计入
  /// 小组总分、扇形图等统计数据（见 [getScoreDistributionByItem] 等）。
  Future<List<Map<String, dynamic>>> getScoreRecordsAdvanced({
    String? targetType,
    int? targetId,
    String? startDate,
    String? endDate,
    int? period,
  }) async {
    final db = await database;
    String query;
    List<dynamic> whereArgs = [];
    List<String> conditions = [];

    // 当查询小组数据且指定了具体小组时，通过 students 表关联获取小组成员的评分记录
    if (targetType == 'group' && targetId != null) {
      query = '''
        SELECT score_records.*,
               CASE
                 WHEN score_records.target_type = 'group' THEN groups.name
                 WHEN score_records.target_type = 'student' THEN students.name
               END as target_name,
               CASE
                 WHEN score_records.target_type = 'student' THEN students.student_number
               END as target_student_number,
               CASE
                 WHEN score_records.target_type = 'student' THEN students.include_in_group_total
               END as target_include_in_group_total,
               score_items.name as score_item_name
        FROM score_records
        LEFT JOIN groups ON score_records.target_type = 'group' AND score_records.target_id = groups.id
        LEFT JOIN students ON score_records.target_type = 'student' AND score_records.target_id = students.id
        LEFT JOIN score_items ON score_records.score_item_id = score_items.id
        WHERE score_records.target_type = 'student' AND students.id IN (
          SELECT id FROM students WHERE group_id = ?
        )
      ''';
      whereArgs = [targetId];
      // 周期条件追加到 WHERE 子句后面
      if (period != null) {
        query += ' AND score_records.period = ?';
        whereArgs.add(period);
      }
    } else {
      query = '''
        SELECT score_records.*,
               CASE
                 WHEN score_records.target_type = 'group' THEN groups.name
                 WHEN score_records.target_type = 'student' THEN students.name
               END as target_name,
               CASE
                 WHEN score_records.target_type = 'student' THEN students.student_number
               END as target_student_number,
               CASE
                 WHEN score_records.target_type = 'student' THEN students.include_in_group_total
               END as target_include_in_group_total,
               score_items.name as score_item_name
        FROM score_records
        LEFT JOIN groups ON score_records.target_type = 'group' AND score_records.target_id = groups.id
        LEFT JOIN students ON score_records.target_type = 'student' AND score_records.target_id = students.id
        LEFT JOIN score_items ON score_records.score_item_id = score_items.id
      ''';
      // 按周期过滤
      if (period != null) {
        conditions.add('score_records.period = ?');
        whereArgs.add(period);
      }
      // 当 targetType = 'group' 但 targetId = null（选择"全部小组"）时，不添加 target_type 过滤
      // 因为用户的评分记录都是 target_type = 'student'
      if (targetType != null && targetType != 'group') {
        conditions.add('score_records.target_type = ?');
        whereArgs.add(targetType);
        if (targetId != null) {
          conditions.add('score_records.target_id = ?');
          whereArgs.add(targetId);
        }
      }
    }
    if (startDate != null) {
      conditions.add('score_records.create_time >= ?');
      whereArgs.add(startDate);
    }
    if (endDate != null) {
      conditions.add('score_records.create_time <= ?');
      whereArgs.add(endDate);
    }

    if (conditions.isNotEmpty) {
      query += ' WHERE ${conditions.join(' AND ')}';
    }
    query += ' ORDER BY score_records.create_time DESC';
    return db.rawQuery(query, whereArgs);
  }

  /// Get score distribution by score_item for pie chart
  Future<List<Map<String, dynamic>>> getScoreDistributionByItem({
    String? targetType,
    int? targetId,
    String? startDate,
    String? endDate,
    int? period,
    bool excludeNotInGroupTotal = false,
  }) async {
    final db = await database;
    List<dynamic> whereArgs = [];
    List<String> conditions = [];

    // 当查询小组数据时，通过 students 表关联获取小组成员的评分记录
    if (targetType == 'group' && targetId != null) {
      var query = '''
        SELECT
          COALESCE(score_items.name, score_records.custom_name, '未分类') as item_name,
          SUM(score_records.score) as total_score,
          COUNT(*) as count
        FROM score_records
        LEFT JOIN score_items ON score_records.score_item_id = score_items.id
        WHERE score_records.target_type = 'student' AND score_records.target_id IN (
          SELECT id FROM students WHERE group_id = ?
        )
      ''';
      whereArgs = [targetId];
      // 周期过滤
      if (period != null) {
        query += ' AND score_records.period = ?';
        whereArgs.add(period);
      }
      // 小组维度统计时排除"不参与小组总分"的学生记录
      if (excludeNotInGroupTotal) {
        conditions.add(_excludeNotInGroupTotalFilter);
      }
      if (startDate != null) {
        conditions.add('score_records.create_time >= ?');
        whereArgs.add(startDate);
      }
      if (endDate != null) {
        conditions.add('score_records.create_time <= ?');
        whereArgs.add(endDate);
      }
      if (conditions.isNotEmpty) {
        query += ' AND ${conditions.join(' AND ')}';
      }
      query += ' GROUP BY item_name ORDER BY total_score DESC';
      return db.rawQuery(query, whereArgs);
    } else {
      String query = '''
        SELECT
          COALESCE(score_items.name, score_records.custom_name, '未分类') as item_name,
          SUM(score_records.score) as total_score,
          COUNT(*) as count
        FROM score_records
        LEFT JOIN score_items ON score_records.score_item_id = score_items.id
      ''';
      // 周期过滤
      if (period != null) {
        conditions.add('score_records.period = ?');
        whereArgs.add(period);
      }
      // 当 targetType = 'group' 但 targetId = null（选择"全部小组"）时，不添加 target_type 过滤
      // 因为用户的评分记录都是 target_type = 'student'
      if (targetType != null && targetType != 'group') {
        conditions.add('score_records.target_type = ?');
        whereArgs.add(targetType);
        if (targetId != null) {
          conditions.add('score_records.target_id = ?');
          whereArgs.add(targetId);
        }
      }
      // 小组维度统计时排除"不参与小组总分"的学生记录
      if (excludeNotInGroupTotal) {
        conditions.add(_excludeNotInGroupTotalFilter);
      }
      if (startDate != null) {
        conditions.add('score_records.create_time >= ?');
        whereArgs.add(startDate);
      }
      if (endDate != null) {
        conditions.add('score_records.create_time <= ?');
        whereArgs.add(endDate);
      }
      if (conditions.isNotEmpty) {
        query += ' WHERE ${conditions.join(' AND ')}';
      }
      query += ' GROUP BY item_name ORDER BY total_score DESC';
      return db.rawQuery(query, whereArgs);
    }
  }

  /// Get average daily positive/negative scores
  Future<Map<String, dynamic>> getAverageDailyScores({
    String? targetType,
    int? targetId,
    int? period,
    bool excludeNotInGroupTotal = false,
  }) async {
    final db = await database;

    // 当查询小组数据时，通过 students 表关联获取小组成员的评分记录
    if (targetType == 'group' && targetId != null) {
      String query = '''
        SELECT
          COALESCE(SUM(CASE WHEN score > 0 THEN score ELSE 0 END), 0) as total_positive,
          COALESCE(SUM(CASE WHEN score < 0 THEN score ELSE 0 END), 0) as total_negative,
          COUNT(DISTINCT DATE(create_time)) as scored_days
        FROM score_records
        WHERE score_records.target_type = 'student' AND score_records.target_id IN (
          SELECT id FROM students WHERE group_id = ?
        )
      ''';
      List<dynamic> whereArgs = [targetId];
      // 周期过滤
      if (period != null) {
        query += ' AND score_records.period = ?';
        whereArgs.add(period);
      }
      // 小组维度统计时排除"不参与小组总分"的学生记录
      if (excludeNotInGroupTotal) {
        query += ' AND $_excludeNotInGroupTotalFilter';
      }
      final result = await db.rawQuery(query, whereArgs);

      if (result.isNotEmpty) {
        final r = result.first;
        final totalPositive = (r['total_positive'] as num?)?.toDouble() ?? 0.0;
        final totalNegative = (r['total_negative'] as num?)?.toDouble() ?? 0.0;
        final days = (r['scored_days'] as int?) ?? 0;
        return {
          'total_positive': totalPositive,
          'total_negative': totalNegative,
          'avg_positive': days > 0 ? totalPositive / days : 0.0,
          'avg_negative': days > 0 ? totalNegative / days : 0.0,
          'scored_days': days,
        };
      }
      return {
        'total_positive': 0.0,
        'total_negative': 0.0,
        'avg_positive': 0.0,
        'avg_negative': 0.0,
        'scored_days': 0,
      };
    }

    List<dynamic> whereArgs = [];
    List<String> conditions = [];
    // 周期过滤
    if (period != null) {
      conditions.add('score_records.period = ?');
      whereArgs.add(period);
    }
    // 当 targetType = 'group' 但 targetId = null（选择"全部小组"）时，不添加 target_type 过滤
    // 因为用户的评分记录都是 target_type = 'student'
    if (targetType != null && targetType != 'group') {
      conditions.add('score_records.target_type = ?');
      whereArgs.add(targetType);
      if (targetId != null) {
        conditions.add('score_records.target_id = ?');
        whereArgs.add(targetId);
      }
    }
    // 小组维度统计时排除"不参与小组总分"的学生记录
    if (excludeNotInGroupTotal) {
      conditions.add(_excludeNotInGroupTotalFilter);
    }
    final whereClause = conditions.isNotEmpty
        ? 'WHERE ${conditions.join(' AND ')}'
        : '';

    final result = await db.rawQuery('''
      SELECT
        COALESCE(SUM(CASE WHEN score > 0 THEN score ELSE 0 END), 0) as total_positive,
        COALESCE(SUM(CASE WHEN score < 0 THEN score ELSE 0 END), 0) as total_negative,
        COUNT(DISTINCT DATE(create_time)) as scored_days
      FROM score_records
      $whereClause
    ''', whereArgs);

    if (result.isNotEmpty) {
      final r = result.first;
      final totalPositive = (r['total_positive'] as num?)?.toDouble() ?? 0.0;
      final totalNegative = (r['total_negative'] as num?)?.toDouble() ?? 0.0;
      final days = (r['scored_days'] as int?) ?? 0;
      return {
        'total_positive': totalPositive,
        'total_negative': totalNegative,
        'avg_positive': days > 0 ? totalPositive / days : 0.0,
        'avg_negative': days > 0 ? totalNegative / days : 0.0,
        'scored_days': days,
      };
    }
    return {
      'total_positive': 0.0,
      'total_negative': 0.0,
      'avg_positive': 0.0,
      'avg_negative': 0.0,
      'scored_days': 0,
    };
  }

  // ---- Statistics ----
  /// 获取指定周期范围内的小组总分。
  ///
  /// member_count 为该组全部成员数（含不参与小组总分统计的学生，供展示）；
  /// total_score 默认只累计参与统计的成员。调用方显式传
  /// [countExcludedStudents] = true 时（高级查询里的小组查询开关），
  /// 把「不参与小组量化评分」（students.include_in_group_total = 0）的学生
  /// 也按普通成员计入总分与人均分母，结果与「全部学生」一致。
  Future<List<Map<String, dynamic>>> getGroupTotalScoresByPeriodRange({
    int? startPeriod,
    int? endPeriod,
    bool countExcludedStudents = false,
  }) async {
    if (startPeriod == null || endPeriod == null) {
      // 回退到当前周期查询
      return getGroupTotalScores(countExcludedStudents: countExcludedStudents);
    }
    final db = await database;
    final config = await _getScoreConfig();
    final groupExpr = _groupTotalExpr(config: config);
    // 参与统计的判据：默认只要 include_in_group_total = 1；打开开关后等价于
    // 「全部学生」，写成 1 = 1 让两条分支的 SQL 完全同构（只换一个条件串）。
    final scoringCond = countExcludedStudents
        ? '1 = 1'
        : 's.include_in_group_total = 1';
    final query =
        '''
      SELECT groups.id, groups.name,
             $groupExpr as total_score,
             COALESCE(m.member_count, 0) as member_count
      FROM groups
      LEFT JOIN (
        SELECT s.group_id,
               COUNT(DISTINCT s.id) as member_count,
               COUNT(DISTINCT CASE WHEN $scoringCond THEN s.id END)
                 as scoring_member_count,
               COALESCE(SUM(CASE WHEN $scoringCond THEN sr.score ELSE 0 END), 0)
                 as score_sum
        FROM students s
        LEFT JOIN score_records sr
          ON sr.target_type = 'student' AND sr.target_id = s.id
             AND sr.period >= $startPeriod AND sr.period <= $endPeriod
        GROUP BY s.group_id
      ) m ON m.group_id = groups.id
      GROUP BY groups.id ORDER BY total_score DESC
    ''';
    return db.rawQuery(query);
  }

  /// 获取指定周期范围内的学生总分
  Future<List<Map<String, dynamic>>> getStudentTotalScoresByPeriodRange({
    int? startPeriod,
    int? endPeriod,
    int? groupId,
  }) async {
    if (startPeriod == null || endPeriod == null) {
      // 回退到当前周期查询
      return getStudentTotalScores(groupId: groupId);
    }
    final db = await database;
    final config = await _getScoreConfig();
    String query =
        '''
      SELECT students.id, students.name, students.student_number, students.group_id, groups.name as group_name,
             COALESCE(SUM(score_records.score), 0) + ${config.studentInitial} as total_score
      FROM students
      LEFT JOIN groups ON students.group_id = groups.id
      LEFT JOIN score_records ON score_records.target_type = 'student' AND score_records.target_id = students.id
        AND score_records.period >= ? AND score_records.period <= ?
    ''';
    List<dynamic> whereArgs = [startPeriod, endPeriod];
    List<String> conditions = [];
    if (groupId != null) {
      conditions.add('students.group_id = ?');
      whereArgs.add(groupId);
    }
    if (conditions.isNotEmpty) {
      query += ' WHERE ${conditions.join(' AND ')}';
    }
    query += ' GROUP BY students.id ORDER BY total_score DESC';
    return db.rawQuery(query, whereArgs);
  }

  /// 获取指定周期范围内评分的时间范围（首次评分时间和末次评分时间）
  Future<Map<String, String?>?> getScoreTimeRangeByPeriod({
    int? startPeriod,
    int? endPeriod,
  }) async {
    if (startPeriod == null || endPeriod == null) {
      return null;
    }
    final db = await database;
    final result = await db.rawQuery(
      '''
      SELECT MIN(create_time) as first_score, MAX(create_time) as last_score
      FROM score_records
      WHERE period >= ? AND period <= ?
      LIMIT 1
      ''',
      [startPeriod, endPeriod],
    );
    if (result.isNotEmpty) {
      final r = result.first;
      final firstScore = r['first_score'] as String?;
      final lastScore = r['last_score'] as String?;
      return {'first_score': firstScore, 'last_score': lastScore};
    }
    return null;
  }

  /// 获取（当前周期或指定周期的）小组总分。
  ///
  /// member_count 为该组全部成员数（含不参与小组总分统计的学生，供展示）；
  /// total_score 默认只累计参与统计的成员；[countExcludedStudents] 为 true 时
  /// 把不参与小组量化评分的学生也计入（语义与周期范围查询一致）。
  Future<List<Map<String, dynamic>>> getGroupTotalScores({
    int? period,
    bool countExcludedStudents = false,
  }) async {
    final db = await database;
    final config = await _getScoreConfig();
    final periodOn = period != null ? 'AND sr.period = $period' : '';
    // 根据计算方式生成小组总分表达式
    final groupExpr = _groupTotalExpr(config: config);
    final scoringCond = countExcludedStudents
        ? '1 = 1'
        : 's.include_in_group_total = 1';
    final query =
        '''
      SELECT groups.id, groups.name,
             $groupExpr as total_score,
             COALESCE(m.member_count, 0) as member_count
      FROM groups
      LEFT JOIN (
        SELECT s.group_id,
               COUNT(DISTINCT s.id) as member_count,
               COUNT(DISTINCT CASE WHEN $scoringCond THEN s.id END)
                 as scoring_member_count,
               COALESCE(SUM(CASE WHEN $scoringCond THEN sr.score ELSE 0 END), 0)
                 as score_sum
        FROM students s
        LEFT JOIN score_records sr
          ON sr.target_type = 'student' AND sr.target_id = s.id $periodOn
        GROUP BY s.group_id
      ) m ON m.group_id = groups.id
      GROUP BY groups.id ORDER BY total_score DESC
    ''';
    return db.rawQuery(query);
  }

  Future<List<Map<String, dynamic>>> getStudentTotalScores({
    int? groupId,
    int? period,
  }) async {
    final db = await database;
    final config = await _getScoreConfig();
    String query =
        '''
      SELECT students.id, students.name, students.student_number, students.group_id, groups.name as group_name,
             COALESCE(SUM(score_records.score), 0) + ${config.studentInitial} as total_score
      FROM students
      LEFT JOIN groups ON students.group_id = groups.id
      LEFT JOIN score_records ON score_records.target_type = 'student' AND score_records.target_id = students.id
    ''';
    List<dynamic> whereArgs = [];
    List<String> conditions = [];

    // period 条件必须放在 LEFT JOIN ON 子句中，而非 WHERE 子句，
    // 否则会过滤掉没有当前周期评分记录的学生（LEFT JOIN 降级为 INNER JOIN）。
    if (period != null) {
      query = query.replaceFirst(
        'LEFT JOIN score_records ON score_records.target_type = \'student\' AND score_records.target_id = students.id',
        'LEFT JOIN score_records ON score_records.target_type = \'student\' AND score_records.target_id = students.id AND score_records.period = ?',
      );
      whereArgs.add(period);
    }

    if (groupId != null) {
      conditions.add('students.group_id = ?');
      whereArgs.add(groupId);
    }

    if (conditions.isNotEmpty) {
      query += ' WHERE ${conditions.join(' AND ')}';
    }
    query += ' GROUP BY students.id ORDER BY total_score DESC';
    return db.rawQuery(query, whereArgs);
  }
}
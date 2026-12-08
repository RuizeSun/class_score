// 升级路径实测（发 1.7.2 的准入项）
//
// 目标：确认「旧版库 → v13」这一步**不丢数据、不改数据、不留半成品**。
// 手段：拿**真实旧版库副本**（不是构造出来的玩具库）当本机库，走真实打开
// 流程（DatabaseHelper._initDatabase → onUpgrade），再逐行比对。
//
// 覆盖验收口径：
//   ① 8 张业务表 + sync_entity_index / sync_meta / sync_conflict /
//      app_settings / sqlite_sequence 逐行比对，一行不变
//   ② integrity_check ok
//   ③ 迁移只加列不补值（补值会触发 sync_au，云端会凭空多出上千条 update）
//   ④ 重复执行迁移幂等
//   ⑤ 迁移中途失败能完整回滚、库保持旧版原样（不换库、不删库、不留半截列）
//   ⑥ 升级后照常能记账
//
// 样本库（真实生产数据，**只用副本，绝不动原件**）：
//   v11：2026-12-04 云端快照（教室一体机：49 学生 / 1408 记录 / 1366 修改历史）
//   v10：2026-11-25 教室一体机本地备份（1.6.x 用户形态，空库）
//   v10'：由真实 v11 快照反推的 v10 形态（去掉 v11 新增的同步表与触发器），
//         业务数据原样保留，用来复现「1.6.x 用户带真实数据升上来」这条路径。
// 本机没有这些样本时整组跳过（可用环境变量换路径）。
import 'dart:convert';
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 参与同步的 8 张业务表（与 DatabaseHelper.syncTables 一致）。
const _businessTables = <String>[
  'groups',
  'students',
  'score_items',
  'score_records',
  'score_record_logs',
  'score_record_archives',
  'course_schedule',
  'schedule_adjustment',
];

/// 除业务表外还必须逐行一致的表（同步身份/指针/冲突/设置/自增序列）。
const _extraTables = <String>[
  'sync_entity_index',
  'sync_meta',
  'sync_conflict',
  'app_settings',
  'sqlite_sequence',
];

/// v11 步骤新建的表（v10 库里没有，升级时应被补齐）。
const _syncTables = <String>[
  'sync_meta',
  'sync_entity_index',
  'sync_change_log',
  'sync_conflict',
];

const _v11Default =
    r'D:\Code\class_score-sync-backup\2026-12-04\class_score-sync\class_score\snapshots\2a652e9c--mx8huj3i46befh.db';
const _v10Default =
    r'D:\Code\class_score\build\windows\x64\runner\Debug\backups\backup_2026-11-25T00-08-56-406611.db';

/// 优先用环境变量指定的样本，其次用本机默认路径；都没有就返回 null（跳过）。
String? _pickSample(String envKey, String fallback) {
  final candidates = <String>[
    if ((Platform.environment[envKey] ?? '').isNotEmpty)
      Platform.environment[envKey]!,
    fallback,
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  return null;
}

final _v11Sample = _pickSample('CLASS_SCORE_V11_DB', _v11Default);
final _v10Sample = _pickSample('CLASS_SCORE_V10_DB', _v10Default);

String _cell(Object? value) {
  if (value == null) return '\u0001null';
  if (value is List<int>) return 'blob:\u0001${base64Encode(value)}';
  return '$value';
}

Future<List<String>> _tableNames(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='table' "
    "AND name NOT LIKE 'sqlite_stat%' ORDER BY name",
  );
  return rows.map((r) => r['name'] as String).toList();
}

Future<Map<String, Object?>> _columns(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info("$table")');
  return {for (final r in rows) r['name'] as String: r['type']};
}

/// 把整张表读成**可比较的行字符串列表**（排序后逐行比对）。
Future<List<String>> _rows(
  Database db,
  String table, {
  Set<String>? only,
}) async {
  final rows = await db.rawQuery('SELECT * FROM "$table"');
  final out = <String>[];
  for (final row in rows) {
    final keys = row.keys.toList()..sort();
    final parts = <String>[];
    for (final k in keys) {
      if (only != null && !only.contains(k)) continue;
      parts.add('$k=${_cell(row[k])}');
    }
    out.add(parts.join('\u0001'));
  }
  out.sort();
  return out;
}

/// 升级前某张表的「原样」：列定义 + 全部行。
class _TableSnapshot {
  _TableSnapshot(this.columns, this.rows);
  final Map<String, Object?> columns;
  final List<String> rows;
}

/// 一次性把库里所有表读成快照（升级前基准）。
Future<Map<String, _TableSnapshot>> _snapshotOf(
  Database db,
  List<String> tables,
) async {
  final out = <String, _TableSnapshot>{};
  for (final t in tables) {
    out[t] = _TableSnapshot(await _columns(db, t), await _rows(db, t));
  }
  return out;
}

/// 逐表逐行比对：既有表一行都不能变、列只能增不能减。
Future<void> _expectUnchanged(
  Map<String, _TableSnapshot> before,
  Database after,
) async {
  for (final entry in before.entries) {
    final t = entry.key;
    final snap = entry.value;
    final afterCols = await _columns(after, t);
    final afterRows = await _rows(after, t, only: snap.columns.keys.toSet());
    expect(afterRows.length, snap.rows.length, reason: '表 $t 行数变了');
    for (var i = 0; i < afterRows.length; i++) {
      if (afterRows[i] != snap.rows[i]) {
        fail('表 $t 内容变了：\n  旧: ${snap.rows[i]}\n  新: ${afterRows[i]}');
      }
    }
    final removed = snap.columns.keys.toSet().difference(
      afterCols.keys.toSet(),
    );
    expect(removed, isEmpty, reason: '表 $t 丢了列 $removed');
    final added = afterCols.keys.toSet().difference(snap.columns.keys.toSet());
    if (added.isNotEmpty) {
      // ignore: avoid_print
      print('[升级实测] 表 $t 新增列: $added');
    }
  }
}

/// 当前库版本（与 DatabaseHelper 的 openDatabase version 保持一致）。
const int _targetVersion = 13;

/// 库里的索引名集合。
Future<Set<String>> _indexNames(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_%'",
  );
  return rows.map((r) => r['name'] as String).toSet();
}

/// v13 新增的两条索引（缺任意一条 = 迁移「成功」了性能没生效）。
const _v13Indexes = <String>[
  'idx_score_records_target',
  'idx_score_records_period_time',
];

String _digest(List<String> rows) =>
    sha256.convert(utf8.encode(rows.join('\u0002'))).toString();

Future<int> _userVersion(Database db) async =>
    (await db.rawQuery('PRAGMA user_version')).first.values.first as int;

/// 由真实 v11 快照反推一份 **v10 形态** 的库：去掉 v11 新增的同步表与触发器，
/// 并把 user_version 置 10。业务数据（学生/记录/修改历史/课表）原样保留，
/// 于是既用真实数据，又能真实复现「1.6.x 用户升上来」这条路径。
Future<File> _makeV10Fixture(String v11Path, Directory dir) async {
  final dst = File(p.join(dir.path, 'v10-fixture.db'));
  await File(v11Path).copy(dst.path);
  final db = await databaseFactoryFfi.openDatabase(dst.path);
  final triggers = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='trigger'",
  );
  for (final t in triggers) {
    await db.execute('DROP TRIGGER IF EXISTS "${t['name']}"');
  }
  for (final t in _syncTables) {
    await db.execute('DROP TABLE IF EXISTS "$t"');
  }
  await db.execute('PRAGMA user_version = 10');
  await db.close();
  return dst;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;
  late Directory dataDir;
  late String dbPath;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_upgrade_');
    dataDir = Directory(p.join(root.path, 'data'));
    await dataDir.create(recursive: true);
    dbPath = p.join(dataDir.path, 'score.db');
    DatabaseHelper.dbDirOverride = dataDir.path;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  group('真实 v11 库升级到 v13', () {
    test('既有数据逐行不变、integrity ok、只加列不补值、迁移幂等、照常能记账', () async {
      await File(_v11Sample!).copy(dbPath);

      // 升级前基准：raw 打开副本（**不带 version** → 绝不触发迁移）。
      final before = await databaseFactoryFfi.openDatabase(dbPath);
      final beforeTables = await _tableNames(before);
      expect(await _userVersion(before), 11, reason: '样本库必须是 v11');
      expect(beforeTables, containsAll(_businessTables));
      for (final t in _extraTables) {
        expect(beforeTables, contains(t), reason: '样本库必须含 $t');
      }
      final beforeSnap = await _snapshotOf(before, beforeTables);
      expect(beforeSnap['students']!.rows.length, greaterThan(0));
      expect(beforeSnap['score_records']!.rows.length, greaterThan(0));
      await before.close();

      // 走**真实打开流程**（触发 onUpgrade 11→12）。
      final db = await DatabaseHelper.instance.database;

      // ② 完整性 + 版本
      expect(await _userVersion(db), _targetVersion);
      final integrity = (await db.rawQuery(
        'PRAGMA integrity_check',
      )).first.values.first;
      expect('$integrity'.toLowerCase(), 'ok');

      // ① 逐表逐行：既有列一行不变；列只增不减
      await _expectUnchanged(beforeSnap, db);
      for (final t in _businessTables) {
        expect(
          (await _rows(db, t)).length,
          greaterThan(0),
          reason: '业务表 $t 不应为空',
        );
      }

      // v13：两条业务索引必须在（建索引失败会抛错回滚，走到这里说明成了）
      expect(await _indexNames(db), containsAll(_v13Indexes));

      // ③ 迁移只加列不补值：补值会触发 sync_au，云端凭空多出上千条 update
      final logFilled = await db.rawQuery(
        'SELECT COUNT(*) c FROM score_record_logs WHERE record_uid IS NOT NULL',
      );
      expect(logFilled.first['c'], 0, reason: '迁移不该给既有行补值');
      final archFilled = await db.rawQuery(
        'SELECT COUNT(*) c FROM score_record_archives '
        'WHERE record_uid IS NOT NULL OR target_uid IS NOT NULL '
        'OR score_item_uid IS NOT NULL',
      );
      expect(archFilled.first['c'], 0, reason: '迁移不该给既有行补值');
      expect(
        await SyncRepository.instance.pendingCount(),
        0,
        reason: '升级本身不是一次编辑，不该产生待发布变更',
      );

      // ④ 幂等：再跑一次迁移，数据与结构都不动
      final digestAfterMigration = <String, String>{
        for (final t in beforeTables) t: _digest(await _rows(db, t)),
      };
      await DatabaseHelper.instance.debugRunV12Migration();
      await DatabaseHelper.instance.debugRunV13Migration();
      for (final t in beforeTables) {
        expect(
          _digest(await _rows(db, t)),
          digestAfterMigration[t],
          reason: '重复迁移后表 $t 变了',
        );
      }

      // ⑥ 升级后照常能记账
      final gid =
          (await db.rawQuery(
                'SELECT id FROM groups ORDER BY id LIMIT 1',
              )).first['id']
              as int;
      await DatabaseHelper.instance.insertStudent({
        'name': '升级后新增',
        'student_number': 'upg-172',
        'group_id': gid,
        'include_in_group_total': 1,
      });
      final created = await db.rawQuery(
        "SELECT COUNT(*) c FROM students WHERE student_number='upg-172'",
      );
      expect(created.first['c'], 1);
      expect(
        await SyncRepository.instance.pendingCount(),
        1,
        reason: '升级后新增必须能被同步捕获',
      );
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);
  });

  group('v10 形态升级到 v13（1.6.x 用户）', () {
    test('真实数据反推的 v10 形态：既有表逐行不变、同步表补齐、能记账', () async {
      final fixture = await _makeV10Fixture(_v11Sample!, root);
      await fixture.copy(dbPath);

      final before = await databaseFactoryFfi.openDatabase(dbPath);
      final beforeTables = await _tableNames(before);
      expect(await _userVersion(before), 10, reason: '反推样本必须是 v10');
      expect(beforeTables, containsAll(_businessTables));
      for (final t in _syncTables) {
        expect(beforeTables, isNot(contains(t)), reason: 'v10 不该有 $t');
      }
      final beforeSnap = await _snapshotOf(before, beforeTables);
      expect(beforeSnap['score_records']!.rows.length, greaterThan(1000));
      await before.close();

      final db = await DatabaseHelper.instance.database;
      expect(await _userVersion(db), _targetVersion);
      final integrity = (await db.rawQuery(
        'PRAGMA integrity_check',
      )).first.values.first;
      expect('$integrity'.toLowerCase(), 'ok');

      await _expectUnchanged(beforeSnap, db);

      // v11 的同步表被补齐，默认关闭
      final afterTables = await _tableNames(db);
      for (final t in _syncTables) {
        expect(afterTables, contains(t), reason: '升级应新建 $t');
      }
      final enabled = await db.rawQuery(
        "SELECT v FROM sync_meta WHERE k='enabled'",
      );
      expect(enabled.first['v'], '0', reason: '新装同步默认关闭');

      // 升级后照常能记账
      final gid =
          (await db.rawQuery(
                'SELECT id FROM groups ORDER BY id LIMIT 1',
              )).first['id']
              as int;
      await DatabaseHelper.instance.insertStudent({
        'name': '升级后新增',
        'student_number': 'upg-172-v10',
        'group_id': gid,
        'include_in_group_total': 1,
      });
      final created = await db.rawQuery(
        "SELECT COUNT(*) c FROM students WHERE student_number='upg-172-v10'",
      );
      expect(created.first['c'], 1);
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);

    test('真实 v10 备份：既有表逐行不变、新列补齐、能建组建人', () async {
      await File(_v10Sample!).copy(dbPath);

      final before = await databaseFactoryFfi.openDatabase(dbPath);
      final beforeTables = await _tableNames(before);
      expect(await _userVersion(before), 10, reason: '样本库必须是 v10');
      final beforeSnap = await _snapshotOf(before, beforeTables);
      await before.close();

      final db = await DatabaseHelper.instance.database;
      expect(await _userVersion(db), _targetVersion);
      final integrity = (await db.rawQuery(
        'PRAGMA integrity_check',
      )).first.values.first;
      expect('$integrity'.toLowerCase(), 'ok');

      await _expectUnchanged(beforeSnap, db);

      // v12 的新列都在
      final logCols = (await _columns(db, 'score_record_logs')).keys.toSet();
      expect(logCols, contains('record_uid'));
      final archCols = (await _columns(
        db,
        'score_record_archives',
      )).keys.toSet();
      expect(
        archCols,
        containsAll(['record_uid', 'target_uid', 'score_item_uid']),
      );

      // v13 的索引也在（v10 一步跨到 v13 时同样要补上）
      expect(await _indexNames(db), containsAll(_v13Indexes));

      // 升级后照常能建组建人
      final gid = await DatabaseHelper.instance.insertGroup({'name': '升级后新增组'});
      await DatabaseHelper.instance.insertStudent({
        'name': '升级后新增',
        'student_number': 'upg-172-v10',
        'group_id': gid,
        'include_in_group_total': 1,
      });
      final created = await db.rawQuery(
        "SELECT COUNT(*) c FROM students WHERE student_number='upg-172-v10'",
      );
      expect(created.first['c'], 1);
    }, skip: _v10Sample == null ? '本机没有真实 v10 样本库' : false);
  });

  group('迁移失败时的行为', () {
    test('onUpgrade 中途抛错 → 整段事务回滚，库保持旧版原样', () async {
      await File(_v11Sample!).copy(dbPath);
      final before = await databaseFactoryFfi.openDatabase(dbPath);
      final beforeRows = await _rows(before, 'score_records');
      final beforeCols = await _columns(before, 'score_record_logs');
      await before.close();

      // 模拟「第一条 ALTER 成功、第二条失败」。
      await expectLater(
        databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: _targetVersion,
            onUpgrade: (db, oldVersion, newVersion) async {
              await db.execute(
                'ALTER TABLE score_record_logs ADD COLUMN record_uid TEXT',
              );
              throw StateError('模拟迁移中途失败');
            },
          ),
        ),
        throwsA(anything),
      );

      final after = await databaseFactoryFfi.openDatabase(dbPath);
      expect(await _userVersion(after), 11, reason: '失败时版本不能前进');
      final afterCols = await _columns(after, 'score_record_logs');
      expect(
        afterCols.keys.toSet().difference(beforeCols.keys.toSet()),
        isEmpty,
        reason: '失败时不能留下半截列',
      );
      expect(await _rows(after, 'score_records'), beforeRows);
      await after.close();
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);

    test('库文件只读 → 打开失败：不换库不删库，文件字节不变', () async {
      await File(_v11Sample!).copy(dbPath);
      final shaBefore = sha256
          .convert(await File(dbPath).readAsBytes())
          .toString();

      Process.runSync('attrib', ['+R', dbPath]);
      try {
        await expectLater(
          DatabaseHelper.instance.database,
          throwsA(anything),
          reason: '只读库不该被「升」成功',
        );
        expect(
          DatabaseHelper.instance.lastOpenError,
          isNotNull,
          reason: '失败原因必须留下来给界面显示',
        );

        // 没有留下 broken-* 留档（只有真坏库才允许自愈换库）。
        final leftovers = dataDir
            .listSync()
            .map((e) => e.path)
            .where((p) => p.contains('broken-'))
            .toList();
        expect(leftovers, isEmpty, reason: '不该动用户的库文件');

        final shaAfter = sha256
            .convert(await File(dbPath).readAsBytes())
            .toString();
        expect(shaAfter, shaBefore, reason: '失败后库文件必须一个字节都没变');

        final probe = await databaseFactoryFfi.openDatabase(dbPath);
        expect(await _userVersion(probe), 11, reason: '版本不能前进');
        await probe.close();
      } finally {
        Process.runSync('attrib', ['-R', dbPath]);
      }
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);
  });

group('真实 v12 库升级到 v13（1.7.2/1.7.3 用户的必经路径）', () {
    /// 造一份 **v12 形态** 的库：拿真实 v11 快照走一遍升级（得到 v12 该有的
    /// 全部列与同步表），再退回 user_version=12 并删掉 v13 的两条索引。
    /// 于是它「看起来就是 1.7.2/1.7.3 装出来的库」，业务数据仍是真实规模。
    Future<void> makeV12Fixture() async {
      await File(_v11Sample!).copy(dbPath);
      // 走真实升级到 v13，拿全 v12 的列。
      await DatabaseHelper.instance.database;
      await DatabaseHelper.instance.closeDatabase();
      final db = await databaseFactoryFfi.openDatabase(dbPath);
      for (final name in _v13Indexes) {
        await db.execute('DROP INDEX IF EXISTS $name');
      }
      await db.execute('PRAGMA user_version = 12');
      await db.close();
    }

    test('v12 → v13：业务数据逐行不变、只补两条索引、照常能记账', () async {
      await makeV12Fixture();

      // 升级前基准（raw 打开，不带 version → 不会触发迁移）
      final before = await databaseFactoryFfi.openDatabase(dbPath);
      expect(await _userVersion(before), 12, reason: '夹具必须是 v12');
      expect(await _indexNames(before), isNot(contains(_v13Indexes.first)));
      final beforeTables = await _tableNames(before);
      final beforeSnap = await _snapshotOf(before, beforeTables);
      expect(beforeSnap['score_records']!.rows.length, 1408);
      expect(beforeSnap['students']!.rows.length, 49);
      final beforeTriggers = (await before.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='trigger' ORDER BY name",
      )).map((r) => r['name']).toList();
      final beforeRecordCols = await _columns(before, 'score_records');
      await before.close();

      // 真实打开流程（12 → 13）
      final db = await DatabaseHelper.instance.database;
      expect(await _userVersion(db), _targetVersion);
      final integrity =
          (await db.rawQuery('PRAGMA integrity_check')).first.values.first;
      expect('$integrity'.toLowerCase(), 'ok');

      // ① 既有表一行不变（列也不变——v13 只加索引，不加列）
      await _expectUnchanged(beforeSnap, db);
      expect(
        await _columns(db, 'score_records'),
        beforeRecordCols,
        reason: 'v13 只该加索引，不该动 score_records 的列',
      );

      // ② 索引补齐、触发器一个没变
      expect(await _indexNames(db), containsAll(_v13Indexes));
      final afterTriggers = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='trigger' ORDER BY name",
      )).map((r) => r['name']).toList();
      expect(afterTriggers, beforeTriggers, reason: 'v13 不该动触发器');

      // ③ 迁移本身不产生待发布变更（只建索引不算编辑）
      expect(await SyncRepository.instance.pendingCount(), 0);

      // ④ 升级后照常能记账
      final gid =
          (await db.rawQuery('SELECT id FROM groups ORDER BY id LIMIT 1'))
              .first['id'] as int;
      await DatabaseHelper.instance.insertStudent({
        'name': 'v13后新增',
        'student_number': 'upg-v13',
        'group_id': gid,
        'include_in_group_total': 1,
      });
      final created = await db.rawQuery(
        "SELECT COUNT(*) c FROM students WHERE student_number='upg-v13'",
      );
      expect(created.first['c'], 1);
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);
  });

  group('v13 索引：真的被用上、且失败能整体回滚', () {
    test('两条索引都建在 score_records 上，聚合查询确实走索引', () async {
      await File(_v11Sample!).copy(dbPath);
      final db = await DatabaseHelper.instance.database;
      expect(await _userVersion(db), _targetVersion);

      // ① 索引名在、且指向正确的表与列
      final info = await db.rawQuery(
        "SELECT name, tbl_name FROM sqlite_master WHERE type='index' "
        "AND name IN ('idx_score_records_target','idx_score_records_period_time')",
      );
      expect(info.length, 2);
      for (final row in info) {
        expect(row['tbl_name'], 'score_records');
      }
      final colsTarget = (await db.rawQuery(
        'PRAGMA index_info(idx_score_records_target)',
      )).map((r) => r['name'] as String).toList();
      expect(colsTarget, ['target_type', 'target_id', 'period']);
      final colsTime = (await db.rawQuery(
        'PRAGMA index_info(idx_score_records_period_time)',
      )).map((r) => r['name'] as String).toList();
      expect(colsTime, ['period', 'create_time']);

      // ② 聚合查询的执行计划里要出现索引（「索引存在」不等于「被用上」）
      final plan = await db.rawQuery(
        'EXPLAIN QUERY PLAN '
        'SELECT students.id, SUM(score_records.score) FROM students '
        'LEFT JOIN score_records ON score_records.target_type = '
        "  'student' AND score_records.target_id = students.id "
        '  AND score_records.period = 1 '
        'GROUP BY students.id',
      );
      final planText = plan.map((r) => '${r['detail']}').join('\n');
      expect(
        planText,
        contains('idx_score_records_target'),
        reason: '学生总分聚合没走新索引，索引等于白建：\n$planText',
      );

      // ③ 「按周期取最近 N 条」要走 period+create_time
      final plan2 = await db.rawQuery(
        'EXPLAIN QUERY PLAN '
        'SELECT * FROM score_records WHERE period = 1 '
        'ORDER BY create_time DESC LIMIT 5',
      );
      final plan2Text = plan2.map((r) => '${r['detail']}').join('\n');
      expect(
        plan2Text,
        contains('idx_score_records_period_time'),
        reason: '最近 N 条没走新索引：\n$plan2Text',
      );
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);

    test('建索引中途失败 → 整段事务回滚：不留半条索引、版本不前进', () async {
      await File(_v11Sample!).copy(dbPath);
      final before = await databaseFactoryFfi.openDatabase(dbPath);
      final beforeIndexes = await _indexNames(before);
      final beforeRows = await _rows(before, 'score_records');
      await before.close();

      await expectLater(
        databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: _targetVersion,
            onUpgrade: (db, oldVersion, newVersion) async {
              await db.execute(
                'CREATE INDEX IF NOT EXISTS idx_score_records_target '
                'ON score_records(target_type, target_id, period)',
              );
              throw StateError('模拟建第二条索引前失败');
            },
          ),
        ),
        throwsA(anything),
      );

      final after = await databaseFactoryFfi.openDatabase(dbPath);
      expect(await _userVersion(after), 11, reason: '失败时版本不能前进');
      expect(await _indexNames(after), beforeIndexes, reason: '失败时不能留下半截索引');
      expect(await _rows(after, 'score_records'), beforeRows);
      await after.close();
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);

    test('新装库（onCreate）同样带上 v13 索引', () async {
      // 数据目录里没有 score.db → 走 onCreate
      final db = await DatabaseHelper.instance.database;
      expect(await _userVersion(db), _targetVersion);
      expect(await _indexNames(db), containsAll(_v13Indexes));
    });
  });
}
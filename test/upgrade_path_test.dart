// 升级路径实测（发 1.7.2 的准入项）
//
// 目标：确认「旧版库 → v12」这一步**不丢数据、不改数据、不留半成品**。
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
        fail(
          '表 $t 内容变了：\n  旧: ${snap.rows[i]}\n  新: ${afterRows[i]}',
        );
      }
    }
    final removed = snap.columns.keys.toSet().difference(afterCols.keys.toSet());
    expect(removed, isEmpty, reason: '表 $t 丢了列 $removed');
    final added = afterCols.keys.toSet().difference(snap.columns.keys.toSet());
    if (added.isNotEmpty) {
      // ignore: avoid_print
      print('[升级实测] 表 $t 新增列: $added');
    }
  }
}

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

  group('真实 v11 库升级到 v12', () {
    test(
      '既有数据逐行不变、integrity ok、只加列不补值、迁移幂等、照常能记账',
      () async {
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
        expect(await _userVersion(db), 12);
        final integrity =
            (await db.rawQuery('PRAGMA integrity_check')).first.values.first;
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
        for (final t in beforeTables) {
          expect(
            _digest(await _rows(db, t)),
            digestAfterMigration[t],
            reason: '重复迁移后表 $t 变了',
          );
        }

        // ⑥ 升级后照常能记账
        final gid =
            (await db.rawQuery('SELECT id FROM groups ORDER BY id LIMIT 1'))
                .first['id'] as int;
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
      },
      skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false,
    );
  });

  group('v10 形态升级到 v12（1.6.x 用户）', () {
    test(
      '真实数据反推的 v10 形态：既有表逐行不变、同步表补齐、能记账',
      () async {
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
        expect(await _userVersion(db), 12);
        final integrity =
            (await db.rawQuery('PRAGMA integrity_check')).first.values.first;
        expect('$integrity'.toLowerCase(), 'ok');

        await _expectUnchanged(beforeSnap, db);

        // v11 的同步表被补齐，默认关闭
        final afterTables = await _tableNames(db);
        for (final t in _syncTables) {
          expect(afterTables, contains(t), reason: '升级应新建 $t');
        }
        final enabled =
            await db.rawQuery("SELECT v FROM sync_meta WHERE k='enabled'");
        expect(enabled.first['v'], '0', reason: '新装同步默认关闭');

        // 升级后照常能记账
        final gid =
            (await db.rawQuery('SELECT id FROM groups ORDER BY id LIMIT 1'))
                .first['id'] as int;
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
      },
      skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false,
    );

    test(
      '真实 v10 备份：既有表逐行不变、新列补齐、能建组建人',
      () async {
        await File(_v10Sample!).copy(dbPath);

        final before = await databaseFactoryFfi.openDatabase(dbPath);
        final beforeTables = await _tableNames(before);
        expect(await _userVersion(before), 10, reason: '样本库必须是 v10');
        final beforeSnap = await _snapshotOf(before, beforeTables);
        await before.close();

        final db = await DatabaseHelper.instance.database;
        expect(await _userVersion(db), 12);
        final integrity =
            (await db.rawQuery('PRAGMA integrity_check')).first.values.first;
        expect('$integrity'.toLowerCase(), 'ok');

        await _expectUnchanged(beforeSnap, db);

        // v12 的新列都在
        final logCols = (await _columns(db, 'score_record_logs')).keys.toSet();
        expect(logCols, contains('record_uid'));
        final archCols =
            (await _columns(db, 'score_record_archives')).keys.toSet();
        expect(archCols, containsAll(['record_uid', 'target_uid', 'score_item_uid']));

        // 升级后照常能建组建人
        final gid =
            await DatabaseHelper.instance.insertGroup({'name': '升级后新增组'});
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
      },
      skip: _v10Sample == null ? '本机没有真实 v10 样本库' : false,
    );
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
            version: 12,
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
      final shaBefore =
          sha256.convert(await File(dbPath).readAsBytes()).toString();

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

        final shaAfter =
            sha256.convert(await File(dbPath).readAsBytes()).toString();
        expect(
          shaAfter,
          shaBefore,
          reason: '失败后库文件必须一个字节都没变',
        );

        final probe = await databaseFactoryFfi.openDatabase(dbPath);
        expect(await _userVersion(probe), 11, reason: '版本不能前进');
        await probe.close();
      } finally {
        Process.runSync('attrib', ['-R', dbPath]);
      }
    }, skip: _v11Sample == null ? '本机没有真实 v11 样本库' : false);
  });
}

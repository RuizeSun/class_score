// 升级路径实测：拿**真实的 v11 快照**当本机库，走一遍真正的打开流程
// （含 _onUpgrade 11→12），确认：
//   1. 迁移后库能正常打开、integrity 通过
//   2. 业务数据一行没丢、没改
//   3. 迁移**没有**打出任何待发布变更（否则云端会凭空多出上千条 update）
//   4. 升级后照常能记账（同步开关照常工作）
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _snapshot =
    r'D:\Code\class_score-sync-backup\2026-12-04\class_score-sync\class_score\snapshots\2a652e9c--mx8huj3i46befh.db';

/// 样本库是本机的真实快照，换机器 / CI 上没有这份文件时**跳过**，
/// 而不是让整套测试红掉（更完整的实测见 test/upgrade_path_test.dart）。
final _hasSnapshot = File(_snapshot).existsSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_upgrade_');
    final dataDir = Directory(p.join(root.path, 'data'));
    await dataDir.create(recursive: true);
    // 真实 v11 库拷进来当本机库。
    await File(_snapshot).copy(p.join(dataDir.path, 'score.db'));
    DatabaseHelper.dbDirOverride = dataDir.path;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  test('真实 v11 库升级到 v13：数据一行不变、零伪变更、索引到位、照常能记账', () async {
    final db = await DatabaseHelper.instance.database;

    // 1. 迁移确实跑了，且库是好的。
    final version = (await db.rawQuery(
      'PRAGMA user_version',
    )).first.values.first;
    expect(version, 13);

    // v13：两条 score_records 索引都在（缺了就等于「升级成功但性能没生效」）。
    final indexes = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' "
      "AND name LIKE 'idx_score_records_%'",
    )).map((r) => r['name'] as String).toSet();
    expect(
      indexes,
      containsAll([
        'idx_score_records_target',
        'idx_score_records_period_time',
      ]),
    );
    final integrity = (await db.rawQuery(
      'PRAGMA integrity_check',
    )).first.values.first;
    expect('$integrity'.toLowerCase(), 'ok');

    // 2. 业务数据量与快照一致（快照里就是这些数）。
    expect(
      (await db.rawQuery('SELECT COUNT(*) c FROM students')).first['c'],
      49,
    );
    expect((await db.rawQuery('SELECT COUNT(*) c FROM groups')).first['c'], 9);
    expect(
      (await db.rawQuery('SELECT COUNT(*) c FROM score_records')).first['c'],
      1408,
    );
    expect(
      (await db.rawQuery(
        'SELECT COUNT(*) c FROM score_record_logs',
      )).first['c'],
      1366,
    );
    expect(
      (await db.rawQuery(
        'SELECT COUNT(*) c FROM score_record_archives',
      )).first['c'],
      4,
    );
    expect(
      (await db.rawQuery('SELECT COUNT(*) c FROM course_schedule')).first['c'],
      53,
    );
    expect(
      (await db.rawQuery(
        'SELECT COUNT(*) c FROM schedule_adjustment',
      )).first['c'],
      2,
    );
    expect(
      (await db.rawQuery(
        'SELECT COUNT(*) c FROM sync_entity_index',
      )).first['c'],
      2898,
    );

    // 3. 新列都加上了。
    final logCols = (await db.rawQuery(
      'PRAGMA table_info(score_record_logs)',
    )).map((r) => r['name'] as String).toSet();
    final archiveCols = (await db.rawQuery(
      'PRAGMA table_info(score_record_archives)',
    )).map((r) => r['name'] as String).toSet();
    expect(logCols, contains('record_uid'));
    expect(
      archiveCols,
      containsAll(['record_uid', 'target_uid', 'score_item_uid']),
    );

    // 4. 迁移没有凭空造出待发布变更。
    expect(
      await SyncRepository.instance.pendingCount(),
      0,
      reason: '升级本身不是一次编辑：补值 UPDATE 会触发 sync_au 触发器',
    );

    // 5. 升级后照常能记账：新增一条学生，应产生 1 条待发布变更。
    final gid =
        (await db.rawQuery(
              'SELECT id FROM groups ORDER BY id LIMIT 1',
            )).first['id']
            as int;
    await DatabaseHelper.instance.insertStudent({
      'name': '升级后新增',
      'student_number': 'upg-1',
      'group_id': gid,
      'include_in_group_total': 1,
    });
    expect(await SyncRepository.instance.pendingCount(), 1);
  }, skip: _hasSnapshot ? false : '本机没有真实 v11 样本库');
}

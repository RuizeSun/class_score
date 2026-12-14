import 'dart:convert';
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/providers/auth_provider.dart';
import 'package:class_score/services/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 「数据与重置」审计回归：
/// 导出/导入闭环、id 与外键保真、重置范围、备份安全网、CSV 编码。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_data_reset');
    DatabaseHelper.dbDirOverride = p.join(root.path, 'data');
    BackupService.backupDirOverride = p.join(root.path, 'backups');
    BackupService.instance.resetForTest();
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    BackupService.backupDirOverride = null;
    if (root.existsSync()) await root.delete(recursive: true);
  });

  /// 故意用不连续的主键，专门抓「导入时把 id 丢掉重新自增」那类错误。
  Future<Database> seed() async {
    final db = await DatabaseHelper.instance.database;
    await db.insert('groups', {'id': 5, 'name': '第一组'});
    await db.insert('students', {
      'id': 9,
      'name': '张三',
      'student_number': '01',
      'group_id': 5,
      'include_in_group_total': 1,
    });
    await db.insert('score_items', {
      'id': 3,
      'name': '作业',
      'default_score': 1.0,
      'description': '',
    });
    await db.insert('score_records', {
      'id': 11,
      'target_type': 'student',
      'target_id': 9,
      'score': 2.0,
      'reason': '认真',
      'score_item_id': 3,
      'custom_name': '',
      'create_time': '2026-12-14T10:00:00.000',
      'period': 1,
      'is_quick': 0,
    });
    await db.insert('score_record_logs', {
      'id': 21,
      'record_id': 11,
      'action_type': 'create',
      'content': '新增',
      'log_time': '2026-12-14T10:00:00.000',
    });
    await db.insert('score_record_archives', {
      'id': 31,
      'record_id': 11,
      'target_type': 'student',
      'target_id': 9,
      'score': 1.0,
      'reason': '旧',
      'create_time': '2026-12-14T09:00:00.000',
      'period': 1,
      'is_quick': 0,
      'deleted_at': '2026-12-14T09:30:00.000',
    });
    return db;
  }

  Future<int> count(Database db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) FROM $table');
    return (rows.first.values.first as num).toInt();
  }

  test('导出数据库 .db 文件可被导入（restoreBackup）闭环还原', () async {
    final db = await seed();
    final target = p.join(root.path, 'out', 'class_score_backup.db');
    // 已存在同名文件时也应能覆盖导出
    Directory(p.dirname(target)).createSync(recursive: true);
    File(target).writeAsStringSync('old junk');

    final out = await BackupService.instance.exportDatabaseToFile(target);
    expect(out, target);
    expect(File(target).existsSync(), isTrue);

    // 改动现场数据，再用导出的文件还原
    await db.delete('students');
    expect(await count(db, 'students'), 0);
    expect(
      await BackupService.instance.restoreBackup(target, archivePrevious: true),
      isTrue,
    );
    final restored = await DatabaseHelper.instance.database;
    expect(await count(restored, 'groups'), 1);
    expect(
      (await restored.query('students')).single['group_id'],
      5,
      reason: '学生仍应挂在原分组上',
    );
    expect((await restored.query('score_records')).single['target_id'], 9);
  });

  test('JSON 导出→导入保留原 id 与外键，并包含预设评分项', () async {
    final db = await seed();
    final json = await BackupService.instance.exportToJson();

    // 清空业务数据后再导入
    await BackupService.instance.resetAll();
    final cleared = await DatabaseHelper.instance.database;
    expect(await count(cleared, 'score_items'), 0);
    expect(db, isNotNull);

    expect(await BackupService.instance.importFromJson(json), isTrue);
    final reopened = await DatabaseHelper.instance.database;
    final group = (await reopened.query('groups')).single;
    final student = (await reopened.query('students')).single;
    final item = (await reopened.query('score_items')).single;
    final record = (await reopened.query('score_records')).single;
    expect(group['id'], 5);
    expect(student['group_id'], group['id']);
    expect(record['target_id'], student['id']);
    expect(record['score_item_id'], item['id']);
    expect(await count(reopened, 'score_record_logs'), 1);
    expect(await count(reopened, 'score_record_archives'), 1);
  });

  test('非法 JSON 不会清空现有数据（缺表 / 类型不对 / 毫不相干）', () async {
    final db = await seed();
    expect(await BackupService.instance.importFromJson('{}'), isFalse);
    expect(
      await BackupService.instance.importFromJson('{"groups": "oops"}'),
      isFalse,
    );
    expect(
      await BackupService.instance.importFromJson('[1,2,3]'),
      isFalse,
    );
    expect(await count(db, 'groups'), 1);
    expect(await count(db, 'score_records'), 1);
  });

  test('清除全部评分记录同时清掉回收站与修改历史，学生仍在', () async {
    await seed();
    await BackupService.instance.resetScoreRecords();
    final after = await DatabaseHelper.instance.database;
    expect(await count(after, 'score_records'), 0);
    expect(await count(after, 'score_record_logs'), 0);
    expect(await count(after, 'score_record_archives'), 0);
    expect(await count(after, 'students'), 1);
    expect(await count(after, 'groups'), 1);
  });

  test('重置数据库：清空全部业务表，但保留设置、PIN 与 USB 密钥', () async {
    final db = await seed();
    await DatabaseHelper.instance.setSetting('pin_hash', 'abc');
    await DatabaseHelper.instance.setSetting('theme_seed_color', 'ff3f51b5');
    await db.insert('usb_keys', {
      'token': 't1',
      'label': 'U盘',
      'created_at': '2026-12-14T00:00:00.000',
    });
    await db.insert('course_schedule', {
      'weekday': 1,
      'course_name': '数学',
      'start_time': '08:00',
      'end_time': '08:40',
    });

    await BackupService.instance.resetAll();
    final after = await DatabaseHelper.instance.database;
    for (final table in const [
      'groups',
      'students',
      'score_items',
      'score_records',
      'score_record_logs',
      'score_record_archives',
      'course_schedule',
      'schedule_adjustment',
    ]) {
      expect(await count(after, table), 0, reason: '$table 应为空');
    }
    expect(await DatabaseHelper.instance.getSetting('pin_hash'), 'abc');
    expect(await count(after, 'usb_keys'), 1);
    expect(await count(after, 'app_settings'), greaterThan(0));
  });

  test('重置全部设置：连设置与凭据一起清空，但备份快照全部保留', () async {
    final db = await seed();
    await DatabaseHelper.instance.setSetting('pin_hash', 'abc');
    await DatabaseHelper.instance.setSetting('theme_seed_color', 'ff3f51b5');
    await db.insert('usb_keys', {
      'token': 't1',
      'label': 'U盘',
      'created_at': '2026-12-14T00:00:00.000',
    });
    // 一份同步开启留下的待发布记录 + 身份
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
    await db.insert('sync_change_log', {
      'source_device': 'd',
      'origin_time': 1,
      'table_name': 'groups',
      'row_id': 5,
      'entity_uid': 'u',
      'op': 'insert',
    });

    // 永久存档（discarded-*）与普通备份
    final backupDir = BackupService.backupDirOverride!;
    Directory(backupDir).createSync(recursive: true);
    final discarded = File(p.join(backupDir, 'discarded-2026-12-14.db'))
      ..writeAsStringSync('archive');
    final pre = await BackupService.instance.createBackup(force: true);
    expect(pre, isNotNull);

    await BackupService.instance.resetAllSettings();
    final after = await DatabaseHelper.instance.database;
    expect(await count(after, 'app_settings'), 0);
    expect(await count(after, 'usb_keys'), 0);
    expect(await count(after, 'students'), 0);
    expect(await count(after, 'score_items'), 0);
    expect(await count(after, 'sync_change_log'), 0);
    expect(await count(after, 'sync_entity_index'), 0);
    expect(await DatabaseHelper.instance.isSyncCaptureEnabled(), isFalse);
    // 备份目录一个都不能少：否则误点重置就再也回不来
    expect(File(pre!).existsSync(), isTrue, reason: '重置前的快照必须保留');
    expect(discarded.existsSync(), isTrue, reason: '永久存档不能被顺手删掉');

    // 内存里的解锁状态也要跟着回到「未设置 PIN」
    final auth = AuthProvider();
    await auth.setPin('123456');
    await BackupService.instance.resetAllSettings();
    await auth.reloadFromDatabase();
    expect(auth.isPinSet, isFalse);
    expect(auth.isUnlocked, isFalse);
    auth.dispose();
  });

  test('滚动清理只删除 backup_*.db，不碰 discarded-* 与导出的 CSV', () async {
    final db = await seed();
    final backupDir = BackupService.backupDirOverride!;
    Directory(backupDir).createSync(recursive: true);
    final discarded = File(p.join(backupDir, 'discarded-2026-12-01.db'))
      ..writeAsStringSync('archive');
    final csv = File(p.join(backupDir, 'scores_2026-12-14.csv'))
      ..writeAsStringSync('a,b');

    // 先造出超过上限的普通备份
    for (var i = 0; i < BackupService.maxBackups + 1; i++) {
      expect(await BackupService.instance.createBackup(force: true), isNotNull);
    }
    final regular = Directory(backupDir)
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('backup_'))
        .length;
    expect(regular, BackupService.maxBackups);
    expect(discarded.existsSync(), isTrue);
    expect(csv.existsSync(), isTrue);
    expect(db, isNotNull);
  });

  test('导出积分 CSV：带 UTF-8 BOM、转义逗号引号换行；空表不写文件', () async {
    final db = await seed();
    await db.update('score_records', {
      'reason': '认真, 有"引号"\n换行',
    });
    final target = p.join(root.path, 'scores.csv');
    expect(await BackupService.instance.exportScoresCsv(target), isTrue);
    final bytes = File(target).readAsBytesSync();
    expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF], reason: 'Excel 需要 BOM 才不乱码');
    final text = utf8.decode(bytes.sublist(3));
    expect(text, contains('"认真, 有""引号""\n换行"'));

    // 没有记录时不生成只有表头的空文件
    await BackupService.instance.resetScoreRecords();
    final empty = p.join(root.path, 'empty.csv');
    expect(await BackupService.instance.exportScoresCsv(empty), isFalse);
    expect(File(empty).existsSync(), isFalse);
  });
}

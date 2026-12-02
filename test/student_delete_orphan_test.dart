// 删除学生 / 删除小组时的「记录不得成为孤儿」保证。
//
// 背景：以前 deleteStudent / deleteStudents / deleteGroup 里的删学生只是
// `DELETE FROM students`，留下的 score_records.target_id 指向不存在的学生。
// 单机时代它只是看不见的脏数据；**启用多端同步后它会变成一条会被正常上传、
// 被对端正常回放的数据**，而回放时外键要从 uid 翻回本地行号，翻不到会落 0，
// 于是两端对同一条记录的理解都不一样。这里守住「删除后不留孤儿」。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;
  late Database db;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_orphan');
    DatabaseHelper.dbDirOverride = p.join(root.path, 'data');
    db = await DatabaseHelper.instance.database;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<int> seedStudent(int groupId, String number) async {
    final id = await db.insert('students', {
      'name': '学生$number',
      'student_number': number,
      'group_id': groupId,
    });
    await db.insert('score_records', {
      'target_type': 'student',
      'target_id': id,
      'score': 1.0,
      'reason': '测试',
      'create_time': '2026-12-02T09:00:00.000',
      'period': 1,
      'is_quick': 0,
    });
    return id;
  }

  Future<int> orphanCount() async {
    final rows = await db.rawQuery('''
      SELECT COUNT(*) AS c FROM score_records r
      LEFT JOIN students s ON s.id = r.target_id
      WHERE r.target_type = 'student' AND s.id IS NULL
    ''');
    return rows.first['c'] as int;
  }

  test('删除单个学生：他的评分记录进回收站，不留在表里当孤儿', () async {
    final gid = await db.insert('groups', {'name': '一年一班'});
    final sid = await seedStudent(gid, '1');
    await seedStudent(gid, '2');

    await DatabaseHelper.instance.deleteStudent(sid);

    expect(await orphanCount(), 0, reason: '删除后不允许留下孤儿记录');
    final archives = await db.query(
      'score_record_archives',
      where: 'target_id = ?',
      whereArgs: [sid],
    );
    expect(archives, hasLength(1), reason: '记录应当是进回收站，而不是凭空消失');
    // 别人的记录不受影响。
    expect(await db.query('score_records'), hasLength(1));
  });

  test('批量删除学生：逐个归档记录，一条孤儿都不留', () async {
    final gid = await db.insert('groups', {'name': '一年一班'});
    final a = await seedStudent(gid, '1');
    final b = await seedStudent(gid, '2');
    await seedStudent(gid, '3');

    await DatabaseHelper.instance.deleteStudents([a, b]);

    expect(await orphanCount(), 0);
    expect(await db.query('students'), hasLength(1));
    expect(await db.query('score_record_archives'), hasLength(2));
  });

  test('删除小组：组内学生与他们的记录一起处理，不留孤儿', () async {
    final gid = await db.insert('groups', {'name': '一年一班'});
    await seedStudent(gid, '1');
    await seedStudent(gid, '2');

    await DatabaseHelper.instance.deleteGroup(gid);

    expect(await db.query('students'), isEmpty);
    expect(await orphanCount(), 0);
    expect(await db.query('score_record_archives'), hasLength(2));
    expect(await db.query('groups'), isEmpty);
  });
}

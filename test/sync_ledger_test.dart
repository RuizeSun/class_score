import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('class_score_sync_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
    await DatabaseHelper.instance.setSyncCaptureEnabled(true);
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<int> addGroup(String name) =>
      DatabaseHelper.instance.insertGroup({'name': name});

  // 学号上有 UNIQUE 索引（真实业务也是这么定的），测试里必须各自不同，
  // 否则两个空学号会互相冲突——这是测试夹具问题，不是同步逻辑问题。
  var nextNumber = 1;

  Future<int> addStudent(String name, int groupId) =>
      DatabaseHelper.instance.insertStudent({
        'name': name,
        'student_number': '${nextNumber++}',
        'group_id': groupId,
        'include_in_group_total': 1,
      });

  group('变更记账', () {
    test('关闭同步时不产生任何日志（零额外开销）', () async {
      await DatabaseHelper.instance.setSyncCaptureEnabled(false);
      await addGroup('一年一班');
      expect(await SyncRepository.instance.pendingCount(), 0);
    });

    test('开启后新增 / 修改 / 删除都被记下来', () async {
      final groupId = await addGroup('一年一班');
      await DatabaseHelper.instance.updateGroup(groupId, {'name': '一年级一班'});
      await DatabaseHelper.instance.deleteGroup(groupId);

      final pending = (await SyncRepository.instance.readPending()).events;
      expect(pending, hasLength(1), reason: '同一行的连改应折叠成一条');
      expect(pending.single.op, SyncOp.delete);
    });

    test('不同行分别记账', () async {
      final g = await addGroup('一班');
      await addStudent('张三', g);
      await addStudent('李四', g);
      final tables = (await SyncRepository.instance.readPending())
          .events
          .map((e) => e.table)
          .toSet();
      expect(tables, containsAll(['groups', 'students']));
    });

    test('每行自动获得稳定身份，且互相不同', () async {
      final g = await addGroup('一班');
      final a = await DatabaseHelper.instance.entityUidOf('groups', g);
      expect(a, isNotNull);
      final s1 = await addStudent('张三', g);
      final s2 = await addStudent('李四', g);
      final u1 = await DatabaseHelper.instance.entityUidOf('students', s1);
      final u2 = await DatabaseHelper.instance.entityUidOf('students', s2);
      expect(u1, isNot(equals(u2)));
    });

    test('开同步前就存在的行，能被补上身份且幂等', () async {
      await DatabaseHelper.instance.setSyncCaptureEnabled(false);
      final g = await addGroup('老班级');
      await addStudent('老王', g);
      // 模拟「升级前写入」：没有身份
      final db = await DatabaseHelper.instance.database;
      await db.delete('sync_entity_index');

      final first = await DatabaseHelper.instance.backfillEntityUids();
      expect(first, greaterThanOrEqualTo(2));
      final second = await DatabaseHelper.instance.backfillEntityUids();
      expect(second, 0, reason: '第二次不该再补，必须幂等');
    });
  });

  group('发布上界', () {
    test('上传期间新产生的变更不会被一起删掉', () async {
      final g = await addGroup('一班');
      // 模拟「上传已经开始」：先记一次快照上界
      final pending = await SyncRepository.instance.readPending();
      final cutoff = pending.cutoffId;
      expect(cutoff, greaterThan(0));

      // 上传期间用户又改了数据
      await DatabaseHelper.instance.updateGroup(g, {'name': '一年级一班'});
      final afterWrite = await SyncRepository.instance.pendingCount();
      expect(afterWrite, 2, reason: '旧的 + 新的都还在');

      // 按 cutoff 清账
      await SyncRepository.instance.markPublished(cutoff, 1);

      final left = (await SyncRepository.instance.readPending()).events;
      expect(left, hasLength(1), reason: '上传期间新写入的那条必须留下');
      expect(left.single.op, SyncOp.update);
    });
  });

  group('首同步种子', () {
    test('把既有数据整体播出来，且外键翻成 uid', () async {
      final g = await addGroup('一班');
      final s = await addStudent('张三', g);
      await DatabaseHelper.instance.insertScoreRecord({
        'target_type': 'student',
        'target_id': s,
        'score': 2.0,
        'reason': '上课发言',
        'score_item_id': null,
        'custom_name': null,
        'create_time': '2026-11-29T10:00:00.000',
        'period': 1,
        'is_quick': 0,
      });

      final seed = await SyncRepository.instance.buildSeedEvents();
      final tables = seed.map((e) => e.table).toSet();
      expect(tables, containsAll(['groups', 'students', 'score_records']));

      final student = seed.firstWhere((e) => e.table == 'students');
      final groupUid = await DatabaseHelper.instance.entityUidOf('groups', g);
      expect(student.row!['group_uid'], groupUid);
      expect(student.row!.containsKey('group_id'), isFalse,
          reason: '行号不能跨设备传，必须换成本地无关的 uid');

      final record = seed.firstWhere((e) => e.table == 'score_records');
      expect(record.row!['target_uid'],
          await DatabaseHelper.instance.entityUidOf('students', s));
      expect(record.row!.containsKey('target_id'), isFalse);
    });
  });

  group('应用远端变更', () {
    test('远端新建落到本地，外键按 uid 还原', () async {
      // 本地先造一个组，拿到它的 uid
      final g = await addGroup('一班');
      final groupUid = (await DatabaseHelper.instance.entityUidOf('groups', g))!;

      final batch = SyncBatch(
        seq: 1,
        sourceDevice: 'other',
        originTime: 1,
        events: [
          SyncEvent(
            table: 'students',
            uid: 'remote-student-1',
            op: SyncOp.insert,
            row: {
              'id': 5,
              'name': '转学生',
              'student_number': '99',
              'group_uid': groupUid,
              'include_in_group_total': 1,
            },
          ),
        ],
      );
      final applied = await SyncRepository.instance.applyBatch(batch);
      expect(applied, 1);

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('students', where: 'name = ?', whereArgs: ['转学生']);
      expect(rows, hasLength(1));
      expect(rows.first['group_id'], g, reason: '外键必须翻译回本地行号');
    });

    test('远端行号绝不覆盖本地已有的行（防串人）', () async {
      final g = await addGroup('一班');
      final localId = await addStudent('本地学生', g);
      expect(localId, 1);

      final batch = SyncBatch(
        seq: 2,
        sourceDevice: 'other',
        originTime: 2,
        events: [
          SyncEvent(
            table: 'students',
            uid: 'remote-1',
            op: SyncOp.insert,
            // 对方库里 id=1 是另一个人，直接用会覆盖「本地学生」
            row: {
              'id': 1,
              'name': '远端学生',
              'student_number': '100',
              'group_uid': null,
              'include_in_group_total': 1,
            },
          ),
        ],
      );
      await SyncRepository.instance.applyBatch(batch);

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('students', orderBy: 'id');
      expect(rows, hasLength(2), reason: '两人必须都在，不能互相覆盖');
      expect(rows.map((r) => r['name']), containsAll(['本地学生', '远端学生']));
      expect(rows.first['name'], '本地学生');
    });

    test('删除按 uid 找到本地行', () async {
      final g = await addGroup('一班');
      final localId = await addStudent('待删', g);
      final uid = (await DatabaseHelper.instance.entityUidOf('students', localId))!;
      // 真实流程里，对端能删掉这一行，说明本机**已经把它发布出去**了。
      // 把日志结清再回放，否则命中的是「本地还有未发布改动」那条分支
      // （那条分支故意保留本地，见下一个用例）。
      await SyncRepository.instance.markPublished(
        await SyncRepository.instance.maxLogId(),
        1,
      );

      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 3,
          sourceDevice: 'other',
          originTime: 3,
          events: [SyncEvent(table: 'students', uid: uid, op: SyncOp.delete)],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      expect(await db.query('students', where: 'id = ?', whereArgs: [localId]), isEmpty);
    });

    test('本地还有未发布的改动时，远端的删除不能把这一行带走', () async {
      // 回归用例：A 机刚改了某个学生的名字（还没传上去），B 机把这个人删了。
      // 旧实现直接 delete → 本地刚才那次修改连同整行一起消失，而且本地的
      // 变更日志随后会变成一条「删除」发出去，用户永远不知道自己改的东西
      // 去哪了。现在要求：保留本地、留痕给用户看。
      final g = await addGroup('一班');
      final localId = await addStudent('待删', g);
      final uid = (await DatabaseHelper.instance.entityUidOf('students', localId))!;
      await DatabaseHelper.instance.updateStudent(localId, {'name': '刚改的名字'});

      final applied = await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 3,
          sourceDevice: 'other',
          originTime: 3,
          events: [SyncEvent(table: 'students', uid: uid, op: SyncOp.delete)],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('students', where: 'id = ?', whereArgs: [localId]);
      expect(rows, hasLength(1), reason: '本地有未发布改动时不能被远端删除带走');
      expect(rows.first['name'], '刚改的名字');
      expect(applied, 0);
      expect(await SyncRepository.instance.conflictCount(), 1, reason: '必须留痕');
    });

    test('本机刚删掉的行，不会被对端的旧改动插回来', () async {
      // 回归用例：A 机删除学生（改动未发布），B 机发来同一 uid 的旧 insert。
      // 旧实现会把它插回来并把 uid 重新绑到新行号上，本地那条删除日志
      // 之后指向的就是另一个人了。
      final g = await addGroup('一班');
      final localId = await addStudent('要删掉', g);
      final uid = (await DatabaseHelper.instance.entityUidOf('students', localId))!;
      await DatabaseHelper.instance.deleteStudent(localId);

      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 5,
          sourceDevice: 'other',
          originTime: 5,
          events: [
            SyncEvent(
              table: 'students',
              uid: uid,
              op: SyncOp.insert,
              row: {
                'id': 1,
                'name': '要删掉',
                'student_number': '99',
                'group_uid': 'whatever',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('students', where: 'name = ?', whereArgs: ['要删掉']);
      expect(rows, isEmpty, reason: '本地删除不能被对端旧改动复活');
      expect(await SyncRepository.instance.conflictCount(), greaterThan(0));
    });

    test('回放不产生回声（远端来的改动不会再被发出去）', () async {
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 4,
          sourceDevice: 'other',
          originTime: 4,
          events: [
            SyncEvent(
              table: 'groups',
              uid: 'remote-group',
              op: SyncOp.insert,
              row: {'id': 77, 'name': '远端班级'},
            ),
          ],
        ),
      );
      expect(await SyncRepository.instance.pendingCount(), 0,
          reason: '回放期间变更捕获必须是关的，否则会无限回声');
    });

    test('本地有未发布改动时保留本地并留痕', () async {
      final g = await addGroup('原名字');
      final uid = (await DatabaseHelper.instance.entityUidOf('groups', g))!;
      await DatabaseHelper.instance.updateGroup(g, {'name': '本地改名'});

      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 5,
          sourceDevice: 'other',
          originTime: 5,
          events: [
            SyncEvent(
              table: 'groups',
              uid: uid,
              op: SyncOp.update,
              row: {'id': 1, 'name': '远端改名'},
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final row = await db.query('groups', where: 'id = ?', whereArgs: [g]);
      expect(row.first['name'], '本地改名');
      expect(await SyncRepository.instance.conflictCount(), 1);
    });

    test('外键指向本地还没有的行时，先落为 0 而不是整批失败', () async {
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 6,
          sourceDevice: 'other',
          originTime: 6,
          events: [
            SyncEvent(
              table: 'students',
              uid: 'orphan-student',
              op: SyncOp.insert,
              row: {
                'id': 3,
                'name': '孤儿',
                'student_number': '7',
                'group_uid': 'group-not-yet-arrived',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );
      final db = await DatabaseHelper.instance.database;
      final row = await db.query('students', where: 'name = ?', whereArgs: ['孤儿']);
      expect(row, hasLength(1));
      expect(row.first['group_id'], 0);
    });
  });
  group('逐条容错（唯一索引撞车不再毁掉整批）', () {
    // 回归用例：students.student_number 上有唯一索引，两台设备的自动学号
    // 都从 1 开始，因此「两边各自离线加了一名学号 1 的学生」必然撞车。
    // 旧实现会让整批事务回滚 → kPulledSeq 不推进 → 永久卡死。
    test('学号撞车时只跳过这一条，同批其它事件照常落库', () async {
      final g = await addGroup('B 的班');
      await DatabaseHelper.instance.insertStudent({
        'name': 'B 同学',
        'student_number': '1',
        'group_id': g,
        'include_in_group_total': 1,
      });

      final gUid = 'remote-group-uid';
      final applied = await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 1,
          sourceDevice: 'devA',
          originTime: 1,
          events: [
            SyncEvent(
              table: 'groups',
              uid: gUid,
              op: SyncOp.insert,
              row: {'id': 1, 'name': 'A 的班'},
            ),
            SyncEvent(
              table: 'students',
              uid: 'remote-student-uid',
              op: SyncOp.insert,
              row: {
                'id': 1,
                'name': 'A 同学',
                'student_number': '1',
                'group_uid': gUid,
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final groups = await db.query('groups');
      final students = await db.query('students');
      expect(
        groups.map((r) => r['name']),
        containsAll(['B 的班', 'A 的班']),
        reason: '同批的 groups 事件不能被学生学号冲突拖累',
      );
      final remote = students.firstWhere((r) => r['name'] == 'A 同学');
      expect(remote['student_number'], isNot('1'), reason: '应当自动改号后落库');
      expect(applied, 2);
    });

    test('改号后新学号不与既有学号冲突', () async {
      final g = await addGroup('班');
      for (final n in ['1', '2', '5']) {
        await DatabaseHelper.instance.insertStudent({
          'name': '学生$n',
          'student_number': n,
          'group_id': g,
          'include_in_group_total': 1,
        });
      }

      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 2,
          sourceDevice: 'devA',
          originTime: 2,
          events: [
            SyncEvent(
              table: 'students',
              uid: 'remote-student-uid-2',
              op: SyncOp.insert,
              row: {
                'id': 9,
                'name': '远道而来',
                'student_number': '1',
                'group_uid': 'no-such-group',
                'include_in_group_total': 1,
              },
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('students', orderBy: 'student_number');
      final numbers = rows.map((r) => r['student_number']).toList();
      expect(numbers.toSet().length, numbers.length, reason: '学号必须仍然唯一');
      expect(numbers, contains('6'), reason: '取 MAX+1 = 6');
    });

    test('无法自动补救的唯一列（日期）留痕并跳过，不中断整批', () async {
      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 3,
          sourceDevice: 'devA',
          originTime: 3,
          events: [
            SyncEvent(
              table: 'schedule_adjustment',
              uid: 'adj-1',
              op: SyncOp.insert,
              row: {
                'id': 1,
                'date': '2026-12-01',
                'weekday': 1,
                'created_at': '2026-12-01T00:00:00',
              },
            ),
          ],
        ),
      );
      final before = await SyncRepository.instance.conflictCount();

      await SyncRepository.instance.applyBatch(
        SyncBatch(
          seq: 4,
          sourceDevice: 'devA',
          originTime: 4,
          events: [
            SyncEvent(
              table: 'schedule_adjustment',
              uid: 'adj-2',
              op: SyncOp.insert,
              row: {
                'id': 2,
                'date': '2026-12-01',
                'weekday': 2,
                'created_at': '2026-12-01T00:00:00',
              },
            ),
            SyncEvent(
              table: 'groups',
              uid: 'g-after-bad',
              op: SyncOp.insert,
              row: {'id': 7, 'name': '排在后面的事件'},
            ),
          ],
        ),
      );

      final db = await DatabaseHelper.instance.database;
      final groups = await db.query('groups');
      expect(
        groups.map((r) => r['name']),
        contains('排在后面的事件'),
        reason: '坏事件之后的事件必须照常应用',
      );
      expect(
        await SyncRepository.instance.conflictCount(),
        before + 1,
        reason: '跳过的必须留痕，不能无声消失',
      );
    });
  });
}
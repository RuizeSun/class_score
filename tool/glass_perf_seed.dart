// 液态玻璃性能基线（P0）演示数据种子。
//
// 用法（在项目根目录，用项目钉住的 Flutter）：
//   $env:GLASS_PERF_DB_DIR = "D:\Code\class_score\build\windows\x64\runner\Profile\data"
//   .fvm\flutter_sdk\bin\flutter.bat test tool\glass_perf_seed.dart
//
// 它只往 GLASS_PERF_DB_DIR 指向的目录写一份全新的演示数据库，绝不读写任何
// 真实用户数据。库里写入一个临时解锁码 000000（仅存在于这份演示库），方便
// profile 产物自动进入主页做性能采样。
import 'dart:io';
import 'dart:math';

import 'package:class_score/database/database_helper.dart';
import 'package:flutter_test/flutter_test.dart';

const _itemDefs = <(String, double, String)>[
  ('上课积极回答', 2.0, '主动举手回答问题'),
  ('作业未交', -2.0, '未按时提交作业'),
  ('课堂违纪', -3.0, '上课讲话或做小动作'),
  ('值日认真', 1.0, '值日工作认真负责'),
  ('助人为乐', 3.0, '主动帮助同学或老师'),
  ('迟到', -1.0, '上课迟到'),
  ('午休安静', 1.0, '午休期间保持安静'),
  ('卫生优秀', 2.0, '个人卫生或包干区整洁'),
  ('小组合作', 2.0, '小组活动中积极合作'),
  ('书写规范', 1.0, '作业书写工整规范'),
];

const _surnames = <String>[
  '王', '李', '张', '刘', '陈', '杨', '赵', '黄', '周', '吴',
  '徐', '孙', '胡', '朱', '高', '林', '何', '郭', '马', '罗',
];
const _givenNames = <String>[
  '子涵', '梓轩', '雨桐', '思远', '欣怡', '浩然', '一诺', '可馨', '明哲', '诗琪',
  '俊熙', '梦瑶', '宇轩', '佳怡', '晨曦', '若曦', '嘉豪', '语嫣', '天佑', '静怡',
];

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();

  final targetDir = Platform.environment['GLASS_PERF_DB_DIR'] ?? '';
  if (targetDir.isEmpty) {
    stderr.writeln('请先设置 GLASS_PERF_DB_DIR 指向 profile 产物的 data 目录');
    exitCode = 2;
    return;
  }
  final dir = Directory(targetDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  for (final name in ['score.db', 'score.db-wal', 'score.db-shm']) {
    final file = File('$targetDir${Platform.pathSeparator}$name');
    if (file.existsSync()) file.deleteSync();
  }

  // ignore: invalid_use_of_visible_for_testing_member
  DatabaseHelper.dbDirOverride = targetDir;
  DatabaseHelper.initializeFfi();
  final db = await DatabaseHelper.instance.database;
  final helper = DatabaseHelper.instance;
  final random = Random(20261220);

  // 8 个小组、每组 6 人，共 48 名学生。
  final groupIds = <int>[];
  for (var g = 1; g <= 8; g++) {
    groupIds.add(await helper.insertGroup({'name': '第$g组'}));
  }
  final studentIds = <int>[];
  for (var i = 0; i < 48; i++) {
    final name = '${_surnames[i % _surnames.length]}'
        '${_givenNames[(i * 7 + i ~/ 20) % _givenNames.length]}';
    studentIds.add(await helper.insertStudent({
      'name': '$name$i',
      'student_number': '2026${(i + 1).toString().padLeft(4, '0')}',
      'group_id': groupIds[i % groupIds.length],
    }));
  }

  // 10 个常用评分项。
  final itemIds = <int>[];
  for (final (name, score, desc) in _itemDefs) {
    itemIds.add(await helper.insertScoreItem({
      'name': name,
      'default_score': score,
      'description': desc,
    }));
  }

  // 300 条评分记录，时间分布在最近约 40 天内，保证列表可滚动。
  final now = DateTime.now();
  final records = <Map<String, dynamic>>[];
  for (var i = 0; i < 300; i++) {
    final item = i % _itemDefs.length;
    final studentId = studentIds[random.nextInt(studentIds.length)];
    final time = now.subtract(
      Duration(hours: i * 3 + random.nextInt(2), minutes: random.nextInt(59)),
    );
    records.add({
      'target_type': 'student',
      'target_id': studentId,
      'score': _itemDefs[item].$2,
      'reason': _itemDefs[item].$1,
      'score_item_id': itemIds[item],
      'custom_name': null,
      'create_time': time.toIso8601String(),
      'period': 1,
    });
  }
  await helper.batchInsertScoreRecords(records);

  // 临时解锁码 000000（utf8 字节的十六进制）。只写进这份隔离演示库。
  await helper.setSetting('pin_hash', '303030303030');

  final counts = await Future.wait([
    db.rawQuery('SELECT COUNT(*) AS c FROM groups'),
    db.rawQuery('SELECT COUNT(*) AS c FROM students'),
    db.rawQuery('SELECT COUNT(*) AS c FROM score_items'),
    db.rawQuery('SELECT COUNT(*) AS c FROM score_records'),
  ]);
  stdout.writeln(
    '演示库已写入 $targetDir：'
    'groups=${counts[0].first['c']} students=${counts[1].first['c']} '
    'score_items=${counts[2].first['c']} score_records=${counts[3].first['c']}',
  );
  await db.close();
}

// 「同步是开的、变更捕获却被关着」必须自愈。
//
// 这个组合在真机上是会出现的：回放远端事件前要先关掉捕获（防回声），
// 如果进程正好在这一刻被强杀（或断电），库里就留下 enabled='0'，
// 而同步设置仍是开的。之后**每一次记分都不再被记账、也永远传不出去**，
// 界面上一切看起来正常——属于半年后才发现「另一台机器少了一学期记录」
// 的那类问题。
import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/services/sync/sync_config_store.dart';
import 'package:class_score/services/sync/sync_models.dart';
import 'package:class_score/services/sync/sync_repository.dart';
import 'package:class_score/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('class_score_heal_');
    DatabaseHelper.dbDirOverride = dir.path;
    await DatabaseHelper.instance.reloadAll();
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    SyncService.instance.invalidateConfig();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('回放结束后，捕获开关按「同步是否开启」恢复，而不是按临时值恢复', () async {
    SyncConfigStore.useDpapi = false;
    SyncConfigStore.fileOverride = '${dir.path}/sync_config.json';
    await SyncConfigStore.instance.save(
      const SyncConfig(
        endpoint: 'http://127.0.0.1:1',
        bucket: 'b',
        region: 'auto',
        prefix: '',
        pathStyle: true,
        accessKey: 'ak',
        secretKey: 'sk',
        spaceId: 'class_score',
      ),
    );
    addTearDown(() => SyncConfigStore.fileOverride = null);

    // 现场：同步是开的，但捕获开关关着（模拟回放途中被强杀）。
    await SyncConfigStore.instance.setEnabled(true);
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);

    // 回放一批什么都不含的事件：这一步会关掉捕获再恢复。
    await SyncRepository.instance.applyBatch(
      SyncBatch(seq: 1, sourceDevice: 'devA', originTime: 1, events: const []),
    );

    expect(
      await DatabaseHelper.instance.isSyncCaptureEnabled(),
      isTrue,
      reason: '同步是开的时候，回放结束后捕获必须回到开的状态',
    );
  });

  test('同步每次开始前会校正捕获开关', () async {
    // 这条不需要联网：syncNow 在真正发请求前就会先校正开关，
    // 然后因为端点不可达而失败——失败与我们关心的事情无关。
    SyncConfigStore.useDpapi = false;
    SyncConfigStore.fileOverride = '${dir.path}/sync_config.json';
    await SyncConfigStore.instance.save(
      const SyncConfig(
        endpoint: 'http://127.0.0.1:1',
        bucket: 'b',
        region: 'auto',
        prefix: '',
        pathStyle: true,
        accessKey: 'ak',
        secretKey: 'sk',
        spaceId: 'class_score',
      ),
    );
    addTearDown(() => SyncConfigStore.fileOverride = null);
    await SyncConfigStore.instance.setEnabled(true);
    await DatabaseHelper.instance.setSyncCaptureEnabled(false);
    SyncService.instance.invalidateConfig();

    await SyncService.instance.syncNow().timeout(
      const Duration(seconds: 20),
      onTimeout: () {},
    );

    expect(
      await DatabaseHelper.instance.isSyncCaptureEnabled(),
      isTrue,
      reason: '同步开启时必须自动把被关掉的捕获恢复起来',
    );
  });
}

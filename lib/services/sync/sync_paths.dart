import 'sync_models.dart';

/// 对象键的拼装规则。
///
/// 单独抽出（纯函数）的原因：多端同步最容易出错的地方之一就是「两台机器
/// 算出的键不一样」，而这种错误在运行时只表现为「找不到远端数据」。
/// 做成纯函数就能直接单测。
class SyncPaths {
  SyncPaths(this.config);

  final SyncConfig config;

  /// 同步数据的根目录。
  ///
  /// 固定再加一层 class_score-sync/：同一个桶里可能还放别的东西，
  /// 前缀配错时也更容易一眼看出。
  String get root {
    final raw = config.prefix
        .trim()
        .replaceAll(RegExp(r'^/+'), '')
        .replaceAll(RegExp(r'/+$'), '');
    return raw.isEmpty
        ? 'class_score-sync/${config.spaceId}/'
        : '$raw/class_score-sync/${config.spaceId}/';
  }

  String get metaKey => '${root}meta/latest.json';

  String get journalPrefix => '${root}journal/';

  String get snapshotPrefix => '${root}snapshots/';

  /// journal 游标键：固定 12 位补零，保证 ListObjects 的字典序 == seq 顺序。
  String journalKey(int seq) =>
      '$journalPrefix${seq.toString().padLeft(12, '0')}.json';

  String journalDataKey(int seq) =>
      '$journalPrefix${seq.toString().padLeft(12, '0')}.db';

  String snapshotKey(String deviceId, String ulid, {bool manifest = true}) =>
      '$snapshotPrefix$deviceId--$ulid.${manifest ? 'json' : 'db'}';

  /// 从对象键里取回序列号；不是 journal 文件时返回 null。
  static int? seqOf(String key) {
    final match = RegExp(r'/(\d{12})\.json$').firstMatch(key);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// 从快照对象键里取回设备号。
  static String? deviceOf(String key) {
    final match = RegExp(
      r'/([a-z0-9]+)--[A-Za-z0-9]+\.(json|db)$',
    ).firstMatch(key);
    return match?.group(1);
  }
}

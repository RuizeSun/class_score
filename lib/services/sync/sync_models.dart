import 'dart:convert';

/// 多端同步的数据模型。
///
/// 这里是纯数据 + 纯逻辑（无 IO、无数据库），因此可以直接单测。

/// 同步配置里除凭据以外的部分。
///
/// 凭据（accessKey / secretKey）**不放在这里**，由
/// `SyncConfigStore` 用 DPAPI 单独加密存储；本对象只携带
/// 「可以出现在日志与界面里」的字段。
class SyncConfig {
  const SyncConfig({
    required this.endpoint,
    required this.bucket,
    required this.region,
    required this.prefix,
    required this.pathStyle,
    required this.accessKey,
    required this.secretKey,
    required this.spaceId,
  });

  /// 形如 `https://s3.us-east-1.amazonaws.com` 或 `http://192.168.1.9:9000`。
  final String endpoint;
  final String bucket;

  /// 区域；MinIO / R2 常常是 `auto` / `us-east-1`。
  final String region;

  /// 桶内前缀（可空）。实际对象键还会再拼一层 `class_score-sync/`。
  final String prefix;

  /// true 表示 `endpoint/bucket/key` 的路径风格（MinIO 常用）；
  /// false 表示 `bucket.endpoint/key` 的虚拟主机风格（AWS 常用）。
  final bool pathStyle;

  final String accessKey;
  final String secretKey;

  /// 同步空间标识：同一个桶里可以放多份互不相干的班级数据。
  final String spaceId;

  SyncConfig copyWith({
    String? endpoint,
    String? bucket,
    String? region,
    String? prefix,
    bool? pathStyle,
    String? accessKey,
    String? secretKey,
    String? spaceId,
  }) {
    return SyncConfig(
      endpoint: endpoint ?? this.endpoint,
      bucket: bucket ?? this.bucket,
      region: region ?? this.region,
      prefix: prefix ?? this.prefix,
      pathStyle: pathStyle ?? this.pathStyle,
      accessKey: accessKey ?? this.accessKey,
      secretKey: secretKey ?? this.secretKey,
      spaceId: spaceId ?? this.spaceId,
    );
  }

  bool get isComplete =>
      endpoint.trim().isNotEmpty &&
      bucket.trim().isNotEmpty &&
      accessKey.trim().isNotEmpty &&
      secretKey.isNotEmpty;

  /// 界面展示用：凭据一律掩码。
  String get endpointLabel {
    final uri = Uri.tryParse(endpoint);
    return uri == null || uri.host.isEmpty ? endpoint : uri.authority;
  }

  String get maskedAccessKey {
    if (accessKey.length <= 4) return '****';
    return '${accessKey.substring(0, 4)}****${accessKey.substring(accessKey.length - 2)}';
  }

  /// 序列化（含凭据）：**只在交给 DPAPI 加密之前使用**，不要落明文。
  String encodeSecret() => jsonEncode({
    'endpoint': endpoint,
    'bucket': bucket,
    'region': region,
    'prefix': prefix,
    'pathStyle': pathStyle,
    'accessKey': accessKey,
    'secretKey': secretKey,
    'spaceId': spaceId,
  });

  static SyncConfig decodeSecret(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return SyncConfig(
      endpoint: (map['endpoint'] as String?) ?? '',
      bucket: (map['bucket'] as String?) ?? '',
      region: (map['region'] as String?) ?? 'us-east-1',
      prefix: (map['prefix'] as String?) ?? '',
      pathStyle: (map['pathStyle'] as bool?) ?? true,
      accessKey: (map['accessKey'] as String?) ?? '',
      secretKey: (map['secretKey'] as String?) ?? '',
      spaceId: (map['spaceId'] as String?) ?? defaultSpaceId,
    );
  }

  static const String defaultSpaceId = 'class_score';

  @override
  String toString() =>
      'SyncConfig($endpointLabel/$bucket/$spaceId, pathStyle=$pathStyle)';
}

/// 变更日志里的事件类型。
class SyncOp {
  static const String insert = 'insert';
  static const String update = 'update';
  static const String delete = 'delete';

  static int priority(String op) => op == delete ? 2 : (op == update ? 1 : 0);
}

/// 一条待发布 / 待应用的变更。
class SyncEvent {
  SyncEvent({
    required this.table,
    required this.uid,
    required this.op,
    this.row,
  });

  final String table;
  final String uid;
  final String op;

  /// 变更后的整行；delete 时为 null（远端只需要一个墓碑）。
  final Map<String, Object?>? row;

  Map<String, Object?> toJson() => {
    't': table,
    'uid': uid,
    'op': op,
    if (row != null) 'row': row,
  };

  static SyncEvent? fromJson(Map<String, dynamic> json) {
    final table = json['t'];
    final uid = json['uid'];
    final op = json['op'];
    if (table is! String || uid is! String || op is! String) return null;
    final row = json['row'];
    return SyncEvent(
      table: table,
      uid: uid,
      op: op,
      row: row is Map ? Map<String, Object?>.from(row) : null,
    );
  }
}

/// 一个 journal 批次：一次发布 = 一个 seq = 一批事件。
class SyncBatch {
  SyncBatch({
    required this.seq,
    required this.sourceDevice,
    required this.originTime,
    required this.events,
    this.appVersion = '',
    this.dbVersion = 0,
    this.settings = const {},
  });

  final int seq;
  final String sourceDevice;
  final int originTime;
  final List<SyncEvent> events;
  final String appVersion;
  final int dbVersion;

  /// 需要跨机一致的「计分规则」设置（不是设备偏好）。
  ///
  /// 只带这几个键：初始分与小组算法决定统计口径，两台机器不一致会让同一份
  /// 数据算出不同总分。窗口位置、玻璃档位、更新源这些属于设备偏好，必须
  /// 各管各的，同步过去只会让用户莫名其妙的设置被别人改掉。
  final Map<String, String> settings;

  Map<String, Object?> toJson() => {
    'format': format,
    'seq': seq,
    'sourceDevice': sourceDevice,
    'originTime': originTime,
    'appVersion': appVersion,
    'dbVersion': dbVersion,
    'events': events.map((e) => e.toJson()).toList(),
    if (settings.isNotEmpty) 'settings': settings,
  };

  static const int format = 1;

  static SyncBatch? fromJson(Map<String, dynamic> json) {
    final seq = json['seq'];
    if (seq is! int) return null;
    final rawEvents = json['events'];
    final events = <SyncEvent>[];
    if (rawEvents is List) {
      for (final item in rawEvents) {
        if (item is! Map) continue;
        final event = SyncEvent.fromJson(Map<String, dynamic>.from(item));
        if (event != null) events.add(event);
      }
    }
    return SyncBatch(
      seq: seq,
      sourceDevice: (json['sourceDevice'] as String?) ?? '',
      originTime: (json['originTime'] as int?) ?? 0,
      events: events,
      appVersion: (json['appVersion'] as String?) ?? '',
      dbVersion: (json['dbVersion'] as int?) ?? 0,
      settings: {
        if (json['settings'] is Map)
          for (final entry in (json['settings'] as Map).entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
      },
    );
  }

  /// 跨机必须一致的设置键（计分口径）。
  static const List<String> syncedSettingKeys = [
    'student_initial_score',
    'group_initial_score',
    'group_score_mode',
  ];
}

/// 快照清单（与 `.db` 同目录，同名不同后缀）。
class SnapshotManifest {
  SnapshotManifest({
    required this.deviceId,
    required this.seq,
    required this.createdAt,
    required this.dbBytes,
    required this.sha256,
    required this.appVersion,
    required this.dbVersion,
  });

  final String deviceId;

  /// 快照对应的水位线：快照里的数据「已经包含 seq 及之前的所有变更」。
  final int seq;
  final int createdAt;
  final int dbBytes;
  final String sha256;
  final String appVersion;
  final int dbVersion;

  Map<String, Object?> toJson() => {
    'format': 1,
    'deviceId': deviceId,
    'seq': seq,
    'createdAt': createdAt,
    'dbBytes': dbBytes,
    'sha256': sha256,
    'appVersion': appVersion,
    'dbVersion': dbVersion,
  };

  static SnapshotManifest? fromJson(Map<String, dynamic> json) {
    final seq = json['seq'];
    if (seq is! int) return null;
    return SnapshotManifest(
      deviceId: (json['deviceId'] as String?) ?? '',
      seq: seq,
      createdAt: (json['createdAt'] as int?) ?? 0,
      dbBytes: (json['dbBytes'] as int?) ?? 0,
      sha256: (json['sha256'] as String?) ?? '',
      appVersion: (json['appVersion'] as String?) ?? '',
      dbVersion: (json['dbVersion'] as int?) ?? 0,
    );
  }
}

/// 远端最近一次状态的指针（`meta/latest.json`）。
class SyncPointer {
  SyncPointer({
    required this.seq,
    this.snapshotKey,
    this.snapshotSeq = 0,
    this.updatedAt = 0,
    this.appVersion = '',
  });

  /// 云端已发布到的最大 seq。
  final int seq;
  final String? snapshotKey;

  /// 该快照包含到哪个 seq 为止。
  final int snapshotSeq;
  final int updatedAt;
  final String appVersion;

  Map<String, Object?> toJson() => {
    'format': 1,
    'seq': seq,
    'snapshotKey': snapshotKey,
    'snapshotSeq': snapshotSeq,
    'updatedAt': updatedAt,
    'appVersion': appVersion,
  };

  static SyncPointer? fromJson(Map<String, dynamic> json) {
    final seq = json['seq'];
    if (seq is! int) return null;
    return SyncPointer(
      seq: seq,
      snapshotKey: json['snapshotKey'] as String?,
      snapshotSeq: (json['snapshotSeq'] as int?) ?? 0,
      updatedAt: (json['updatedAt'] as int?) ?? 0,
      appVersion: (json['appVersion'] as String?) ?? '',
    );
  }
}

/// 同步阶段：界面只依赖这个枚举 + 一条消息。
enum SyncPhase { disabled, idle, syncing, needsAttention, error }

/// 同步的对外状态（界面直接渲染它）。
class SyncState {
  const SyncState({
    this.phase = SyncPhase.disabled,
    this.message = '',
    this.lastSyncAt,
    this.pendingCount = 0,
    this.lastError,
    this.lastAppliedSeq = 0,
    this.lastPublishedSeq = 0,
    this.remoteSeq = 0,
  });

  final SyncPhase phase;

  /// 一句人话，例如「已同步」「离线，稍后自动重试」。
  final String message;
  final DateTime? lastSyncAt;
  final int pendingCount;

  /// 最近一次失败原因（原样展示，不要吞成「网络错误」）。
  final String? lastError;
  final int lastAppliedSeq;
  final int lastPublishedSeq;
  final int remoteSeq;

  SyncState copyWith({
    SyncPhase? phase,
    String? message,
    DateTime? lastSyncAt,
    int? pendingCount,
    String? lastError,
    bool clearError = false,
    int? lastAppliedSeq,
    int? lastPublishedSeq,
    int? remoteSeq,
  }) {
    return SyncState(
      phase: phase ?? this.phase,
      message: message ?? this.message,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      pendingCount: pendingCount ?? this.pendingCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
      lastAppliedSeq: lastAppliedSeq ?? this.lastAppliedSeq,
      lastPublishedSeq: lastPublishedSeq ?? this.lastPublishedSeq,
      remoteSeq: remoteSeq ?? this.remoteSeq,
    );
  }

  /// 状态行的短文案（设置页顶部只显示这一行）。
  String get summary {
    switch (phase) {
      case SyncPhase.disabled:
        return '同步已关闭，数据只保存在本机';
      case SyncPhase.syncing:
        return message.isEmpty ? '正在同步…' : message;
      case SyncPhase.error:
        return lastError == null ? '同步失败' : '同步失败：$lastError';
      case SyncPhase.needsAttention:
        return message.isEmpty ? '有冲突需要选择' : message;
      case SyncPhase.idle:
        if (lastSyncAt == null) return '等待首次同步';
        final diff = DateTime.now().difference(lastSyncAt!);
        if (diff.inMinutes < 1) return '刚刚同步';
        if (diff.inHours < 1) return '${diff.inMinutes} 分钟前同步';
        if (diff.inDays < 1) return '${diff.inHours} 小时前同步';
        return '${diff.inDays} 天前同步';
    }
  }
}

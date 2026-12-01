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

/// 把待发布事件切成若干批。
///
/// 独立成纯函数（无 IO）是为了能单测边界：一批最多 [maxEvents] 条、
/// 最多 [maxBytes] 字节（单条超限时允许该批只剩这一条，否则会死循环）。
///
/// 一次先把所有批切好、再逐批上传，而不是边传边切：只有这样界面才能显示
/// 「第 3/12 批」——知道还剩几批，才分得清「在慢慢传」和「卡住了」。
/// 切批本身是纯内存计算，代价可以忽略。
List<List<SyncEvent>> chunkSyncEvents(
  List<SyncEvent> events, {
  int maxEvents = 400,
  int maxBytes = 512 * 1024,
}) {
  final chunks = <List<SyncEvent>>[];
  var current = <SyncEvent>[];
  var bytes = 0;
  for (final event in events) {
    final size = jsonEncode(event.toJson()).length;
    if (current.isNotEmpty &&
        (current.length >= maxEvents || bytes + size > maxBytes)) {
      chunks.add(current);
      current = <SyncEvent>[];
      bytes = 0;
    }
    current.add(event);
    bytes += size;
  }
  if (current.isNotEmpty) chunks.add(current);
  return chunks;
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
    this.epoch = '',
  });

  /// 云端已发布到的最大 seq。
  final int seq;
  final String? snapshotKey;

  /// 云端「世代」标识。
  ///
  /// 解决的是这样一个问题：两台设备共用一个桶，其中一台把自己的数据整个
  /// 换掉（或另一台选择了「仅保留本机」），云端内容与老成员脑子里的认知
  /// 就完全对不上了。光看 seq 判不出来——seq 只增不减，换了内容也可能
  /// 恰好接着往下编号。
  ///
  /// 所以每次「换掉云端内容」都换一个新 epoch。设备把见过的 epoch 记在
  /// sync_meta.bound_epoch 里，**不一致就无条件停下来问用户**，而不是
  /// 闷头继续同步。
  final String epoch;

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
    'epoch': epoch,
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
      // 老版本写出的指针没有 epoch：留空串，由调用方按「本机也没记录」
      // 的规则处理，不要把「没有这个字段」当成「世代变了」。
      epoch: (json['epoch'] as String?) ?? '',
    );
  }
}

/// 同步阶段：界面只依赖这个枚举 + 一条消息。
///
/// [needsAttention] 统一表达「这件事机器不能替用户决定」：首次接入要选
/// 保留哪一端、云端世代变了要重新选、落后太多要恢复。界面据
/// [SyncState.decision] 决定摆哪几个按钮，不要靠猜文案。
enum SyncPhase { disabled, idle, syncing, needsAttention, error }

/// 需要用户拿主意的是哪一类问题。
enum SyncDecision {
  /// 没有待决策事项。
  none,

  /// 首次接入：本机有数据、云端也有别人的数据，必须选保留哪一端。
  firstJoin,

  /// 云端世代变了（别人重置了云端，或本机选了「仅保留本机」而其他设备
  /// 还没跟上）：本机记着的 epoch 与云端对不上，继续同步会互相覆盖。
  epochChanged,
}

/// 一次同步内部的细分进度。
///
/// 为什么要它：首同步（几万条历史）与增量同步都可能跑十几秒到几分钟，
/// 只有「正在同步…」一个转圈图案时，用户分不清「在慢慢传」和「卡死了」。
/// 这里把「第几批 / 共几批」显式报出来，界面画一条进度条即可判断。
///
/// 约定：[total] <= 0 表示「这一步的工作量事先不知道」（例如生成快照），
/// 界面此时画不确定进度；[done] 单调不减，进度条不会往回跳。
class SyncProgress {
  const SyncProgress({
    required this.label,
    required this.done,
    required this.total,
  });

  /// 一句人话，例如「正在上传 3/12 批」。
  final String label;

  /// 已完成的小步数。
  final int done;

  /// 小步总数；<= 0 表示未知。
  final int total;

  /// 已知总量时的进度（0~1）；未知时返回 null（界面画不确定进度）。
  double? get fraction {
    if (total <= 0) return null;
    return (done / total).clamp(0.0, 1.0);
  }

  /// 百分比文案（未知总量时为空串）。
  String get percentLabel {
    final value = fraction;
    return value == null ? '' : '${(value * 100).round()}%';
  }

  @override
  String toString() => 'SyncProgress($label, $done/$total)';
}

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
    this.progress,
    this.decision = SyncDecision.none,
    this.remoteSummary = '',
    this.skippedCount = 0,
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

  /// 当前这一步的细分进度（仅 [SyncPhase.syncing] 时非空）。
  final SyncProgress? progress;

  /// 需要用户选择的是哪一类问题（仅 [SyncPhase.needsAttention] 时有意义）。
  final SyncDecision decision;

  /// 云端现状的一句话摘要（多少学生/记录、最后更新于何时、来自哪台设备），
  /// 摆在选项旁边，让用户不是"闭眼选一个"。
  final String remoteSummary;

  /// 上一批里有多少条**未能应用**（学号撞车等）。
  ///
  /// 不是错误、也不阻塞同步，但必须让用户知道，否则「怎么少了几条」会变成
  /// 一个查不出来的悬案。
  final int skippedCount;

  /// 是否应该显示进度条：同步中且有进度对象。
  bool get showsProgress => phase == SyncPhase.syncing && progress != null;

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
    SyncProgress? progress,
    bool clearProgress = false,
    SyncDecision? decision,
    String? remoteSummary,
    int? skippedCount,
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
      progress: clearProgress ? null : (progress ?? this.progress),
      decision: decision ?? this.decision,
      remoteSummary: remoteSummary ?? this.remoteSummary,
      skippedCount: skippedCount ?? this.skippedCount,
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
        final skipped = skippedCount > 0 ? '（$skippedCount 条未能应用）' : '';
        if (lastSyncAt == null) return '等待首次同步$skipped';
        final diff = DateTime.now().difference(lastSyncAt!);
        if (diff.inMinutes < 1) return '刚刚同步$skipped';
        if (diff.inHours < 1) return '${diff.inMinutes} 分钟前同步$skipped';
        if (diff.inDays < 1) return '${diff.inHours} 小时前同步$skipped';
        return '${diff.inDays} 天前同步$skipped';
    }
  }
}

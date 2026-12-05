# 同步产物审计脚本

对 class_score 的 S3 兼容对象存储做**只读**备份与核验。全部脚本只发 List / Get，
不含任何写操作，可安全地对生产桶运行。

## 凭据

**不要写进仓库。** 从环境变量或仓库根目录的 `sync_probe.json` 读取
（后者已在 `.gitignore` 中）：

    export S3_ENDPOINT=https://...      # 必填
    export S3_ACCESS_KEY=...            # 必填
    export S3_SECRET_KEY=...            # 必填
    export S3_BUCKET=...                # 必填
    export S3_REGION=...                # 选填，默认 us-east-1

`sync_probe.json` 格式（字段名同环境变量）：

    {"endpoint": "...", "accessKey": "...", "secretKey": "...", "bucket": "...", "region": "..."}

## 用法

    # 1. 先看一眼桶里有什么
    python scripts/sync_audit/sync_list.py [前缀]

    # 2. 全量下载到本地并生成 sha256 清单
    python scripts/sync_audit/sync_backup.py <备份目标目录>

    # 3. 离线核对备份（不联网）
    python scripts/sync_audit/verify_backup.py <备份目录> [空间名，默认 class_score]

## verify_backup 查什么

1. 本地文件 sha256 / 大小与清单一致 —— 备份本身没坏
2. journal 的 `.db` / `.json` 一一配对、seq 连续
3. 每段写入顺序：`.db` 必须早于 `.json`（清单是提交点）
4. meta 指针与快照清单交叉校验（sha256 / 字节数 / epoch）
5. 快照库 `integrity_check`
6. journal 段来源设备统计 —— 判断跨设备是否被真实验证过

## 判读口径

- **只有一台设备出现在来源设备统计里**，说明双端同步、冲突处理尚未被真实环境验证，
  只有单测覆盖。别把「单端同步成功」当成「同步功能没问题」。
- 对象 ETag 是 MD5，但 ListObjectsV2 的 XML 里引号会被转义成 `&#34;`，
  比对前要剥掉，否则会误判成「全都不一致」。

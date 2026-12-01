# HANDOFF — class_score

## 元信息

- Flutter **fvm 3.47.9**（.fvmrc 与 CI 两处同步）；仅 Windows，其余平台目录是脚手架残留。
- 版本：1.6.4 本地待发；1.6.3=5e60676、1.6.2=8591727（已发版）。
- last_verified：2026-12-01，同步三选一 + 逐条容错；test 331 全过、analyze 无新增（57 条既有）、**未提交未发版**。

## 一句话

Flutter(Windows) 班级量化评分桌面应用：学生/分组/评分项/记录存本地 SQLite，PIN+USB 解锁，统计图表，另有多窗口（课表胶囊/悬浮球/托盘）、多端同步、自动更新。

## 目录地图

- `lib/main.dart` 入口 + Provider 注册 + 托盘/浮窗接线 + `_beginStartup`
- `lib/pages/{core,dashboard,score,analysis,settings,student,desktop_bar}`
- `lib/providers/` 7 个 ChangeNotifier；`lib/models/` 手写 toMap/fromMap
- `lib/database/database_helper.dart` 库版本 **11**，设置存 app_settings
- `lib/services/` 窗口/托盘/天气/备份/导入/更新/heavy_compute/sync；`lib/widgets/` glass_*；`windows/runner/` 原生 C++；`test/` 331 例

## 核心链路

`main()` 先判浮窗引擎（是则只跑 DesktopBarWindow、不读库）→ WindowService.setup → runApp → AppEntry → HomePage 4 Tab（PageView）。库在 exe 同级 `data/score.db`。浮窗：DesktopScheduleProvider → toBarPayload → desktop_bar_channel.cpp。

## 依赖与网络

provider / sqflite_common_ffi / fl_chart,csv,excel,file_picker / window_manager,desktop_multi_window,win32。HTTP 一律 `dart:io HttpClient`（无 dio）。

- **检查更新必须多源**：Gitee 清单 → GitHub API → `releases.atom`，逐个试并把每源真实原因带到界面，勿吞成「网络错误」。
- **客户端绝不调 Gitee API**（匿名必 403）：只读 `raw/update/latest.json` 与带 tag 的附件；Gitee 无滚动 latest 路径。
- 更新源偏好存 `update_source_preference` / `update_last_good_provider`，靠 `bindSettings` 接线。
- CI `mirror-gitee` **不许加 continue-on-error**（会把失败显示成绿色）；PowerShell 变量后紧跟冒号必须写 `${tag}`；该脚本保持纯 ASCII；latest.json 写无 BOM。

## 性能红线（勿回退）

- 备份 `createBackup`：`VACUUM INTO` + 3 分钟节流 + 单飞；破坏性操作 `force:true`。勿改回关库复制整库。
- **玻璃 blur 只给「底下真有东西」的面**：成排控件用 `denseGlassButtonSettings`（blur:0，其余视觉参数不变）；只有状态栏胶囊、下拉浮层、解锁卡片、同步浮窗用完整 blur。**frost 必须保留 6**——归零不省性能，还会让玻璃裂成两层、拖动错位。
- 课表进度条用 `PaintProgressBar`，勿用 `AnimatedFractionallySizedBox`（写进布局约束，每秒重排整条课表）。
- U 盘：Win32 枚举（`GetLogicalDrives`+`GetDriveType`），勿逐个 `Directory.exists()` 探 26 个盘符；密钥比对读内存 `_usbKeys`，未登记密钥时整拍 return。
- `_reloadAfterScoreMutation` 只 notify 一次；评分页用 `context.select`，勿 watch 整个 ScoreProvider。
- 桌面条 `_recompute` 按 `_renderSignature` 去重，**新增渲染字段必须加进签名**。
- 仪表盘 `getScoreRecords` 支持日期/limit + `_loadGeneration` 防并发。

## 计算与 UI 分离（勿回退）

- 重活走 `heavy_compute.dart`（Excel/CSV/整库 JSON/sha256）；**单条 SQL 不要走**（isolate 比省下的更贵）。
- **备份分层**：纯新增 → `scheduleBackup()`；**会丢/改旧数据**（删学生/组/评分项/记录、永久删回收站、切周期、恢复归档）→ 必须 `await createBackup(force:true)`；普通修改 → `createBackup()`。退出前必须 `flushPendingBackup`。
- 启动路径设置用 `getSettings(keys)` 一次 IN 查询。
- 加载态统一 `loading_state.dart`；「加载中」与「真的没数据」必须是两种呈现；不确定进度条不加载时**完全不构建**（透明也照跑帧）。
- Tab 页 `AutomaticKeepAliveClientMixin` + `super.build(context)`；长列表用 `context.select`，勿在 tile 的 map 里 watch。

## 稳定性与数据安全红线

- **Flutter 钉 3.47.9**：3.50.x 在课表浮窗路径必现 `0xc0000005`；CI 改回 channel stable 会带病发版。
- 库打不开**只对「坏库」自愈**（NOTADB 26 / CORRUPT 11 / malformed）：留档 `score.db.broken-*` → 试最近 `backups/*.db`（integrity_check）→ 兜底空库。**被占用/只读/无权限一律 rethrow，绝不改名换库**。替换前后删 -wal/-shm/-journal。
- 启动不允许停在转圈：`_beginStartup` 包 try/catch 落到 `_StartupErrorPage`；新增 Provider 的 init 必须留在这层。
- `restoreBackup`：先校验 → 留档 → 替换 → 失败回滚。`archivePrevious:true` 时旧库存成 `discarded-*` 且**不受 50 份上限清理**。
- `importFromJson` 整段一个事务，勿改回「先逐表 delete 再逐行 insert」。
- `app_settings.value` 读出一律 `toString()` 降级。

## 多端同步（S3 兼容）

- 本机 SQLite 仍是唯一数据源；无服务端、无常驻连接。代码 `services/sync/`，UI `settings/sync_settings_view.dart`。
- **变更捕获用触发器**（`_createV11Tables`/`_createSyncTriggersFor`，仅 `enabled='1'` 时动作）：勿改成三十个写方法各自记账；只记事件不记行内容（不依赖 json1）。
- **身份**：`sync_entity_index` 存「行号 → 随机 uid」，新建一律让 SQLite 分配本地 id；外键发布翻 `*_uid`、回放翻回行号，翻不到先落 0。
- **传输**：`journal/<补零 seq>.db` + 同名 `.json`（清单=提交点），写入固定 .db→.json；拉取必须 seq 连续。
- **发布上界先取**：`readPending().cutoffId`，只删 `id<=cutoff`（上传几十秒里用户还在记分）。
- **首同步发全量**：buildSeedEvents → 推数据 → 拍快照 → 写指针。
- **epoch 世代**：`SyncPointer.epoch` ↔ `sync_meta.sync_bound_epoch`。判据只能是「两边都非空且不相等」——老指针无该字段退回空串，用 `!=` 就拦会让升级用户首次同步被无端拦住。世代不同必须停在 needsAttention：seq 只增不减，「云端被换掉」与「我还落后」在 seq 上一样，处置却相反。写指针/拍快照都要带回 epoch。
- **首次接入三选一**：`SyncState.decision`（firstJoin/epochChanged）决定按钮。仅保留云端 `keepRemote`（archivePrevious + disable）；仅保留本机 `keepLocal`（立新 epoch + pulled_seq 置为当前指针 seq + 全量重播）；合并 `mergeRemote`（`_pull(ignoreEpoch:true)` 后 push）。**文案提到的每个出口都必须有真按钮**——曾提示写两个、界面只给一个，点立即同步即死循环。
- **逐条容错**：`applyBatch` 每条事件一个 SAVEPOINT。`students.student_number` 有唯一索引且两端自动学号都从 1 起，必然撞车；旧实现整批回滚 → kPulledSeq 不推进 → **永久卡 error 不自愈**。现在撞学号改号重试（事务内 MAX+1），改不了的（如 `schedule_adjustment.date`）写 `sync_conflict` 留痕跳过，`lastSkippedEvents` 进 summary。
- 冲突：本地对该行有**未发布**改动时保留本地 + 留痕，绝不静默覆盖。
- 进度：`_report()` 按「批/段」上报，`total<=0` 画不确定；**所有出口必须 `clearProgress:true`**；UI 用指纹 + setState 收敛。
- S3 两坑：查询串**键和值都编码后再排序**；`_send` 必须在 `close()` 前读完响应体。`S3Client` 复用同一个 HttpClient。
- 范围：8 张业务表 + 三个计分口径设置；**不同步** usb_keys/pin/窗口位置/玻璃档位。
- 凭据：DPAPI 存 `app_settings.sync_config`；导出 AES-256-GCM + PBKDF2(12 万次)，**口令错与文件损坏合并成同一条提示**。
- uid 用「时间戳 + 自增序号 + 随机数」；**批量写必须用 insert 返回值计数**（曾因相撞 + ignore 静默丢 2.8 万行）。
- journal 留最近 2000 段。规模基线：60 组/1800 学生/12 万记录，首推 40~90s，日常写入 0.2~0.4ms/条。

## 任务导航

- 加 Tab：`pages/` 新建 → `home_page.dart` 的 `_pages` 与 destinations。
- 加设置子页：`settings_hub_page.dart` section 枚举 + 入口。
- 二级整屏页：Navigator.push（Tab 内页面不可 push）。
- 查询页联动：`externalFilter`/`onClearExternalFilter`，手动改下拉走 `_releaseLinkedFilterIfChanged`。
- 改状态：`providers/`，新 Provider 需在 `main.dart` 注册。
- 改模型：`models/` + `database_helper` 的 `_onCreate`，`_onUpgrade` 加迁移且 version 递增（当前 11）。
- 按钮用 `glass_buttons.dart`（GlassActionButton/GlassIconAction/GlassIconFrame），选择控件用 `glass_controls.dart`；不要直接用 Material 的按钮/开关。
- 原生通道：`windows/runner/*.cpp`，Dart 侧常量在 `services/desktop_window_service.dart`。
- 退出：`app_quit.cpp QuitApplicationNow()`，勿改 `window_manager.destroy()`（5.8s vs 0.14s）。
- 打包：`fvm flutter build windows --release`；CI 由 commit 以 `build: <版本号>` 开头推 main 触发。**未获授权严禁发版**。
- AI 选学生：`ai_roster_capture_page` → `ai_roster_process_page`（规则）→ `AiRosterService.recognize` → `roster_matcher` 本地编号归一匹配；配置存 `ai_roster_settings`。

# HANDOFF — class_score

## 元信息

- Flutter **fvm 3.47.9**（.fvmrc 与 CI 两处同步）；仅 Windows，其余平台目录是脚手架残留。版本 1.7.0 本地待发；1.6.4=338f3e2、1.6.3=5e60676（已发）。
- last_verified：2026-12-02，多端同步实机双实例联调通过（首同步/换机接入/增量回传/删除传播）+ 删除学生不再留孤儿 + PIN 键盘输入；test 369 全过、analyze 零 error。

## 一句话

Flutter(Windows) 班级量化评分桌面应用：学生/分组/评分项/记录存本地 SQLite，PIN+USB 解锁，图表，多窗口（课表胶囊/悬浮球/托盘）、多端同步、自动更新。

## 目录地图

- `lib/main.dart` 入口 + Provider 注册 + 托盘/浮窗接线 + `_beginStartup`；`lib/pages/{core,dashboard,score,analysis,settings,student,desktop_bar}`；`lib/providers/` 7 个 ChangeNotifier；`lib/models/` 手写 toMap/fromMap；`lib/database/database_helper.dart` 库版本 **11**，设置存 app_settings
- `lib/services/` 窗口/托盘/天气/备份/导入/更新/heavy_compute/sync；`lib/widgets/` glass_*；`windows/runner/` C++；`test/` 369 例

## 核心链路

`main()` 先判浮窗引擎（是则只跑 DesktopBarWindow、不读库）→ WindowService.setup → runApp → AppEntry → HomePage 4 Tab。库在 exe 同级 `data/score.db`。浮窗：DesktopScheduleProvider → toBarPayload → desktop_bar_channel.cpp。

## 依赖与网络

provider / sqflite_common_ffi / fl_chart,csv,excel,file_picker / window_manager,desktop_multi_window,win32。HTTP 一律 `dart:io HttpClient`（无 dio）。

- **检查更新必须多源**：Gitee 清单 → GitHub API → `releases.atom`，逐源试并把真实原因带到界面。**客户端绝不调 Gitee API**（匿名必 403），只读 `raw/update/latest.json`。偏好存 `update_source_preference`/`update_last_good_provider`。
- CI `mirror-gitee` **不许加 continue-on-error**；PowerShell 变量后紧跟冒号写 `${tag}`；脚本纯 ASCII。

## 性能红线（勿回退）

- 备份：`VACUUM INTO` + 3 分钟节流 + 单飞；破坏性操作 `force:true`。
- **玻璃 blur 只给「底下真有东西」的面**：成排控件用 `denseGlassButtonSettings`（blur:0）；只有状态栏胶囊、下拉浮层、解锁卡片、同步浮窗用完整 blur。**frost 必须保留 6**——归零不省性能，还会让玻璃裂两层。课表进度条用 `PaintProgressBar`。U 盘用 Win32 枚举（`GetLogicalDrives`+`GetDriveType`），密钥比对读内存 `_usbKeys`。

- `_reloadAfterScoreMutation` 只 notify 一次；评分页 `context.select`；桌面条按 `_renderSignature` 去重（**新增字段必须加进签名**）。

## 计算与 UI 分离（勿回退）

- 重活走 `heavy_compute.dart`（Excel/CSV/JSON/sha256）；**单条 SQL 不走**。
- **备份分层**：纯新增 → `scheduleBackup()`；**会丢/改旧数据** → `await createBackup(force:true)`；普通修改 → `createBackup()`。退出前 `flushPendingBackup`。
- 启动路径设置用 `getSettings(keys)` 一次 IN；加载态统一 `loading_state.dart`，`「加载中」`与「真的没数据」两种呈现；不确定进度条不加载时**不构建**。Tab 页 `AutomaticKeepAliveClientMixin` + `super.build(context)`。

## 稳定性与数据安全红线

- **Flutter 钉 3.47.9**：3.50.x 在课表浮窗路径必现 `0xc0000005`。
- 库打不开**只对坏库自愈**（NOTADB 26 / CORRUPT 11 / malformed）：留档 `broken-*` → 试最近备份 → 兜底空库。**被占用/只读/无权限一律 rethrow，绝不改名换库**；替换前后删 -wal/-shm/-journal。启动不许停在转圈：`_beginStartup` 包 try/catch 落 `_StartupErrorPage`，新增 Provider 的 init 留在这层。
- `restoreBackup`：先校验 → 留档 → 替换 → 失败回滚。`archivePrevious:true` 时旧库存成 `discarded-*` 且**不受 50 份上限清理**。`importFromJson` 整段一个事务；`app_settings.value` 读出一律 `toString()` 降级。
## 多端同步（S3 兼容）

- 本机 SQLite 唯一数据源；无服务端、无常驻连接。代码 `services/sync/`，UI `settings/sync_settings_view.dart`。
- **变更捕获用触发器**（仅 `enabled='1'` 时动作）：勿改成三十个写方法各自记账。
- **身份**：`sync_entity_index` 存「行号 → 随机 uid」，新建让 SQLite 分配 id；外键发布翻 `*_uid`、回放翻回行号，翻不到落 0。
- **传输**：`journal/<补零 seq>.db` + 同名 `.json`（清单=提交点），写序固定 .db→.json；拉取必须 seq 连续。
- **发布上界先取**：`readPending().cutoffId`，只删 `id<=cutoff`。首同步发全量：buildSeedEvents → 推 → 快照 → 写指针。
- **epoch 世代**：`SyncPointer.epoch` ↔ `sync_meta.sync_bound_epoch`。世代不同必须停 needsAttention：seq 只增不减，「被换掉」与「我还落后」在 seq 上一样、处置相反；写指针/拍快照都要带回 epoch。
- **首次接入三选一**：`keepRemote`（archivePrevious + disable）/ `keepLocal`（立新 epoch + pulled_seq 置为指针 seq + 全量重播）/ `mergeRemote`（`_pull(ignoreEpoch:true)` 后 push）。**文案提到的每个出口都必须有真按钮**——曾提示写两个、只给一个，点立即同步即死循环。
- **逐条容错**：`applyBatch` 每条事件一个 SAVEPOINT。`student_number` 唯一且两端学号都从 1 起必然撞车；旧实现整批回滚 → kPulledSeq 不推进 → 永久卡 error。现在改号重试（事务内 MAX+1），改不了的留痕跳过；本地对该行有**未发布**改动时保留本地 + 留痕。
- **冲突可逐条处理**（`sync/sync_conflict.dart` + `settings/sync_conflict_view.dart`）。三条出口弄反就是静默丢数据：`keepLocal` **不能清本地变更日志**（否则修改永远传不出去）；`keepRemote` **必须清**；`keepBoth` 要把云端落到原记录 + 本地另起新行 + **手动补待发布日志**（捕获此时是关的）。新 uid = `原uid+"~copy"`（**不带设备号**）→ 两端幂等；随机 uid 会同步成四条。差异必须**渲染成人话**（外键翻名字、列名翻中文、只列不同字段）；`resolveConflict` 事务里**绝不能调 DatabaseHelper**（同连接死锁）。
- 进度：`_report()` 按「批/段」上报，`total<=0` 画不确定；**所有出口必须 `clearProgress:true`**。小库首同步 <2s 进度条会一闪而过，待补「已上传/已拉取 N 条」结果行。
- S3 两坑：查询串**键和值都编码后再排序**；`_send` 必须在 `close()` 前读完响应体。
- 范围：8 张业务表 + 三个计分口径；**不同步** usb_keys/pin/窗口位置/玻璃档位。凭据 DPAPI 存 `app_settings.sync_config`；导出 AES-GCM + PBKDF2(12 万次)，**口令错与文件损坏合并成一条提示**。
- uid =「时间戳+序号+随机数」；**批量写必须用 insert 返回值计数**（曾因相撞 + ignore 静默丢 2.8 万行）。journal 留 2000 段。基线：60 组/1800 学生/12 万记录，首推 40~90s。

### 实际使用下的安全性质（勿回退）

- **写对象一律「不存在才写」**（If-None-Match: *）：两台机同开同步会算出同一 seq，直接 PUT 静默覆盖对方整批且无报错。撞车换 seq 重试，清单才是提交点。
- **收尾不能盖掉 needsAttention**：`syncNow` 结尾无条件发 idle 会抹掉三选一（无按钮、看着"已同步"但数据未动）；`mergeRemote` 同理。
- **世代判据必须是「两边都非空且不相等」**，少 `localEpoch.isNotEmpty` 会让新设备首同步一个字节都拉不下来。
- **回放期间关捕获是临时的**，恢复按「同步是否开启」：强杀会留 enabled='0'，之后记分静默不记账；`syncNow`/`init` 每次校正。
- **远端删除要尊重本地未发布改动**；本机刚删的行不能被对端旧 insert 复活。
- **删学生/删小组必须连记录一起处理**：`deleteStudent(s)` 与 `deleteGroup` 会把该学生的评分记录**归档进回收站**再删行。以前只 `DELETE FROM students`，留下的 `score_records.target_id` 是孤儿；单机看不见，**开同步后会被正常上传、对端回放时 uid 翻不到行号就落 0**，两端理解不一致。**不要改回直接删 students 行**，也**不要**为此打开 `PRAGMA foreign_keys`（会改变全库删除语义）。
- **多入口共用一把具名锁** `_lockOwner`，`heldLock` 让「仅保留云端→恢复」不自锁；落库后重载节流（2s + flush）；种子一次读全 uid 缓存（逐行查询是首同步卡住主因）。
- 配置文件体积/迭代上限（1MB / 400 万次）；`headObject` 读 Content-Length；状态栏图标只展开面板。

## 任务导航

- 加 Tab：`pages/` 新建 → `home_page.dart` 的 `_pages`/destinations；查询页联动用 `externalFilter`/`onClearExternalFilter`。
- 加设置子页：`settings_hub_page.dart` 的枚举 + 副标题 + 标题 + 构建四处都加（switch 穷举）；页内跳转用静态钩子（`SyncSettingsView.openConflicts`）。
- 改状态：`providers/`，新 Provider 在 `main.dart` 注册。改模型：`models/` + `_onCreate` + `_onUpgrade` 迁移且 version 递增（当前 11）。
- 按钮用 `glass_buttons.dart`，选择控件用 `glass_controls.dart`；勿直接用 Material 按钮/开关。
- 原生通道：`windows/runner/*.cpp`，Dart 侧常量在 `services/desktop_window_service.dart`。退出用 `app_quit.cpp QuitApplicationNow()`，勿改 `window_manager.destroy()`（5.8s vs 0.14s）。
- 打包：`fvm flutter build windows --release`；CI 由 commit 以 `build: <版本号>` 开头推 main。**未获授权严禁发版**。
- AI 选学生：`ai_roster_capture_page` → `ai_roster_process_page` → `AiRosterService.recognize` → `roster_matcher`；配置存 `ai_roster_settings`。

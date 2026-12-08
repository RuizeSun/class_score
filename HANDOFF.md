# HANDOFF — class_score

## 元信息

- last_verified：2026-12-08，**非玻璃卡顿五项 + 库版本 13**（①榜单改 `ListView.builder` 懒加载：1800 人首帧 6.5s→93ms；②`InlineLoadingBar` 加 `RepaintBoundary`：320ms 内内容重绘 20→0；③评分页学生卡实例缓存：120 人点选 41.8→26.9ms；④两处「看不见的页面不许查库」门禁；⑤批量写改 `db.batch()`：批量记 60 人 166→15ms。v13 给 `score_records` 补两条索引：学生总分聚合 51→25ms、小组 55→29ms、「最近 N 条」16→0ms。`flutter analyze lib test` 47 条 0 error、`flutter test` 434 条（433 过 + 1 跳过）全绿；升级路径在真实 v11 快照副本上实测：8 张业务表逐行不变、integrity ok、幂等、建索引失败整体回滚、`EXPLAIN QUERY PLAN` 确认索引真被用上。**1.7.4 已发**（commit f0dffbc、tag 1.7.4；CI run 48088595787 的 build-windows + mirror-gitee 双 success；release.zip 13,910,196 B、sha256 `f50f5f86…73e7` 与 .sha256 附件 / Gitee latest.json 三方一致，Gitee 资产 Content-Length 同值）。此前：2026-12-07 自动更新安装脚本加固（重试 6 次 / 失败回滚并重启 / 快照覆盖 data 程序文件 / 超时 kill 脚本 / 失败也留日志）；2026-12-06 v12 升级路径实测 + 1.7.2 发版核验（CI run 47667240764 双 success）。

## 一句话

Flutter(Windows) 班级量化评分桌面应用：数据存本地 SQLite，PIN+USB 解锁，图表，多窗口（课表胶囊/悬浮球/托盘）、多端同步、自动更新。

## 目录地图

- `lib/main.dart` 入口/Provider 注册/托盘浮窗/`_beginStartup`；`lib/pages/{core,dashboard,score,analysis,settings,student,desktop_bar}`；`lib/providers/` 7 个 ChangeNotifier；`lib/models/` 手写 toMap/fromMap；`database_helper.dart` 库版本 **13**，设置存 app_settings
- `lib/services/` 窗口/托盘/天气/备份/导入/更新/heavy_compute/sync/trusted_roots；`lib/widgets/` glass_*；`windows/runner/` C++；`test/` 434 例（433 过 + 1 跳过）

## 核心链路

`main()` 先判浮窗引擎（是则只跑 DesktopBarWindow、不读库）→ WindowService.setup → runApp → AppEntry → HomePage 4 Tab。库在 exe 同级 `data/score.db`。浮窗：DesktopScheduleProvider → toBarPayload → `desktop_bar_channel.cpp`。

## 依赖与网络

sqflite_common_ffi / fl_chart,csv,excel,file_picker / window_manager,desktop_multi_window,win32。HTTP 一律 `dart:io HttpClient`（无 dio）。

- **检查更新必须多源**：Gitee 清单 → GitHub API → `releases.atom`，逐源试并把真实原因带到界面。**客户端绝不调 Gitee API**（匿名必 403），只读 `raw/update/latest.json`。偏好存 `update_source_preference`/`update_last_good_provider`。
- CI `mirror-gitee` **不许加 continue-on-error**；PowerShell 变量后紧跟冒号写 `${tag}`；脚本纯 ASCII。
- **TLS 信任**：`dart:io` 在 Windows 只信系统根库（`security_context_win.cc`，不看 Mozilla）；一体机根库旧 → 浏览器能开、程序 `HandshakeException`。失败时用 `trusted_roots.dart`（`assets/cacert.pem`）**只重试一次**。文案走 `describeHandshake`（`message` 恒为 "Handshake error in client"，真因在 `osError.message`）并附对方证书。**别改成放过任意证书**（`badCertificateCallback` 只抄证书，return false）。

## 性能红线（勿回退）

- 备份：`VACUUM INTO` + 3 分钟节流 + 单飞；破坏性操作 `force:true`。
- **玻璃 blur 只给「底下真有东西」的面**：成排控件用 `denseGlassButtonSettings`（blur:0）；只有状态栏胶囊、下拉浮层、解锁卡片、同步浮窗用完整 blur。**frost 必须保留 6**（归零不省性能，还会让玻璃裂两层）。课表进度条用 `PaintProgressBar`。U 盘用 Win32 `GetLogicalDrives`+`GetDriveType`，密钥比对读内存 `_usbKeys`。

- `_reloadAfterScoreMutation` 只 notify 一次；评分页 `context.select`；桌面条按 `_renderSignature` 去重（**新增字段必须加进签名**）。
- **看不见的页面不许查库**（2026-12-08，勿回退）：仪表盘 `DashboardPage.visible`（HomePage `_dashboardVisible`）与「查询」Tab `ScoreProvider.setAnalysisVisible`（`_queryVisible`）。不可见时记分只置脏标记（`_reloadPending` / `_analysisStale`）并 notify，切回时补一次（`refreshAnalysisIfStale()`）；两者都在**切换动画结束后**才放开刷新，别让查库和滑动抢帧。记分从 10~11 次往返降到只写库。
- **批量写一律用 `db.batch()`**，别在 `transaction` 里逐条 `txn.insert`：每条操作 = 一次跨 isolate 消息（批量记 60 人曾 166ms，改后 15ms）。触发器逐条捕获行为不变（`test/batch_write_test.dart` 守）。

## 计算与 UI 分离（勿回退）

- 重活走 `heavy_compute.dart`（Excel/CSV/JSON/sha256）；**单条 SQL 不走**。
- **备份分层**：纯新增 → `scheduleBackup()`；**会丢/改旧数据** → `await createBackup(force:true)`；普通修改 → `createBackup()`。退出前 `flushPendingBackup`。
- 启动路径设置用 `getSettings(keys)` 一次 IN；加载态统一 `loading_state.dart`（区分「加载中」与「真的没数据」）；不确定进度条不加载时**不构建**。Tab 页 `AutomaticKeepAliveClientMixin` + `super.build`。

## 稳定性与数据安全红线

- **Flutter 钉 3.47.9**：3.50.x 在课表浮窗必现 `0xc0000005`。
- 库打不开**只对坏库自愈**（NOTADB 26 / CORRUPT 11 / malformed）：留档 `broken-*` → 试最近备份 → 兜底空库。**被占用/只读/无权限一律 rethrow，绝不改名换库**；替换前后删 -wal/-shm/-journal。启动不许停在转圈：`_beginStartup` 包 try/catch 落 `_StartupErrorPage`，新增 Provider 的 init 留这层。
- **迁移加列/建索引失败必须抛错**：v12 给 `score_record_logs`/`score_record_archives` 加 uid 列时，ALTER 异常若被吞，版本照样升、列却缺，之后每条引用该列的 SQL 都报 no such column。加列后逐列校验，缺列就抛 → sqflite 回滚整个 onUpgrade 事务 → 库停在旧版原样（只抛错，不改名不换库）。**v13 建索引同理**：建完回查 `sqlite_master`，缺一条就抛。实测见 `test/upgrade_path_test.dart`（含 `EXPLAIN QUERY PLAN` 断言索引真被用上）。
- `restoreBackup`：校验 → 留档 → 替换 → 失败回滚。`archivePrevious:true` 时旧库存成 `discarded-*` 且**不受 50 份上限清理**。`importFromJson` 整段一个事务；`app_settings.value` 一律 `toString()` 降级。
- **自动更新安装脚本（`_updaterScript`，独立 PowerShell 进程）四条红线**（2026-12-07 一体机「更新完仍是旧版」定位）：①覆盖失败（exe 被旧进程/杀软占用）必须**重试 6 次**，仍失败就回滚并重启旧版——不能直接 throw 把目录留在「新 app.so+旧 exe」的半新半旧状态（应用再也起不来）；②**catch 分支也要回滚+重启应用+复制日志出去**；③快照必须覆盖 `data/` 下**程序文件**（app.so/icudtl.dat/flutter_assets），只排除 `data/score.db` 与 `backups/`，否则回滚会让 Dart 与原生版本错配；④Dart 侧轮询超时（30 秒）后**必须 `helperProcess.kill()`**，否则脚本变孤儿、等主进程退出后自己换文件（用户点了「取消更新」后关应用反而弹出新版本）。守卫 `test/update_helper_script_test.dart`（7 条：纯 ASCII / 无 `'''` / 有重试 / catch 回滚重启 / 快照覆盖 data / 有 kill / 有 -LogCopy）。解压阶段要给 onStage 文案。
## 多端同步（S3 兼容）

- 本机 SQLite 唯一数据源；无服务端、无常驻连接。代码 `services/sync/`，UI `sync_settings_view.dart`。
- **变更捕获用触发器**（仅 `enabled='1'` 时动），勿改成写方法各自记账。
- **身份**：`sync_entity_index` 存「行号 → 随机 uid」，新建让 SQLite 分配 id；外键发布翻 `*_uid`、回放翻回行号，翻不到落 0。
- **传输**：`journal/<补零 seq>.db` + 同名 `.json`（清单=提交点），写序固定 .db→.json；拉取必须 seq 连续。
- **发布上界先取** `readPending().cutoffId`，只删 `id<=cutoff`。首同步：buildSeedEvents → 推 → 快照 → 写指针。
- **epoch**：`SyncPointer.epoch` ↔ `sync_meta.sync_bound_epoch`。世代不同必须停 needsAttention（seq 只增不减，「被换掉」与「我还落后」一样、处置相反）；写指针/拍快照都要带回 epoch。
- **首次接入三选一**：`keepRemote`(archivePrevious+disable) / `keepLocal`(立新 epoch+pulled_seq 置指针 seq+全量重播) / `mergeRemote`(`_pull(ignoreEpoch:true)` 后 push)。**文案提到的每个出口都必须有真按钮**（曾写两个只给一个 → 死循环）。
- **逐条容错**：`applyBatch` 每条事件一个 SAVEPOINT。学号唯一且两端都从 1 起必然撞车，改号重试（事务内 MAX+1），改不了留痕跳过；本地有**未发布**改动时保留本地+留痕。整批回滚会让 kPulledSeq 卡住。
- **冲突逐条处理**（`sync/sync_conflict.dart`+`sync_conflict_view.dart`）。三条出口弄反就静默丢数据：`keepLocal` **不能清本地变更日志**；`keepRemote` **必须清**；`keepBoth` 云端落原记录+本地另起新行+**手动补待发布日志**。新 uid=`原uid+"~copy"`（**不带设备号**）。差异**渲染成人话**；`resolveConflict` 事务里**绝不能调 DatabaseHelper**（死锁）。
- 进度：`_report()` 按「批/段」上报，`total<=0` 画不确定；**所有出口必须 `clearProgress:true`**。
- S3 两坑：查询串**键值都编码后排序**；`_send` 必须在 `close()` 前读完响应体。
- 范围：8 张业务表+三个计分口径；**不同步** usb_keys/pin/窗口位置/玻璃档位。凭据 DPAPI 存 `sync_config`；导出 AES-GCM+PBKDF2(12 万次)，**口令错与损坏合并一条提示**。
- uid=「时间戳+序号+随机数」；**批量写必须用 insert 返回值计数**（曾相撞+ignore 静默丢 2.8 万行）。journal 留 2000 段；基线 60 组/1800 学生/12 万记录首推 40~90s。

### 实际使用下的安全性质（勿回退）

- **写对象一律「不存在才写」**（If-None-Match: *）：两台机同开会算出同一 seq，直接 PUT 静默覆盖对方整批且无报错。撞车换 seq 重试。
- **收尾不能盖掉 needsAttention**：`syncNow` 结尾发 idle 会抹掉三选一（看着"已同步"但数据未动）。
- **世代判据必须是「两边都非空且不相等」**，少 `localEpoch.isNotEmpty` 会让新设备首同步一字节都拉不下来。
- **回放期间关捕获是临时的**，恢复按「同步是否开启」：强杀会留 enabled='0'，之后记分静默不记账；`syncNow`/`init` 校正。
- **远端删除要尊重本地未发布改动**；本机刚删的行不能被对端旧 insert 复活。
- **删学生/删小组必须连记录一起处理**：`deleteStudent(s)`/`deleteGroup` 把该学生评分记录**归档进回收站**再删行。只 `DELETE FROM students` 会留 `target_id` 孤儿，**开同步后被上传、对端回放 uid 翻不到行号落 0**。**不要改回直接删 students 行**，也**不要**为此打开 `PRAGMA foreign_keys`。
- **多入口共用具名锁** `_lockOwner`，`heldLock` 让「仅保留云端→恢复」不自锁；落库后重载节流（2s+flush）；种子一次读全 uid 缓存（逐行查是首同步卡住主因）。
- 配置文件 1MB/400 万次上限；`headObject` 读 Content-Length。

## 任务导航

- 加 Tab：`pages/` 新建 → `home_page.dart` 的 `_pages`/destinations；查询页联动用 `externalFilter`/`onClearExternalFilter`。
- 加设置子页：`settings_hub_page.dart` 枚举/副标题/标题/构建四处都加（switch 穷举）；页内跳转用静态钩子。
- 改状态：`providers/`，新 Provider 在 `main.dart` 注册。改模型：`models/` + `_onCreate`/`_onUpgrade` 且 version 递增（当前 13）。
- 按钮用 `glass_buttons.dart`，选择控件用 `glass_controls.dart`；勿直接用 Material 按钮/开关。
- **设置页一律液态玻璃**：分组 `SettingsGroupCard`/表单 `SettingsPanelCard`（`pages/settings/settings_glass.dart`），行用 `GlassListTile`/`GlassSwitchTile`/`GlassCheckboxTile`/`GlassRadioTile`，弹窗 `GlassDialog.show`/`confirmSettings`/`showGlassPanel`，单选 `GlassMenu`（非 `SimpleDialog`），提示 `showSettingsMessage`（非 `SnackBar`）。**禁止** `ListTile`/`AlertDialog`/`SimpleDialog`/`SwitchListTile`/`TextButton`/`Card`/`Divider`/`AppBar`/`showSnackBar`——`test/settings_material_free_test.dart` 报红。
- 实心卡（`GlassSurfaceStyle.solid`）里的玻璃按钮必须包一层 `GlassOnSolid`，否则 `GlassButton` 会退化成纯色填充（debug 下还会打印 warn）。
- 溢出菜单用 `GlassMenu`+`overlayGlassSettings`+**`platformViewBackdrop: true`**，**不要 `PopupMenuButton`**（Material 会自画深色 elevation 阴影）。`platformViewBackdrop` 不能省：Windows Impeller 下默认走 BlendGroup，浮层整体不绘制、只剩空玻璃（`flutter test` 发现不了，须真机跑）。
- **下拉框 `GlassDropdownField` 保持 `MenuAnchor`+`GlassContainer`**（`MenuStyle` 的 `backgroundColor`/`shadowColor` 置透明、`elevation: 0`）。曾改 `GlassPopover`，用户真机看后要求「回滚下拉框的改动」，别改回去、别加开场动画。
- 原生通道：`windows/runner/*.cpp`，Dart 常量在 `desktop_window_service.dart`。退出用 `app_quit.cpp QuitApplicationNow()`，勿用 `window_manager.destroy()`（5.8s vs 0.14s）。
- 打包：`fvm flutter build windows --release`；CI 由 commit `build: <版本号>` 推 main。**未获授权严禁发版**。
- AI 选学生：`ai_roster_capture_page` → `ai_roster_process_page` → `AiRosterService.recognize` → `roster_matcher`；配置存 `ai_roster_settings`。

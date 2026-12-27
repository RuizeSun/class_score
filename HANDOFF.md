# HANDOFF — class_score

## 元信息

- last_verified：2026-12-27，**1.7.10 已发版**（tag 1.7.10，pubspec 1.7.10+36，库版本 13）；工作区有未提交的 1.8.0 更新导览改动（CHANGELOG 已写 `## 1.8.0`，未发版）。
- 许可证：GPL-3.0-or-later（根 LICENSE 为 GNU GPLv3 全文；发布 zip 随附 LICENSE；third_party/liquid_glass_widgets 仍为 MIT）。
- 测试基线：`flutter test` **567 passed / 1 skipped**；`flutter analyze` 0 error / 0 warning（38 条 info）。
- 代码优先于本文；改完必须更新对应条目并把全文压在 6 千字符内（.clinerules）。

## 发版（须用户明确要求）

- pubspec 版本与 build 各 +1 → 按组分别提交 → 单独 commit 首行 `build: <版本>` 只动 pubspec → push main → CI 打 tag 发 Release（release.zip + .sha256）并镜像 Gitee（update 分支 latest.json）。只有 `build:` 开头触发。
- 核验：两个 job success；tag 指向 release commit；asset digest 与 .sha256 附件一致；Gitee latest.json 的 version/sha256/size 与资产 Content-Length 一致。PS 5.1 取 GitHub 附件用 `curl.exe -sSL`。
- 1.7.10：build-windows success，但 mirror-gitee 首次上传 release.zip 时 curl 55 连接重置（`Failed to upload release.zip to Gitee`）→ `scripts/mirror-to-gitee.ps1` 上传改 4 次退避重试 + 失败后回查附件列表避免重复上传（commit `3d38c78`）；用 workflow_dispatch 传 `mirror_version=1.7.10` 补跑成功（run 51095489609），GitHub/Gitee sha256=830c4128…、size=13876617 一致。
- Flutter 钉 3.47.9（.fvmrc 与 .github/workflows/flutter.yml 同步）。3.50.x 在桌面课表浮窗必现 0xc0000005。
- CI 在打 tag 前失败且 tag 不存在：`git commit --allow-empty -m 'build: x.y.z'` 重触发，不改 pubspec。CI 缺 unzip 的 tar 垫片见 workflow（heredoc 会撑坏 YAML，用字符串数组拼）。

## 主导航（底部合并胶囊栏）

- 浮层：HomePage Stack + Positioned(bottom:0)，内容加 `railSpace=88`。GlassContainer 胶囊 radius 28（高 56/2）、inset 16、0xE6FFFFFF+2% 主色、frost 18/0.62、blur 8、rimShade 0、rimLight 1、edgeAbsorption 0、bodyMode clear。**禁止叠 `_BarHairline`**。选中胶囊 76×34 superellipse r17；导航项横排 icon20+gap5+text12。
- 拖动跟手用库 `teleportEpoch`（不用 VelocitySpringBuilder.animateTo）；`active` 与 `dragging` 分开；越界用 `OffsetResistanceExtension.withResistance(.01)`，**禁自造 sqrt**；轨道 Stack `clipBehavior: Clip.none`。
- 锁只有一枚 `LockToggleAction`（bar_icon_action.dart）：闭锁红=已锁定，开锁绿=已解锁。旧侧栏 home_nav_rail.dart 与 _useMergedBottomBar 已删。守卫 test/home_bottom_bar_test.dart。

## 设置页选择行

- 变形源必须是行尾 0×0 锚点（Transform.translate 下移行高/2 + morphFromZero:true），**不是整行**；锚点留在 trailing 的 Row 里，不能把整行包 Stack（会破坏 GlassGroupedSection 分隔线缩进）。守卫 test/settings_choice_row_test.dart（4 条）。

## 顶部留白

- 四个 Tab 首个内容块统一 `appPageTopPadding=28`（app_theme.dart）；新 Tab 必须用常量。

## 解锁面板

- 错误提示固定占位（12 间距+18 高）只换文字不动版；别加按需显隐改变高度的内容。X 用 `GlassCloseIcon`（CustomPainter 对称圆头线）。守卫 test/unlock_layout_stability_test.dart、test/glass_close_icon_test.dart。

## 本地修补玻璃库 third_party/liquid_glass_widgets（1.19.0 完整副本）

- 三处 LOCAL PATCH：`stretch.dart`（按压/松手 smooth 弹簧）、`adaptive_glass.dart`（blur=0 不被 frost 抬升）、`lightweight_liquid_glass.dart`（blur=0 仍 push ContainerLayer 修按压错位）。**升级库必须重打三处**并跑 test/glass_press_motion_test.dart、test/glass_perf_guard_test.dart。轻玻璃 blur=0 但 frost 保留 6。
- 性能探针仅 `--dart-define=GLASS_PERF_PROBE=true` 的 profile 构建生效，勿进发布包。VM 显存 256MB 会 0xC0000409，需 ≥1GB。报告 docs/glass_perf_baseline.md、docs/glass_perf_vm_baseline.md。
- 不可见页不查库（_dashboardVisible/_queryVisible）；学生卡实例缓存 _cardCache + 宽度缓存（listEquals）。

## 自动更新

- `_updaterScript` 独立 PowerShell；退出走 `TrayService.quitNow()`→TerminateProcess（不能 exit(0)）；复制重试 15 次退避 2s，按字节校验并比 ProductVersion 与 TargetVersion；失败写 data/update_result.txt 启动读一次删。
- 快照/复制/回滚只按 payload 清单；`data/score.db*`、`data/backups`、`backups` 永不进快照/复制/回滚；TargetVersion 传 `update.latestVersion`。
- 加固：解压/快照三级降级、等旧进程 30s、快照重试 12 次/回滚逐文件 5 次、VERIFY 全 payload 大小比对、路径按 Get-Item 长路径截取（8.3 短名坑）。
- 守卫 test/update_helper_script_test.dart（16 条）、test/update_extract_test.dart。TLS 内置根，不得信任任意证书。
- **≤1.7.8 的一体机仍带旧更新器**：须手动覆盖 1.7.9+ 的 release.zip（保留 data\）一次。

## 更新导览与 UpdateLog（1.8.0，未发版）

- 唯一数据源：根 `CHANGELOG.md`（pubspec assets 声明，打包进应用）。格式 `## 版本 · 日期` / `### Feat · 新功能` 分组 / `- 条目`（可续行）。发版前在顶部加当前版本段；CI `Verify UpdateLog`（`scripts/extract-release-notes.ps1`）缺段即失败，Gitee 历史补跑回退旧文案。GitHub Release 用 `--notes-file`；Gitee Release body（复用已有 Release 时 PATCH）与 latest.json `notes` 取同一段。
- 应用内：`update_log.dart`（解析/区间/提取）、`update_guide_service.dart`（触发）、`pages/settings/update_guide_dialog.dart`（面板；设置页分隔线用 `GlassDivider`）、`widgets/update_log_view.dart`（分组视图，发现新版本弹窗共用）。`main.dart` 淡入后先弹导览、再串行自动更新检查（探针构建跳过）。
- 触发：升级后首次启动弹一次。来源优先 `data/update_from.txt`（更新器覆盖前读旧 exe 版本、校验通过后写、回滚删）→ `last_run_version` → 老用户无记录（启动前 db 已存在）只展示当前版本。同版本/降级/全新安装/无日志不弹；展示后 `markGuideShown` 才写 last_run_version。区间 `(from, current]` 全部有日志版本，新→旧；≤1.7.10 旧更新器不写 update_from。
- 测试：`update_log_test`、`update_guide_service_test`、`update_guide_dialog_test`、`update_release_notes_test`；`update_helper_script_test` 增 update_from 断言。

## 单实例守卫（1.7.9）

- `windows/runner/single_instance.cpp`：命名互斥量按安装目录 FNV64（长路径+小写）；重复启动激活同 exe 主窗口（含最小化/隐藏/离屏拉回），等主实例 8s 可接管；日志 data/single_instance.log。守卫 test/single_instance_test.dart（9 条）。最小化场景去 VM 测。

## 数据与设置（1.7.6~1.7.9）

- 库版本 13。破坏性操作前 `await createBackup(force:true)`，拿不到快照抛错中止；重置全部设置**不清备份**；滚动清理只删 `backup_*`；导出 .db 可导入 .db（restoreBackup archivePrevious:true 留 discarded-*），JSON 导入保留 id；清除评分同时清回收站与历史；重置数据库保留 app_settings/PIN/USB。
- 设置页分项无 subtitle，说明进 `SettingsHelpCard` 折叠；设置页禁裸 ListTile/AlertDialog/SnackBar，用 settings_glass.dart / glass_controls / GlassOnSolid / showAppToast。行控件固定整数行高 65。
- 删除评分记录进回收站 7 天 + toast 撤销（test/delete_undo_test.dart）；全站弹窗 GlassDialog / showGlassPanel。
- 迁移加列/建索引失败必须抛错回滚（逐列/回查 sqlite_master）；改 schema 用真实旧库副本测 test/upgrade_path_test.dart，**现网版本 v12→13 排第一**。

## 同步与备份

- 身份 sync_entity_index（行号↔uid）；变更捕获靠触发器（sync_meta.enabled=1）；journal=<seq>.db+.json；凭据 DPAPI。冲突 keepLocal/keepRemote/keepBoth（keepLocal 不清本地日志，keepRemote 必清，keepBoth 新 uid=原+"~copy"）；epoch 两边非空且不等；If-None-Match:*，撞 seq 重试 8 次；applyBatch 逐条 SAVEPOINT，学号撞车取 MAX+1 改号重试，schedule_adjustment.date 冲突留痕跳过。云端审计 scripts/sync_audit/。
- 备份 VACUUM INTO，3 分钟节流、留 50 份；scheduleBackup 延后不阻塞，退出前 flushPendingBackup。

## 评分页

- 1.7.10：`_submit` 包 try/catch/finally，异常或返回 0 条时复位 `_loading`、保留输入与已选学生并提示失败；成功才清空。守卫 test/score_submit_failure_test.dart（3 条）。

## 待办 / 待验收

- 一体机手动覆盖 1.7.9+ 后验证自动更新；单实例守卫与底栏观感真机验收。
- 1.8.0（本次改动）：更新导览 + CHANGELOG/Release 更新日志。后续候选：评分后保留已选学生、记录管理日期/关键词筛选、同步合并差异预览、定时自动备份、快捷键、按筛选导出。

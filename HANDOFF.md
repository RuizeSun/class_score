# HANDOFF — class_score

## 元信息

- last_verified：2026-12-21，**1.7.8 已发版**（commit `7288c25`，pubspec 1.7.8+34，库版本 13）。工作区含未提交的 2026-12-21 自动更新短名路径修复与健壮性加固（见「自动更新安装器」）以及单实例守卫（见「单实例守卫」）。
- 测试基线：`flutter test` **523 passed / 1 skipped**；`flutter analyze` 0 error（46 条 info/warning）。
- 工作区另含未提交的 2026-12-21 单实例守卫（见「单实例守卫」）。

## 主导航（底部合并胶囊栏）

- 形制：`[☁] [主页 评分 查询] [🔑|🔒]` 三块 Expanded 等分，导航居中、两侧结构性相等；左侧只放同步状态，右侧是 USB 密钥（仅已解锁）+ 唯一的锁按钮。
- 它是**浮层**：HomePage 用 Stack + Positioned(bottom:0)，内容加 `railSpace = 88` 内边距——玻璃背后必须有内容可折射，否则是块白板。
- 参数：GlassContainer 胶囊（radius 28 = 高/2，高 56，inset 16，0xE6FFFFFF + 2% 主色，frost 18/0.62，blur 8，rimShade 0、rimLight 1、edgeAbsorption 0、bodyMode clear，阴影沿用 ios26 预设单层）。**禁止再叠 `_BarHairline` 自绘描边**：它与着色器轮廓错开会分层；Standard 档 `bottomDarken`/ambientDarken 会造成栏内上下不同色，clear 可关闭。选中胶囊 76×34（superellipse r17，主色 20%，无透镜）。导航项图标+文字**横排**（icon 20 + gap 5 + text 12）。
- 拖动跟手：**必须用库的 `teleportEpoch`**，不能靠 `VelocitySpringBuilder` 的 animateTo——拖动中每帧目标都在变，弹簧永远追不上（表现为胶囊一格不动、松手瞬跳）。`active`（按住/拖动）与 `dragging`（真正拖动）拆成两个参数，瞬时定位只在 dragging 时启用，否则点击切换没有滑过动画。
- 越界弹性用 `OffsetResistanceExtension.withResistance`（resistance .01，GlassTabBar 内部同款）；**禁止自造 sqrt 公式**（曾双重重取反：向左拖胶囊向右跑、松手选错项）。槽位映射：界内线性，越界走库阻尼曲线。
- 轨道 Stack 显式 `clipBehavior: Clip.none`，否则橡皮筋过冲的胶囊被平直切断。
- 锁只有一枚 `LockToggleAction`（`bar_icon_action.dart`），状态与动作二合一：闭锁红=已锁定点击解锁，开锁绿=已解锁点击上锁；不要再加第二枚状态锁。文字交给 tooltip。
- 测试 `test/home_bottom_bar_test.dart`（16 条）。旧侧栏 `home_nav_rail.dart` 与 `_useMergedBottomBar` 开关已于 2026-12-18 连同 `test/home_nav_rail_test.dart` 一起删除。

## 设置页选择行（SettingsChoiceRow）

- **变形源必须是行尾一个 0×0 锚点，不能是整行。** `GlassMenu` 的液态变形是把「触发器那一块 blob」本身收缩/展开成面板的：行一旦当触发器，开菜单时整行先缩成一小块再让面板长出来（用户原话：「为什么选择的动画会收缩整个设置项」）。
- 实现：行只负责 `onTap` → `GlassMenuController.open/close`；锚点放在 trailing 的 Row 里，用 `Transform.translate` 下移到行下边缘（量行高后 + 行高/2），配合 `morphFromZero: true`，面板贴着行底展开、右边缘对齐行尾，下方放不下自动翻到上方。
- 锚点必须留在 trailing 的 Row 里，**不能把整行包进 Stack**：`GlassGroupedSection` 靠 `children[i] is GlassListTile` 推断分隔线缩进，包一层就退化成 16，分隔线横穿到图标下面。
- 守卫 `test/settings_choice_row_test.dart`（4 条）：开合全程行矩形不动、不淡出；面板挂在下沿且右侧不越界；再点收起；选中回调；禁用态不展开。

## 顶部留白

- 四个 Tab 首个内容块统一引用 `appPageTopPadding = 28`（`lib/theme/app_theme.dart`，紧邻 `appPageBackground`）。主页用 SliverPadding（左右/底仍 24，否则三列网格会换列）、评分页 SingleChildScrollView、统计页页头 Padding、设置页 `SettingsLayout.headerPadding`（左栏 ListView 用 28-4 与右侧页头对齐）。新增 Tab 页必须用这个常量，不要写死数字。

## 解锁面板布局稳定 / X 图标居中（2026-12-14）

- 剩余「抖动」根因不是弹簧，而是**卡片高度随错误文案变化**：底部胶囊栏时解锁卡片是底锚定（`Alignment.bottomRight`），`PIN 码错误` 按需插入/移除会让卡片高 31px，整个键盘跟着上跳/下缩（`test/unlock_layout_stability_test.dart` 实测按键 y 496→465）。修法：`unlock_page.dart` 错误提示永远占「12 间距 + 18 高」固定槽位，只换文字不动版；`pin_setup_page.dart` 的 `_error` 同样固定占位。以后解锁卡片里别再加按需显隐、会改变高度的内容。
- 关闭按钮 X 不居中：`Icons.close` 字形在真实 Windows 窗口里落墨中心偏左约 2px（用户截图与实时窗口像素测量一致）。新增 `GlassCloseIcon`（`lib/widgets/glass_buttons.dart`，CustomPainter 画两条对称圆头线段，颜色/尺寸走 IconTheme），解锁面板关闭钮与统计页批量退出钮改用它；守卫 `test/glass_close_icon_test.dart` 验证落墨质心居中（<0.25px）。

## 按压动画不抖动（本地修补库，2026-12-14）

- 问题：PinPad 等玻璃按钮松手后会先缩到原尺寸以下再反复回弹（「抖动」）。根因是 `liquid_glass_widgets` 1.19.0 `LiquidStretch` 原生尺寸路径的弹簧：按下 `snappy(250ms, bounce 0.25)`、松手 `bouncy(280ms, bounce 0.45)`，60px 圆键固定放大 17pt 时松手过冲到 −2.17pt、再 +0.27pt，约 650ms 才停；按下时指针漂移越过 3px 死区，还会叠加 anchor stretch 的 `bouncy(500ms, bounce 0.3)` 回弹。
- 修法：`pubspec.yaml` 用 `dependency_overrides` 指向 `third_party/liquid_glass_widgets`（1.19.0 完整副本），当时只改 `lib/src/engine/stretch.dart`：原生尺寸路径按下/松手都改 `GlassSpring.smooth`（临界阻尼，保留 17pt 原生放大量），`bounciness == 0.0` 的 anchor stretch 松手也改 `smooth(300ms)`。副本内改动处均有 `LOCAL PATCH (class_score` 注释；`analysis_options.yaml` 排除 `third_party/**`。**2026-12-20 的 P1 性能修复又改了 `widgets/shared/adaptive_glass.dart`（见下），升级库时两处补丁都要重新应用。**
- 守卫 `test/glass_press_motion_test.dart`（2 条）：对真实 PinPad 圆键逐帧断言——松手后 growth 不为负、峰值后单调回落、900ms 内静止；按住 64ms 快速点击与拖动 4px 两种场景都测。以后升级库若要移除 override，先确认上游已改这两处弹簧。

## CI 环境坑（2026-12-14 遇到）

- `windows-latest` 已切到 `windows-2025-vs2026` 镜像，**PATH 里没有 `unzip`、Git 的 `usr/bin/unzip.exe` 也不存在**。`subosito/flutter-action` 的 `setup.sh` 第 54 行 `unzip -q -o ... -d ...` 直接 exit 127，日志只有一行 `unzip: command not found`，跟代码零关系。
- 已在 `build-windows` 的 `setup-java` 之后加一步 `Ensure unzip is available`：PATH 有就用；Git 有就用 Git 的；都没有就用 Windows 自带 `tar.exe`（bsdtar，能解 zip）生成一个只实现 `unzip -q -o <zip> -d <dir>` 的 shim 写进 `GITHUB_PATH`。
- 两个坑：①**不要改成固定 `runs-on: windows-2024`**（镜像会退役，问题原样回来）；②**写 shim 时不能用 PowerShell heredoc `@'…'@`**——heredoc 内容从第 1 列开始，会把 YAML 块标量撑坏导致 workflow 解析失败；必须用字符串数组逐行拼再 `-join`。
- 发版被这一步打断时，tag 与 Release 都没生成，改完 CI 后用 `git commit --allow-empty -m 'build: x.y.z'` 重新触发即可（pubspec 不用再动）。

## 自动更新安装器（2026-12-15 修复，已随 1.7.7 发版）

- 一体机安装目录是 `D:\Release`，里面还混着中国教育教室软件的 WebView2 缓存（`Program Files\ChinaEdu\SmartClassroom\...\component_crx_cache\...`，路径 >260 字符）。旧脚本快照时递归复制整个 AppDir，Copy-Item 报「未能找到路径…的一部分」，更新在快照阶段就失败回滚。**快照/复制/回滚一律按 release.zip 的 payload 清单（`$script:payloadFiles` / `oldFiles` / `newFiles`）逐文件进行，禁止再递归遍历整个 AppDir。**
- 用户数据（`data\score.db*`、`data\backups\*`、`backups\*`）永不被快照、复制或回滚删除：`Test-UserDataPath` 在 payload 清单阶段跳过并写 `PAYLOAD_SKIP_USERDATA`。回滚只还原旧文件（`oldFiles`），并删除新版本新增的文件（`newFiles`）。
- **TargetVersion 必须是新版本号**：`update_dialog.dart` 传 `targetVersion: update.latestVersion` 给 `installUpdate`（必填）。之前误用 `PackageInfo.fromPlatform()`（当前运行的旧版），1.7.5→1.7.6 会传 `target=1.7.5+31`，新 exe 复制完必然版本不匹配回滚。
- 守卫 `test/update_helper_script_test.dart`（15 条）。2026-12-15 用真实脚本 + stub exe 实测：正常前滚、新版秒退回滚（恢复 5 个旧文件 + 删除 2 个新增文件）、版本不匹配回滚均通过；无关深路径目录完好、score.db 未被覆盖。
- **已装 1.7.5/1.7.6 的一体机仍带着旧更新器**：必须手动把新版 release.zip 解压覆盖到 `D:\Release`（保留 `data\`）一次，修复才会生效。
- **2026-12-21 修「payload has no class_score.exe」（未提交未发版）**：一体机 TEMP 是 8.3 短名 `C:\Users\ADMINI~1\AppData\Local\Temp`。`Get-ChildItem -LiteralPath <短名>` 返回的 `FullName` 是长名（`C:\Users\Administrator\...`），而 `$src` 仍是短名，`Substring($src.Length)` 把相对路径全部截错 → exe「缺失」→ 回滚（`restored=0`）。修法：算相对路径前 `try { $source = (Get-Item -LiteralPath $source -Force).FullName } catch {}` 统一解析长路径；加 `StartsWith($src + '\')` 越界校验；exe 真缺时写 `PAYLOAD_MISSING` 实际清单。守卫 `test/update_helper_script_test.dart` 增至 16 条。VM（Win10 19045，PS 5.1）实测：短名 `CLASS_~1` 下 1.7.7→1.7.8 前滚成功（`PAYLOAD files=23`、`VERIFY ok`、`VERSION target=1.7.8 installed=1.7.8+34`、`HEALTH True`、`ROLLED_FORWARD`）；长名回归成功；目标版本错→`restored=23` 回滚成功；真缺 exe→`PAYLOAD_MISSING` 后回滚。**教训：Windows 路径按长度截取前必须统一长/短名形态。**
- **2026-12-21 健壮性加固（未提交未发版）**：面向不同环境做多级降级——
  - 解压三级降级 `UpdateService.extractUpdateZip`：Expand-Archive（单引号路径 + `-ErrorAction Stop` + 180s 超时）→ .NET `ZipFile.ExtractToDirectory`（不依赖 Archive 模块）→ `tar.exe -xf`（Win10 1803+ 自带 bsdtar）；每级失败清目录重试，最后校验 exe 落盘。VM Win10 实测三级都可用，含 `$`/`'` 的路径单引号转义可用。集成测试 `test/update_extract_test.dart`（2 条真实调用）。
  - 更新前快照三级降级：标准备份目录 `createBackup(force:true)` → `%TEMP%\class_score_preupdate_backups` → `%LOCALAPPDATA%\class_score\preupdate_backups`（`BackupService.createSnapshotIn(dir)`，内部仍 VACUUM INTO→关库复制，校验非空，保留 5 份）；全部失败才抛异常中止。
  - 脚本等待旧进程改轮询 30s 上限（PS 5.1 的 Wait-Process 无 -Timeout），超时记 `WAIT_TIMEOUT` 后继续（VM 实测 62s 完成前滚）；`Start-AppProcess` 失败重试 3 次；清理临时目录加 `[IO.Directory]::Delete` 兜底。
  - 快照阶段整轮重试 12 次（`SNAPSHOT_RETRY`），失败时清空 oldFiles/newFiles 再抛（程序文件未动，回滚为空操作）；回滚逐文件重试 5 次、`snapshot missing` 直接记失败不重试。
  - 复制后 VERIFY 扩展为**全部 payload 文件**大小比对（20 次×500ms），日志 `mismatched=N [files]`；`COPY_RETRY` 日志带 `file=<rel>`。
  - Dart 侧：helper 文件名带 pid；等待 BEGIN 日志遇 ERROR 也 kill helper；consumeUpdateResult 去 BOM；下载完成后若清单声明 size 则校验实际字节数（无 sha256 时也能拦截断）；更新失败对话框与启动提示加「手动下载 release.zip 解压覆盖安装目录（保留 data）」兜底指引。
  - VM 实测：短名前滚成功（VERIFY mismatched=0 ok=True、VERSION 1.7.8+34、HEALTH True）；WAIT_TIMEOUT 后前滚成功；快照被占用→12 次重试后干净回滚（restored=0 failed=0，约 12s）；VERIFY 抓住非 exe 异常→20 次重试后回滚 restored=22；复制阶段源文件占用→COPY_RETRY×15 file=data\icudtl.dat→回滚 restored=23；三级解压命令 VM 实测可用。

## 单实例守卫（2026-12-21，未提交未发版）

- 同一安装目录只允许一个实例：`windows/runner/single_instance.cpp` 的 `EnsureSingleInstanceOrActivateExisting()`，在 `main.cpp` 的 `wWinMain` 最前面、COM / Flutter 引擎 / 任何窗口之前调用；重复实例直接 `return EXIT_SUCCESS`，不建窗口、不碰数据库、不重复起托盘图标与更新器。
- 命名互斥量 `Local\ClassScore.SingleInstance.<FNV64(小写长名安装目录)>`：按**安装目录**隔离（不同目录的隔离副本 / 演示库可并存），按登录会话隔离（多用户互不影响）；`GetLongPathNameW` 展开 8.3 短名 + 统一小写，所以同一目录用长名或短名启动仍互斥。互斥量句柄活到进程退出；`CreateMutexW` 失败时 fail open（放行启动，绝不能把程序锁死）。
- 重复启动的激活：`EnumWindows` 找类名 `FLUTTER_RUNNER_WIN32_WINDOW` 且 `QueryFullProcessImageNameW` 等于本 exe 的窗口（**绝不匹配** multi_window 的浮窗 `FLUTTER_MULTI_WINDOW_WIN32_WINDOW` / 悬浮球）；`ShowWindow(SW_RESTORE / SW_SHOW / SW_SHOWNORMAL)` 覆盖最小化与隐藏到托盘；窗口在已断开的显示器上时重新居中到主屏工作区（`EnumDisplayMonitors` + `SetWindowPos`）；`SetForegroundWindow` + `AttachThreadInput` 兜底 + cloaked 时 `SwitchToThisWindow`。前台未抢到会在 1.5s 内重试（主实例刚启动可能自己抢回焦点）。
- 竞态：主实例窗口还没出现时轮询等待（100ms 间隔，总上限 8s）；期间定期重试 `CreateMutexW`，旧实例退出释放互斥量后本进程接管成为主实例（不会出现「点了没反应」）。
- 诊断日志：`<安装目录>/data/single_instance.log`（`primary mutex=...` / `existing instance detected` / `activated existing hwnd=... visible=1 foreground=1` / `previous instance exited; took over as primary`）；打不开日志文件时静默返回，不影响启动。
- 守卫 `test/single_instance_test.dart`（9 条）。VM（Win10 19045，PS 5.1）实测全过：正常可见窗口重复打开、最小化后重复打开恢复、隐藏到托盘后显示、离屏（-9000,-9000）拉回、notepad 在前台时夺回前台、主实例退出后重新启动成为主实例、两进程同时启动只活一个、隔离副本并存、短名/长名互斥（两个方向）、不同目录并存；重复实例退出耗时 79–113ms。**注意**：在开发机上测时 DSH 自己的窗口会周期性抢前台，不能用 500ms 后的 `GetForegroundWindow()` 判定，要在第二实例退出后立即采样或看 `single_instance.log` 的 `foreground=1`；外部 `ShowWindow(SW_MINIMIZE)` 在开发机上会立刻被恢复，最小化场景请到 VM 测。

## 2026-12-18 三项清理（未提交未发版）

- **删除废弃侧栏**：`lib/pages/core/home_nav_rail.dart`、`test/home_nav_rail_test.dart` 与 `home_page.dart` 里的 `_useMergedBottomBar` 开关/旧布局分支已删，主导航只剩底部合并胶囊。
- **删除记录文案 + 撤销**：`score_record_tile.dart` 的删除确认改为 `GlassDialog`，文案如实写「移入回收站，7 天内可恢复」；`ScoreProvider.deleteScoreRecords` 返回本次新归档的回收站 id，成功后 `showAppToast(action: GlassToastAction('撤销'))` 按 id 调 `restoreRecordFromArchive` 恢复。`showAppToast` 新增可选 `action`，带动作时默认展示 6 秒。守卫 `test/delete_undo_test.dart`（2 条）。
- **全站弹窗玻璃化**：设置页之外残留的 `AlertDialog`/`SimpleDialog`/`showDialog` 已全部迁到 `GlassDialog.show`（评分确认/切周期、记录编辑/修改历史/删除、补充原因、分值冲突、回收站、AI 选学生两个弹窗、批量加小组/导入预览），回收站改用 `showGlassPanel`。全库除 `settings_glass.dart` 的 `showGlassPanel` 外壳外已无 `showDialog`/`AlertDialog`/`SimpleDialog`。

## 发版要点（不变）

- pubspec 版本号与 build 号各 +1 → 工作提交 → 单独一个 commit 首行 `build: <版本号>` 只动 pubspec → 推 main → CI 打 tag 发 Release（`release.zip` + `release.zip.sha256`）→ 第二个 job mirror-gitee 并写 update 分支 latest.json。只有 `build:` 开头的 commit 才触发发版。
- 发版后必查：actions/runs 两个 job 都 success、releases/tags/<版本> 两个资产都在、asset digest 与 .sha256 附件一致、Gitee latest.json 的 version/sha256/size 对得上、Gitee 资产 Content-Length 与 GitHub 侧字节数相同、`git fetch --tags` 确认 tag 指向本次 release commit。
- Flutter 必须钉 3.47.9（`.fvmrc` 与 `.github/workflows/flutter.yml` 两处同步）。3.50.x 在桌面课表浮窗路径必现 0xc0000005 闪退。

## 下线「高性能」玻璃档位（2026-12-14）

- 用户反馈「高性能的性能提升不是很大」，要求删除。已从设置页可选档位、文案、低配机器自动降档逻辑中移除 `GlassQuality.minimal`；现在设置页只有「高质感」（仅非 Windows）/「均衡」。
- `PersonalizationProvider`：`availableGlassQualities` 不再含 minimal；`_supportedQuality` 把 minimal 与 Windows 的 premium 都降级为 standard，`init()` 时顺带回写库里的旧值，历史设置 minimal 的用户不会卡在已下线档位。`lib/main.dart` 的 `_warmGlassAfterFirstFrame` 去掉了 minimal 特判；`personalization_view.dart` 删除了低配提示卡片与相关文案。
- 第三方库 `GlassQuality.minimal` 枚举本身仍保留（库内部使用，无需 fork 删除）。回归测试 `test/glass_quality_options_test.dart`（5 条）。
- 注意：若用户正在运行的实例是热重载前的旧代码，设置页可能仍显示「高性能」，重启应用即可。

## 设置页 / 数据与重置 / 底部提示（2026-12-14 晚）

- **修改解锁 PIN**：系统设置 → 解锁与安全新增「修改解锁 PIN」行（`showChangePinDialog`，`pin_dialogs.dart`）：6 位 PinPad 自动提交，三步「当前 PIN → 新 PIN → 再输一次」，原 PIN 错误 / 新旧相同 / 两次不一致都会留在对话框里报错；逻辑在 `AuthProvider.changePin(currentPin, newPin)`（只改 pin_hash，不动解锁状态与 USB 密钥 token）。
- **设置页描述精简**：`settings_hub_page.dart` 的 `_subtitleOf` 已整个删除——**所有设置分项的页头都不再显示说明文字**；`test/settings_layout_test.dart` 断言每个分项 `SettingsSectionScaffold.subtitle == null`。用户 2026-12-14 追加「这种也是差不多相当于复述标题/选项了，我要的是简洁，计分规则你可以弄个可展开的卡片，一般情况下是简洁的界面，可以手动打开查看规则。其他的你也这么做。」→ 新增共享组件 **`SettingsHelpCard` / `SettingsHelpEntry`**（`settings_glass.dart`）：默认折叠成一行「说明 / 计分规则说明 / 桌面课表说明 / 同步说明」，点开才显示解释正文（`AppSizeTransition` 展开）。已把计分规则（公式、各计算方式、分值范围、快速评分、名次规则）、桌面课表（全部选项含义与提示时机/天气/预览）、个性化（界面质感/窗口行为/关闭行为）、系统设置（长密码解锁/检查更新）、AI 服务商（协议/模型要求/Ollama）、多端同步（路径风格/配置文件/密钥保存/曾舍弃/冲突）的说明文字搬进去，页面主体与 `GlassSwitchTile`/`ChoiceTile` 只留标题+控件。**以后新增解释性文案不要常驻在标题或选项下，放进 SettingsHelpCard**；动态值（当前城市、悬浮球偏移、同步状态、时间、分数等）仍可留在 subtitle。守卫 `test/settings_layout_test.dart` 两条：说明默认折叠、点开可见。Windows 上 `availableGlassQualities.length <= 1` 时**整块隐藏「界面质感」**（不再出现只有一个选项的单选卡）。
- **预设主题色 + 调色盘**：`PersonalizationProvider.availableColors` 扩到 18 个不重名预设；末端新增彩虹「自定义主题色」圆点，打开 `color_picker_panel.dart`（SV 方块 + 色相条，`showSeedColorPicker`），确认后走 `setSeedColor` 持久化（沿用 hex 存储）。
- **行控件字重一致**：`glass_controls.dart` 的 `_GlassControlRow` 固定整数行高（标题 15×1.4 / 14×1.5、副标题 12×1.5），每行恰好 65 高。原因：副标题原为 12.5pt 默认行高，整行高 64.875，第二行标题落在小数 y 上，Windows 中文 hinting 让同字重看起来「一粗一细」。**改这里别再把 fontSize/height 弄成小数组合**。
- **全站底部消息 = 玻璃 toast 且浮在 dock 上方**：`lib/widgets/app_message.dart` 的 `showAppToast` 统一入口；`showSettingsMessage` 委托给它。`third_party/.../glass_toast.dart` 加 LOCAL PATCH 参数 `GlassToast.show(bottomOffset:)`，`showAppToast` 传 `HomeBottomBar.railSpace - 16`。全站 SnackBar 已清零（评分/查询/记录编辑/导入结果/AI 选学生/锁定提示），守卫 `test/app_toast_test.dart`。以后新页面要用 showAppToast，别写 ScaffoldMessenger.showSnackBar。
- **数据与重置审计**（`system_settings.dart` + `backup_service.dart`）：
  - 导出数据库 → `FilePicker.saveFile` 选位置，`exportDatabaseToFile` 用 `VACUUM INTO` 写临时文件再替换；成功弹可复制路径对话框（不再「备份已创建: null」）。
  - 导入数据库（覆盖）→ 接受 `.db`（`restoreBackup(path, archivePrevious: true)`，校验 + 留档 discarded-* + 失败回滚）与旧 `.json`；先确认再 PIN；成功后关同步并重读全部 Provider + Auth（PIN 可能换了）。旧实现只收 .json 而导出的是 .db，根本导不回来。
  - JSON 导入修正：不丢 id（旧实现 remove('id') 让 target_id/group_id 全指错人）、含 score_items/logs/archives、先校验结构再删、备份失败中止、清旧同步身份。
  - 导出积分为表格 → `FilePicker.saveFile` 选位置；`BackupService.exportScoresCsv` 写 UTF-8 **BOM**（Excel 中文不乱码）、字段按 RFC4180 转义（原因含逗号/引号/换行）、空表不写文件。
  - 清除全部评分记录 → 记录 + 回收站 + 修改历史一起清；重置数据库 → 清全部业务表（含 score_items/回收站/历史/课表/调休），**保留** app_settings、PIN、USB 密钥；重置全部设置 → 才清 app_settings + usb_keys + 同步配置/身份并回到 PIN 设置页。三者都有确认对话框 + PIN，破坏性操作前 `_requireBackupBeforeDestructive` 拿不到快照就抛错中止。
  - 重置全部设置**不再 clearAllBackups**（旧实现把刚做的备份连同 discarded-* 永久存档一起删了）；`_cleanupOldBackups` 只滚动清理 `backup_*.db`，`listBackups` 同样只列普通备份。`clearAllBackups` 也只删 backup_*。
  - 每个操作后统一 `_reloadAllData`：Group/Student/ScoreItem/Score/Auth（+设置重置时 Desktop/Personalization）+ Sync 状态；旧实现只刷了 2~3 个 Provider，清空评分甚至刷错成 ScoreItemProvider。`ScoreProvider.reloadFromDatabase()` / `AuthProvider.reloadFromDatabase()` / `PersonalizationProvider.reloadFromDatabase()` / `DesktopScheduleProvider.reloadFromDatabase()` 是新增入口。
  - 回归：`test/data_reset_audit_test.dart`（8 条）、`test/change_pin_test.dart`、`test/change_pin_dialog_test.dart`、`test/personalization_view_test.dart`（4 条）、`test/app_toast_test.dart`、`test/heavy_compute_test.dart`（CSV 转义 1 条）。

## 液态玻璃性能基线（P0，2026-12-20）

- 报告：`docs/glass_perf_baseline.md`；原始日志 `docs/glass_perf/run2_*.csv`、`run3_*.csv`（本地测试产物，不提交；`docs/glass_perf/` 已加入 `.gitignore`）。
- 工具（均只在 `--dart-define=GLASS_PERF_PROBE=true` 的 profile 构建里生效，release 零开销）：
  - `lib/utils/glass_perf_probe.dart`：FrameTiming（build/raster/total）、每 250ms 的 Layer 树统计（`BackdropFilterLayer` 等）、Element 树玻璃控件 blur 分布、`mark` 场景标记；写 exe 同级 `data/glass_perf_<时间>.csv`（同步写）。
  - `lib/utils/glass_perf_autopilot.dart`：主界面淡入后自动跑固定场景（静置、点开解锁浮层、程序化解锁、切页、滚动评分/查询/设置、拖动底栏），应用内合成指针事件 + Ticker 滚动，结束时 `exit(0)`，120s 兜底。`lib/main.dart` 里门控调用，并跳过自动更新检查。
  - `tool/glass_perf_seed.dart`：往 `GLASS_PERF_DB_DIR` 写隔离演示库（8 组/48 学生/10 评分项/300 条记录 + 临时 PIN 000000），不碰真实数据。`tool/glass_perf_analyze.py` / `_bfl.py` / `_wgt.py` 分析日志。
  - 注意：seed 脚本用 `flutter test tool/glass_perf_seed.dart` 运行，会报 "No tests were found" 且退出码 1，但库已写入（看 stdout 的「演示库已写入」）。
- 基线结论（高配机 RTX 3060 / 180Hz，仅作相对对比）：查询页常驻 39–42 个 `BackdropFilterLayer`，滚动 raster P95 约 21–34ms、大量帧超 16.7ms；评分页 9 个层、设置页 1 个（仅底栏）；拖动底栏本身很快（raster P95 约 2.5–6ms），不是瓶颈；解锁浮层 3 个层、静止 raster P95 约 9ms。
- **关键根因（推翻此前认知）**：库 `adaptive_glass.dart` 的 `_withoutNativeMaterial` 用 `blur: max(settings.blur, settings.frost * GlassFrostBudget.blurPerFrost)`，`blurPerFrost = 0.25`。项目「轻玻璃」`blur: 0, frost: 6` 在 standard 档被抬成 blur=1.5 → 每个轻玻璃控件仍各推一层 `BackdropFilterLayer`。`denseGlassButtonSettings` / `_fieldGlassSettings` 注释与 HANDOFF 旧说法「blur 归零后不再产生任何合成层」在 Windows standard 档下不成立。P1 首选修复：本地 fork 里 blur=0 时不再按 frost 抬升（需目视确认观感），并把 `glass_perf_guard_test.dart` 升级为断言最终 blur 为 0。
- 局限：未在低配 VM / 真实一体机复测；合成拖动事件率约 60Hz；未覆盖下拉菜单/弹窗/同步运行中等场景。CUA 对新建 profile exe 的访问审批超时，故用应用内自动驱动（不依赖桌面输入）。
- **低配虚拟机复测（2026-12-20 晚）**：报告 `docs/glass_perf_vm_baseline.md`，日志 `docs/glass_perf/vm_run*.csv`（本地测试产物，不提交）。VMware LowProfile（Win10 19045，最终 2 vCPU/4GB/1GB 显存，VMware SVGA 3D，1718×918@60Hz）。主机 CUA 无法向 VMware 客户机注入输入，改用虚拟机内 Python 代理 `tool/vm_cua_agent.py`（交付 `build/vm_agent/`，仅标准库）+ 主机 `tool/vm_cua_client.py`（默认 `127.0.0.1:8766`，用 `VM_CUA_HOST` 指向虚拟机），主机 8765 端口提供测试包。
  - **显存是崩溃关键**：256MB 显存下 4 次运行全部 `0xC0000409` @ `flutter_windows.dll+0x1034119`（1vCPU/2GB 三次 + 2vCPU/4GB 一次；RAM 峰值仅 ~300MB）；显存提到 1GB 后连续 3 次正常退出（44.3–44.5s）。2GB→4GB 内存单独改不解决。
  - **VM 基线（run6/run7 一致）**：query_scroll 仅 9.5–9.7fps（raster P50 95–99ms，42 个 backdrop）；score_scroll 42.6–46.8fps（P50 18–21ms，9 个 backdrop）；settings_scroll 57.9–58.2fps（P95 6.3–6.8ms，1 个 backdrop）；drag_bar 53.7–54.6fps（P95 6.4ms）。查询页静止单帧也要 ~100ms。与主机结论一致：层数是主导，P1 首选仍是让轻玻璃 blur 不被 frost 抬升。
  - run5 查询页 raster 计时异常（0.03ms），已弃用；run6/run7 为准。
- **P1 修复（2026-12-20，未发版）**：`third_party/liquid_glass_widgets/lib/widgets/shared/adaptive_glass.dart` 的 `_withoutNativeMaterial` 改为 `blur: settings.blur > 0 ? max(blur, frost × 0.25) : 0`（LOCAL PATCH 注释）。效果：`denseGlassButtonSettings` / `_fieldGlassSettings` 等 `blur:0, frost:6` 的轻玻璃在 standard 档不再被抬成 1.5，不再各推一层 `BackdropFilterLayer`；rimLight/bodyShade 映射与显式 blur>0 的玻璃（状态栏、解锁卡片、浮层、底栏）不变。守卫 `test/glass_perf_guard_test.dart` 新增 testWidgets：断言标准档轻玻璃传给 `LightweightLiquidGlass` 的 blur 仍为 0、frost 仍 >0、`glassButtonSettings` 仍 >0。全量测试 502 passed / 1 skipped。
  - 主机复测（profile，20:17 日志）：所有页面 backdrop 中位 1；query_scroll 35.4→153.5fps（raster P50 26.1→4.29ms、P95 34.4→5.58ms、超16.7 108→0）；score_scroll 55.7→58.9fps；settings_scroll 64.3→157.2fps；drag_bar 33.1→87.2fps。`wgt` 从 b2×70 变 b0×70。
  - 虚拟机复测（2vCPU/4GB/1GB 显存，run8 `docs/glass_perf/vm_run8_fixed_20261220201902.csv`）：所有页面 backdrop 中位 1；query_scroll 9.6→45.9fps（raster P50 95→20.2ms、P95 121–127→24.1ms）；score_scroll 42.6–46.8→58.3fps（P50 18–21→7.4ms）；settings_scroll 58.2fps；drag_bar 54.5fps；RAM 峰值 1000–1124→492MB。
  - 观感：虚拟机修改前后同页面截图对比——设置页整窗最大差 4/255，查询页底部栏完全一致，查询页工具栏平均差 1.02/255、0.75% 像素 >24（集中在文字行）；肉眼一致（`build/vm_shot_query_fixed.png`、`build/vm_shot_settings_fixed.png` 对比 `vm_shot_query.png`、`vm_shot_settings.png`）。
  - 桌面交付：虚拟机桌面上的 `class_score_glass_fix\` 文件夹 + 快捷方式 `class_score_glass_fix.lnk`（`flutter build windows --release`，无探针/自动驱动；演示库 8 组/48 学生/300 条记录，解锁码 000000），供用户在虚拟机里手动实测。
  - **按压错位回归与修复（同日晚）**：P1 取消 blur 抬升后，用户实测“班级图表分析”（prominent 按钮）按下时外圈描边与主体错位——正是 2026-11-24 的旧问题。根因：blur>0 时 `LightweightLiquidGlass.paint` 走 `pushLayer(BackdropFilterLayer)`，shader 在独立图层的 canvas 下绘制；blur=0 时直接在父级 canvas 上绘制，祖先 `Transform.scale`（按钮按压放大 `LiquidStretch`）进入 `canvas.getTransform()`，shader 的 `uOrigin/uScale` 与裁剪/绘制区域不一致。修复（`widgets/shared/lightweight_liquid_glass.dart`）：`alwaysNeedsCompositing = _shader != null && !_skipBlur`；`paint` 的 blur=0 分支也 `context.pushLayer(ContainerLayer(), ...)`——普通容器层不做整窗拷贝/模糊，`BackdropFilterLayer` 仍为 0（轻玻璃），性能收益保留。VM 复测 run9（`docs/glass_perf/vm_run9_container_fix.csv`）：backdrop 全部 1；score_scroll 57.9fps（P95 10.07ms）、query_scroll 48.6fps（P50 19.73/P95 23.40ms）、settings_scroll 57.9fps、drag_bar 53.8fps、RAM 峰值 484MB，与修复前（run8）持平/略好；按住“班级图表分析”按钮的截图（`build/vm_shot_press_crop.png`）显示完整胶囊、无错位；桌面 release 已重新部署。**教训：观感对比必须覆盖按下/拖动等变换态，静止截图看不出来。**
  - **升级健壮性**：`third_party/liquid_glass_widgets` 是 1.19.0 的完整本地副本，升级时必须把 `stretch.dart`（弹簧）、`adaptive_glass.dart`（blur 抬升）与 `lightweight_liquid_glass.dart`（blur=0 的 ContainerLayer 图层）三处补丁重新应用到新版本，并跑 `test/glass_press_motion_test.dart` + `test/glass_perf_guard_test.dart`（后者直接断言标准档 `LightweightLiquidGlass` 拿到的 blur：上游恢复抬升会失败）。探针/自动驱动直接 import 库内部路径（`widgets/shared/lightweight_liquid_glass.dart` 等），升级若改路径会编译报错，提示重新对接。`GLASS_PERF_PROBE=true` 只用于 profile 探针构建（会运行自动驱动并自动退出、写 `data/glass_perf_*.csv`），**不要给正式发布包传这个 define**；release 未传时是编译期常量裁剪，零开销。

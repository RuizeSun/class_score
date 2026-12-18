# HANDOFF — class_score

## 元信息

- last_verified：2026-12-18，**1.7.7 已发版**（commit `b2baf11`，pubspec 1.7.7+33，库版本 13）。当前工作区含未提交的 2026-12-18 改动（见「2026-12-18 三项清理」）。
- 测试基线：`flutter test` **500 passed / 1 skipped**；`flutter analyze` 0 error。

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
- 修法：`pubspec.yaml` 用 `dependency_overrides` 指向 `third_party/liquid_glass_widgets`（1.19.0 完整副本），只改 `lib/src/engine/stretch.dart`：原生尺寸路径按下/松手都改 `GlassSpring.smooth`（临界阻尼，保留 17pt 原生放大量），`bounciness == 0.0` 的 anchor stretch 松手也改 `smooth(300ms)`。副本内改动处均有 `LOCAL PATCH (class_score` 注释；`analysis_options.yaml` 排除 `third_party/**`。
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

# HANDOFF — class_score

## 元信息

- last_verified：2026-12-14，**1.7.5 已发版**（commit 见 `build: 1.7.5`）。本版内容：①主导航改为底部合并液态玻璃胶囊（`lib/pages/core/home_bottom_bar.dart`，图标动作 `bar_icon_action.dart`，共享类型 `home_nav_item.dart`）；②各 Tab 顶部留白统一 `appPageTopPadding = 28`（`lib/theme/app_theme.dart`）；③设置页选择行的菜单变形源改为行尾 0×0 锚点（`lib/pages/settings/settings_glass.dart` 的 `SettingsChoiceRow`）。
- 测试基线：`flutter test` **468 passed / 1 skipped**；`flutter analyze` 0 error（含 2 条 warning：dashboard `_formatTime`、score_input `_switchToNextPeriod` 未被引用）。

## 主导航（底部合并胶囊栏）

- 形制：`[🔒|☁] [主页 评分 查询] [🔑|⏻]` 三块 Expanded 等分，导航居中、两侧结构性相等。
- 它是**浮层**：HomePage 用 Stack + Positioned(bottom:0)，内容加 `railSpace = 88` 内边距——玻璃背后必须有内容可折射，否则是块白板。
- 参数：GlassContainer 胶囊（radius 28 = 高/2，高 56，inset 16，0xE6FFFFFF + 2% 主色，frost 18/0.62，blur 8，rimShade 0.30 + `_BarHairline` 双笔描边）。选中胶囊 76×34（LiquidRoundedSuperellipse radius 17，主色 20% 底，无玻璃透镜）。导航项图标+文字**横排**（icon 20 + gap 5 + text 12）。
- 拖动跟手：**必须用库的 `teleportEpoch`**，不能靠 `VelocitySpringBuilder` 的 animateTo——拖动中每帧目标都在变，弹簧永远追不上（表现为胶囊一格不动、松手瞬跳）。`active`（按住/拖动）与 `dragging`（真正拖动）拆成两个参数，瞬时定位只在 dragging 时启用，否则点击切换没有滑过动画。
- 越界弹性用 `OffsetResistanceExtension.withResistance`（resistance .01，GlassTabBar 内部同款）；**禁止自造 sqrt 公式**（曾双重重取反：向左拖胶囊向右跑、松手选错项）。槽位映射：界内线性，越界走库阻尼曲线。
- 轨道 Stack 显式 `clipBehavior: Clip.none`，否则橡皮筋过冲的胶囊被平直切断。
- 状态一律只留图标：左边 `BarStatusIcon`（纯指示，不可点），右边 `BarIconAction`（解锁/上锁用 lock_open 区分）。文字交给 tooltip。
- 测试 `test/home_bottom_bar_test.dart`（14 条）。旧侧栏 `home_nav_rail.dart` 仍保留未启用（开关 `_useMergedBottomBar = true`），**定稿后应连同 `test/home_nav_rail_test.dart` 一起删**。

## 设置页选择行（SettingsChoiceRow）

- **变形源必须是行尾一个 0×0 锚点，不能是整行。** `GlassMenu` 的液态变形是把「触发器那一块 blob」本身收缩/展开成面板的：行一旦当触发器，开菜单时整行先缩成一小块再让面板长出来（用户原话：「为什么选择的动画会收缩整个设置项」）。
- 实现：行只负责 `onTap` → `GlassMenuController.open/close`；锚点放在 trailing 的 Row 里，用 `Transform.translate` 下移到行下边缘（量行高后 + 行高/2），配合 `morphFromZero: true`，面板贴着行底展开、右边缘对齐行尾，下方放不下自动翻到上方。
- 锚点必须留在 trailing 的 Row 里，**不能把整行包进 Stack**：`GlassGroupedSection` 靠 `children[i] is GlassListTile` 推断分隔线缩进，包一层就退化成 16，分隔线横穿到图标下面。
- 守卫 `test/settings_choice_row_test.dart`（4 条）：开合全程行矩形不动、不淡出；面板挂在下沿且右侧不越界；再点收起；选中回调；禁用态不展开。

## 顶部留白

- 四个 Tab 首个内容块统一引用 `appPageTopPadding = 28`（`lib/theme/app_theme.dart`，紧邻 `appPageBackground`）。主页用 SliverPadding（左右/底仍 24，否则三列网格会换列）、评分页 SingleChildScrollView、统计页页头 Padding、设置页 `SettingsLayout.headerPadding`（左栏 ListView 用 28-4 与右侧页头对齐）。新增 Tab 页必须用这个常量，不要写死数字。

## CI 环境坑（2026-12-14 遇到）

- `windows-latest` 已切到 `windows-2025-vs2026` 镜像，**PATH 里没有 `unzip`、Git 的 `usr/bin/unzip.exe` 也不存在**。`subosito/flutter-action` 的 `setup.sh` 第 54 行 `unzip -q -o ... -d ...` 直接 exit 127，日志只有一行 `unzip: command not found`，跟代码零关系。
- 已在 `build-windows` 的 `setup-java` 之后加一步 `Ensure unzip is available`：PATH 有就用；Git 有就用 Git 的；都没有就用 Windows 自带 `tar.exe`（bsdtar，能解 zip）生成一个只实现 `unzip -q -o <zip> -d <dir>` 的 shim 写进 `GITHUB_PATH`。
- 两个坑：①**不要改成固定 `runs-on: windows-2024`**（镜像会退役，问题原样回来）；②**写 shim 时不能用 PowerShell heredoc `@'…'@`**——heredoc 内容从第 1 列开始，会把 YAML 块标量撑坏导致 workflow 解析失败；必须用字符串数组逐行拼再 `-join`。
- 发版被这一步打断时，tag 与 Release 都没生成，改完 CI 后用 `git commit --allow-empty -m 'build: x.y.z'` 重新触发即可（pubspec 不用再动）。

## 发版要点（不变）

- pubspec 版本号与 build 号各 +1 → 工作提交 → 单独一个 commit 首行 `build: <版本号>` 只动 pubspec → 推 main → CI 打 tag 发 Release（`release.zip` + `release.zip.sha256`）→ 第二个 job mirror-gitee 并写 update 分支 latest.json。只有 `build:` 开头的 commit 才触发发版。
- 发版后必查：actions/runs 两个 job 都 success、releases/tags/<版本> 两个资产都在、asset digest 与 .sha256 附件一致、Gitee latest.json 的 version/sha256/size 对得上、Gitee 资产 Content-Length 与 GitHub 侧字节数相同、`git fetch --tags` 确认 tag 指向本次 release commit。
- Flutter 必须钉 3.47.9（`.fvmrc` 与 `.github/workflows/flutter.yml` 两处同步）。3.50.x 在桌面课表浮窗路径必现 0xc0000005 闪退。

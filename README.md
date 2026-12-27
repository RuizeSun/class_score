<div align="center">

# class_score

一个基于 Flutter 开发的现代化班级量化评分管理桌面应用，提供安全的评分记录、数据分析和管理功能。

![Flutter](https://img.shields.io/badge/Flutter-3.11+-0078D4?logo=flutter)
![Dart](https://img.shields.io/badge/Dart-3.11+-0175C2?logo=dart)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

</div>

## ✨ 功能特性

| 功能模块          | 说明                             |
| ----------------- | -------------------------------- |
| 📊 **主页仪表板** | 概览班级评分状态，快速查看课程表 |
| ➕ **评分管理**   | 灵活添加和管理各项评分指标       |
| 📋 **评分记录**   | 查看历史评分记录，支持查询与追溯 |
| 📈 **统计分析**   | 可视化数据图表，直观展示评分趋势 |
| 🔒 **安全锁定**   | PIN 码保护，防止未授权访问       |
| 🔑 **USB 密钥**   | 支持 USB 密钥快速解锁            |
| ⚙️ **设置中心**   | 课程管理、数据导入导出等配置     |
| 👥 **学生管理**   | 学生信息维护与分组功能           |
| 🗓️ **调休设置**   | 临时把某一天切换到其他星期的课表 |
| 🖥️ **桌面课表**   | 桌面常驻课表胶囊、课间进度、临近上课倒计时与天气 |
| 🔵 **桌面悬浮球** | 桌面常驻圆球入口：与课表胶囊**同色同高**（Material 图标标记），贴着胶囊右侧时两者整体居中于屏幕；没有课表时停在屏幕右上角、可拖动记忆位置；**主窗口显示在屏幕上时自动淡出隐藏**，最小化 / 收进托盘后淡入 |
| 🤖 **AI 选学生** | 摄像头拍摄或选择花名册照片 → 裁剪核心区域 → 按"打勾/打叉/三角形/空白/分数"等规则由 AI 自动选出学生，确认后回到评分页即可直接提交 |
📥 **最小化到托盘** | 关闭窗口只是收进系统托盘，程序继续在后台运行（课表与悬浮球保持显示），托盘菜单可显示窗口 / 彻底退出 |

## 🛠️ 技术栈

- **框架**: Flutter 3.11+
- **状态管理**: Provider
- **数据库**: SQLite (sqflite_common_ffi)
- **图表可视化**: fl_chart
- **文件处理**: csv, excel
- **桌面端支持**: window_manager, win32, desktop_multi_window
- **天气数据**: Open-Meteo（免费、无需 API Key）

## 📁 项目结构

```
lib/
├── database/          # 数据库操作
├── models/            # 数据模型
│   ├── course_schedule.dart
│   ├── group.dart
│   ├── schedule_adjustment.dart
│   ├── score_item.dart
│   ├── score_record.dart
│   ├── student.dart
│   └── usb_key.dart
├── pages/             # 页面
│   ├── analysis/      # 统计分析
│   ├── core/          # 核心页面 (首页、解锁、PIN设置)
│   ├── dashboard/     # 仪表板
│   ├── desktop_bar/   # 桌面课表浮窗入口
│   ├── score/         # 评分相关页面
│   ├── settings/      # 设置页面
│   └── student/       # 学生管理
├── providers/         # 状态管理
├── services/          # 服务层 (备份、导入)
├── utils/             # 通用算法 (名次计算等)
└── widgets/           # 通用组件
    └── desktop_schedule/  # 桌面胶囊（胶囊外壳 / 常态条 / 横幅 / 倒计时）
```

## 🚀 快速开始

### 环境要求

- Flutter SDK >= 3.11.0
- Dart SDK >= 3.11.0
- 桌面端支持 (Windows / macOS / Linux)

### 安装步骤

1. **克隆项目**

```bash
git clone <repository-url>
cd class_score
```

2. **安装依赖**

```bash
flutter pub get
```

3. **运行应用**

```bash
flutter run -d windows  # 或使用 windows/macos/linux 设备
```

## 📖 使用说明

### 首次启动

1. 设置 PIN 码作为安全保护
2. 添加需要管理的课程
3. 导入学生名单

### 日常使用

1. **评分**: 进入「评分」标签，选择评分项目录入分数
2. **查看记录**: 在「记录」标签中查看所有历史评分
3. **数据分析**: 「统计分析」提供丰富的图表展示
4. **安全管理**: 可随时在上锁/解锁状态间切换

## 🖥️ 桌面课表

设置 → **桌面课表** 可开启一颗常驻桌面的课程胶囊（独立浮窗，不占用主窗口）：

- **胶囊形态**：一颗两端半圆的胶囊，**水平居中悬浮**（宽度固定 720 逻辑像素 × 缩放，不再铺满屏幕宽度），因此桌面左侧的快捷方式始终可见；胶囊之外的区域不显示、也不接收点击，图标照常可用
- **悬浮球**：贴胶囊右侧的球与胶囊**同色同高**（底色取 `DesktopBarPalette.barBackground`，球径 = 胶囊高 × 缩放，两者整体居中），球面是 Material「毕业帽」图标——原生按 24×24 路径数据光栅化成两个多边形并 4×4 超采样（不用 MaterialIcons 字体：Flutter 会把它 tree-shake 成 Dart 侧实际用到的图标，动态查码点在改 UI 后可能悄悄消失）；没有胶囊时停在屏幕右上角、可拖动记忆位置
- **悬浮球显隐**：球只是「叫回主窗口」的入口，所以**主窗口就在屏幕上时它不显示**（`windowManager.isVisible() && !isMinimized()` 判定，收进托盘 / 最小化才淡入）；显隐带原生动画（淡出 ≈0.14s → 全透明才 `SW_HIDE` 藏起窗口，淡入 ≈0.22s 并从 0.72 倍大小长到正常，smoothstep 缓动，尊重系统「动画效果」开关），窗口保留复用所以不会闪一下；窗口事件（`WM_SIZE` / `WM_SHOWWINDOW`）即时驱动，每秒的状态推送只作兜底；淡出中的球不接收点击
- **让位跟着显隐走**：胶囊为球留出的那半个让位（间距 12 + 球径 = 胶囊高）只在球**真的在屏幕上**时才留；球藏起来时让位归零、胶囊回到真正的水平居中，原生侧还带一段同缓动的水平滑动（球离开 0.14s / 球到来 0.22s），和球的淡入淡出同步，不会突然跳一格
- **显示位置**：顶部居中（默认，距工作区顶部 16px）/ 中央偏上（工作区约 1/4 高度）/ 底部居中，三者都水平居中
- **常态条**：天气 + 今日课程，当前时段高亮并带进度条（上课中显示「数学 -40min」，课间显示「课间休息 -2min」，进度块插在下一节课名字之前、下节课名照常列出）
- **临近上课**：距下节课不足设定时间（默认 3 分钟）时，先弹蓝底「即将上课」，随后进入上课倒计时（倒计时明细与「准备上课」提醒语按各自设定的显示时间循环交替，整条背景为进度条；任一类都可以设为「不显示」，两个都不显示时只剩背景进度条）；正式上课瞬间弹「上课」后回到常态条；**下课不提示**
- **可配置**：开关、显示位置、窗口层级（桌面级/置顶显示）、鼠标穿透、不透明度、整体缩放、提前提醒时间、横幅时长、倒计时显示时间、提醒语显示时间（两者都可设为不显示）、天气城市与刷新间隔
- **双外观（桌面态 / 前台态）**：可另设一套「有程序在前台时」的外观（位置、层级、穿透、不透明度、缩放），按前台窗口自动切换；判定规则：**实际可见**（未最小化、未被虚拟桌面 cloaked、非全透明、在屏幕内）的**非桌面/外壳**窗口（不含 `Progman`/`WorkerW`/任务栏及其缩略图浮层等）即视为「有程序在前台」（本应用主窗口也算），浮窗自身不算；句柄无效时沿 Z 序向下看下一个真实窗口（Win32 怪癖：最小化不转移 foreground，会一直停在最小化窗口上直到用户点击），扫不到可见程序即视为桌面态——**最小化全部窗口后无需先点一下桌面就会自动切回桌面态**；默认关闭，关闭时任何时刻都用桌面态外观；前台态默认**置顶显示**，避免被程序窗口完全挡住
- **切换动画**：桌面态 ↔ 前台态切换播放交叉淡化（旧外观原地淡出 ≈0.14s → 透明瞬间切换位置/大小/层级 → 新外观淡入 ≈0.22s，smoothstep 缓动）；浮窗首次出现与重新显示也柔和淡入；系统关闭「动画效果」时直接切换；设置页改参数、拖滑块不播动画（直接生效，避免连续闪烁）
- **天气**：来自 [Open-Meteo](https://open-meteo.com/)（免费、无需 API Key），按城市取当前气温与天气现象；取数失败时回退到上次缓存，不阻塞界面
- **排查日志**：`data/desktop_bar_debug.log`（主窗口与浮窗两个引擎写同一份时间线，超过 256KB 自动重开）

实现要点：浮窗由 `desktop_multi_window` 创建独立引擎，状态由主窗口通过通道推送（浮窗不读数据库）；窗口样式由 `windows/runner/desktop_bar_channel.cpp` 用原生 Win32 完成——无边框、不进任务栏、水平居中定位，并用 `SetWindowRgn(CreateRoundRectRgn(...))` 把窗口**硬裁剪成胶囊**（圆角半径 = 高度一半，与 Flutter 侧 `DesktopScheduleCapsule` 的圆角一致），透明度与鼠标穿透照设置应用；`window_manager` 的通道是进程级全局且任务栏调用依赖 COM，在第二个引擎里使用会导致访问冲突崩溃。双外观的前台状态由原生 `get_foreground` 方法提供，浮窗每个内容 tick 主动查询（拉取而非原生推送，通道生命周期完全由 Dart 掌控），与主窗口推来的两套外观配置一起选出生效值（`pickDesktopBarAppearance`），窗口尺寸与内容缩放同步切换；切换动画由原生 `fade_out`/`fade_in`（`SetTimer` + smoothstep，读 `SPI_GETCLIENTAREAANIMATION` 尊重系统动画开关）驱动，Dart 侧 `await` 编排时序并带 1s 超时兜底——淡出期间状态与缩放保持旧值（内容与窗口一致），全透明时才落地新几何与新缩放。

## 📦 数据管理

- **备份**: 支持将评分数据备份为文件
- **导入**: 支持从 Excel/CSV 文件导入学生数据
- **导出**: 支持导出评分记录

## 📝 更新日志

每个版本的更新内容都记录在 [CHANGELOG.md](CHANGELOG.md) 中，并同步展示在：

- **应用内「更新导览」**：更新后首次启动时自动弹出，按 Feat / Fix 分组展示本次更新内容（跨多个版本更新时会列出区间内所有版本的更新）；
- **[GitHub Releases](https://github.com/RuizeSun/class_score/releases)** 与 **[Gitee Releases](https://gitee.com/RuizeSun/class_score/releases)** 的发布说明。

发版前请先在 `CHANGELOG.md` 顶部新增 `## <版本号> · <日期>` 段落（CI 会校验对应版本段存在，缺失时不会发布）。

## 🤝 贡献

欢迎提交 Issue 和 Pull Request！

## 📄 许可证

本项目采用 **GNU General Public License v3.0 or later**（GPL-3.0-or-later，SPDX：`GPL-3.0-or-later`），许可证全文见 [LICENSE](LICENSE)。

Copyright (C) 2026 RuizeSun

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with this program. If not, see <https://www.gnu.org/licenses/>.

- 分发本软件或其衍生作品时，须随附本许可证副本并提供对应源码。
- `third_party/liquid_glass_widgets` 等第三方组件仍适用其上游 MIT 许可（与 GPL-3.0 兼容），见各自目录的 `LICENSE` / SPDX 声明。

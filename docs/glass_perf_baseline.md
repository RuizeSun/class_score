# 液态玻璃性能基线（P0）

- 日期：2026-12-20
- 构建：`flutter build windows --profile --dart-define=GLASS_PERF_PROBE=true`（Flutter 3.47.9，AOT profile）
- 测量机：i5-14600KF（14 核 20 线程）/ 32 GB / RTX 3060 / Windows 11 26100，显示器 2560×1440 @ 180 Hz，应用窗口 1280×800 逻辑像素、dpr 1.0
- 数据：本地测试产物（`docs/glass_perf/` 与 `build/` 下的原始 CSV、截图被 `.gitignore` 忽略，不纳入版本库；可用 `tool/` 脚本在本地重新生成）。第三轮 `glass_perf_20261220194705.csv`，第二轮 `glass_perf_20261220194153.csv` 作对照

> 注意：测量机不是目标低配机（教室一体机 i3 + 核显）。这里的绝对值只代表高端机上的基线，
> 用于定位瓶颈和做优化前后对比；低配机上的绝对值需要同一份探针在低配环境另测。

## 一、测量方法

- **探针** `lib/utils/glass_perf_probe.dart`（编译期门控 `GLASS_PERF_PROBE`，release 构建零开销）：
  - `frame` 行：每帧 `FrameTiming`（UI build / raster / totalSpan / vsync）。
  - `layer` 行：每 250ms 遍历 Layer 树，统计 `BackdropFilterLayer`、`PictureLayer`、`OffsetLayer` 数量。
  - `wgt` 行：同时遍历 Element 树，统计 `LightweightLiquidGlass` / `AdaptiveGlass` 实例的 `settings.blur` 分布。
  - `mark` 行：场景边界打点（动作起止各一个）。
- **自动驱动** `lib/utils/glass_perf_autopilot.dart`（同一编译期门控）：应用内合成指针事件（`WidgetsBinding.handlePointerEvent`）点击底栏、打开解锁浮层、拖动底栏；用 `Ticker` 每帧 `jumpTo` 驱动列表滚动。走完整的 hit-test、手势、setState、布局、着色、合成路径。CUA 对新建应用的访问审批超时，故未用桌面自动化。
- **隔离演示库** `tool/glass_perf_seed.dart`：写入 `build/windows/x64/runner/Profile/data/score.db`（8 组 / 48 学生 / 10 评分项 / 300 条评分记录 + 临时解锁码），不接触任何真实用户数据。
- **分析** `tool/glass_perf_analyze.py`（帧统计，按 mark 切窗口）、`tool/glass_perf_bfl.py`、`tool/glass_perf_wgt.py`（层与控件归因）。

复现：

```powershell
$env:GLASS_PERF_DB_DIR = "D:\Code\class_score\build\windows\x64\runner\Profile\data"
.fvm\flutter_sdk\bin\flutter.bat test tool\glass_perf_seed.dart
.fvm\flutter_sdk\bin\flutter.bat build windows --profile --dart-define=GLASS_PERF_PROBE=true
# 直接运行 build\windows\x64\runner\Profile\class_score.exe，约 45 秒后自动退出
python tool\glass_perf_analyze.py build\windows\x64\runner\Profile\data\glass_perf_<stamp>.csv
```

## 二、第三轮基线（单位 ms；backdrop 为该窗口 Layer 采样中位数/最大值）

| 场景 | 时长s | 帧数 | FPS | build P50 | build P95 | raster P50 | raster P95 | raster max | raster>16.7 | raster>33.3 | backdrop 中位 | backdrop max |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| idle_locked_home | 3.9 | 23 | 5.9 | 0.57 | 0.94 | 8.99 | 11.72 | 12.91 | 0 | 0 | 0.0 | 3 |
| unlock_overlay_idle | 5.0 | 16 | 3.2 | 0.56 | 1.22 | 6.95 | 9.01 | 9.60 | 0 | 0 | 3.0 | 3 |
| idle_home_unlocked | 4.4 | 46 | 10.4 | 0.70 | 1.71 | 11.26 | 21.22 | 23.77 | 12 | 0 | 1.0 | 9 |
| score_idle | 2.1 | 0 | — | — | — | — | — | — | 0 | 0 | 9.0 | 9 |
| score_scroll | 3.2 | 177 | 55.7 | 1.90 | 2.51 | 10.88 | 13.00 | 19.90 | 2 | 0 | 9.0 | 9 |
| query_idle | 2.0 | 12 | 5.9 | 1.20 | 1.64 | 22.59 | 24.70 | 25.89 | 12 | 0 | 39.0 | 39 |
| query_scroll | 3.1 | 108 | 35.4 | 2.78 | 6.29 | 26.12 | 34.36 | 38.09 | 108 | 14 | 42.0 | 42 |
| settings_idle | 2.0 | 0 | — | — | — | — | — | — | 0 | 0 | 1.0 | 1 |
| settings_scroll | 3.0 | 196 | 64.3 | 0.38 | 1.88 | 4.50 | 5.82 | 7.70 | 0 | 0 | 1.0 | 1 |
| drag_bar | 2.8 | 92 | 33.1 | 0.56 | 0.82 | 4.15 | 6.11 | 6.91 | 0 | 0 | 1.0 | 1 |
| drag_bar_end | 1.4 | 22 | 15.3 | 1.35 | 4.79 | 22.90 | 46.34 | 70.77 | 17 | 4 | 39.0 | 47 |
| idle_after_drag | 3.0 | 0 | — | — | — | — | — | — | 0 | 0 | 39.0 | 39 |

说明：

- 本机显示器 180 Hz，Flutter 按显示器 vsync 调度，因此表中的 FPS 可以超过 60；
  `raster>16.7` 是「超过 60 Hz 预算（16.7ms）」的帧数，不是相对 180 Hz 预算。
- 静止窗口帧数为 0 表示「真的没有任何帧被调度」，不是 0 FPS 的卡顿。
- `drag_bar_end` 是松手后切到查询页的过渡（含切页动画与查询页首次构建），不是拖动本身。
- `score_idle`/`query_idle` 等窗口里仍可能含切页后的延迟构建或数据加载完成的刷新。

第二轮（19:41:53）对照，波动说明单轮有噪声：

| 场景 | 帧数/时长 | FPS | raster P50 | raster P95 | raster>16.7 | backdrop 中位 |
|---|---|---|---|---|---|---|
| score_scroll | 341 / 3.1s | 110.9 | 3.96 | 10.79 | 2 | 9 |
| query_scroll | 222 / 3.0s | 73.0 | 10.45 | 20.79 | 29 | 42 |
| settings_scroll | 457 / 3.0s | 150.3 | 1.86 | 2.75 | 0 | 1 |
| drag_bar | 135 / 1.7s | 79.4 | 1.65 | 2.55 | 0 | 1 |

## 三、关键发现

### 1. 常驻 `BackdropFilterLayer` 数量与 raster 耗时强相关

| 页面 | 常驻 backdrop 层数 | 滚动时 raster P95（第三轮 / 第二轮） |
|---|---|---|
| 设置页 | 1（仅底栏） | 5.82 / 2.75 |
| 评分页 | 9（8 个轻玻璃 + 底栏） | 13.00 / 10.79 |
| 查询页 | 39–42 | 34.36 / 20.79 |
| 解锁浮层 | 3（底栏 + 解锁卡片 + 另一层） | 空闲 raster P95 9.01 |

查询页是唯一明显掉帧的场景：第三轮 108/108 帧 raster 超过 16.7ms、14 帧超过 33.3ms，raster P50 已达 26ms。
评分页 9 层、设置页 1 层都明显更轻。

### 2. 根因：`blur: 0` 的「轻玻璃」在标准档被库重新抬回 blur ≈ 1.5

`third_party/liquid_glass_widgets/lib/widgets/shared/adaptive_glass.dart` 的 `_withoutNativeMaterial`：

```dart
blur: math.max(settings.blur, settings.frost * GlassFrostBudget.blurPerFrost)
```

`GlassFrostBudget.blurPerFrost = 0.25`。项目里的「轻玻璃」是 `blur: 0, frost: 6`，于是标准档路径把它算成
`max(0, 6 × 0.25) = 1.5`，`LightweightLiquidGlass.paint` 仍会 `pushLayer(BackdropFilterLayer)`。

探针 Element 树统计与此吻合：查询页可见的 38 个轻玻璃控件 + 底栏，正好对应 39 个 `BackdropFilterLayer`；
`wgt` 行里 61 个 `LightweightLiquidGlass` 的 blur 全是 1.5 取整后的 2，底栏是 8。

**这与项目里 `denseGlassButtonSettings` / `_fieldGlassSettings` 注释及 `HANDOFF.md` 中「blur 归零后这些控件不再产生任何合成层」的结论相反。**
之前在 Windows 上强制 standard 后，所谓「轻玻璃零合成层」实际上没有兑现。

### 3. 拖动底栏本身不是瓶颈（修正原假设）

`drag_bar` 窗口：raster P50 4.15ms / P95 6.11ms，0 帧超 16.7ms（第二轮更快：P95 2.55ms）。
拖动期间只有 1 个 backdrop（底栏），「拖动每帧重建整条轨道」在当前机器上代价很小。
原先 P1 设想的「拖动重建优化」优先级应下调；真正的开销集中在查询页的 39–42 个 backdrop。

### 4. 解锁浮层

浮层打开并静止时 3 个 `BackdropFilterLayer`，raster P95 9.01ms，没有掉帧。
整窗模糊（`BackdropFilter`）本身在这台机器上不算贵；贵的是「几十个控件各推一层」。

### 5. 静止时仍有零星重绘

`idle_locked_home` 23 帧 / 3.9s（约 6 fps）、`unlock_overlay_idle` 16 帧 / 5.0s、`idle_home_unlocked` 46 帧 / 4.4s（约 10 fps），
而 `score_idle`、`settings_idle`、`idle_after_drag` 都是 0 帧。说明锁定态主页/解锁浮层/解锁后的主页上存在周期性重绘源
（可能是桌面课表每秒 tick、状态栏或动画），值得在 P1 用 Timeline 定位；查询页 idle 的 12 帧可能含数据加载完成后的刷新。

## 四、对 P1 的建议（按本次数据调整）

1. **最高优先：让「轻玻璃」真的不推层。** 在本地 fork 的 `_withoutNativeMaterial` 里改为
   `blur: settings.blur > 0 ? math.max(settings.blur, settings.frost * blurPerFrost) : 0`（或等价的「不抬升」逻辑），
   然后逐页目视确认 `blur: 0, frost: 6` 的观感没有退化（frost 仍是着色器 uniform，理论上不依赖 BackdropFilter）。
   预期收益：查询页 39–42 层 → 1 层（底栏），评分页 9 → 1；这是从根上兑现原有优化意图。
2. **回归守卫**：把 `glass_perf_guard_test.dart` 的「成排控件 blur = 0」升级为「标准档最终传给
   `LightweightLiquidGlass` 的 blur 为 0」（或直接断言 `_withoutNativeMaterial` 不抬升 blur）。
3. **复测**：改完用同一探针、同一场景再跑两轮，对比 `query_scroll` raster P95 与超预算帧数。
4. 拖动底栏重建、玻璃参数对象稳定性：在当前数据下收益小，降为低优先级。
5. 静止时零星重绘（主页约 6–10 fps）：单独用 DevTools Timeline 定位重绘源，不急着改。

## 五、局限

- 仅在高配主机（RTX 3060、180 Hz）上测过；低配 i3 + 核显的真实绝对值需在低配环境复测。
- 合成拖动的 move 事件率约 60 Hz（每步约 16ms），低于真实鼠标/触摸的回报率；拖动结论仅代表该事件率。
- 自动驱动未覆盖：打开下拉菜单/GlassMenu、GlassDialog、多端同步运行中、窗口缩放等场景。
- `totalSpan` 受 vsync 调度影响较大，本报告以 build / raster 为准。

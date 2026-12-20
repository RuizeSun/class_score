# 液态玻璃性能基线 — 低配虚拟机（VMware / Windows 10）

- 日期：2026-12-20
- 虚拟机：`<vm-dir>\LowProfile.vmx`（VMware Workstation，NAT，`<虚拟机IP>`）
- 成功配置：**2 vCPU / 4 GB 内存 / 1 GB 显存**（`vmotion.svga.graphicsMemoryKB = 1048576`），Windows 10 专业版 19045，DPI 96%
- 显卡：VMware SVGA 3D（Broadcom，驱动 9.17.11.3，WDDM 2.0，Feature Level 11_0，dxdiag 显示 Shared Memory 1024 MB），1718×918 @ 60 Hz
- 构建：同一份 profile 探针构建（`GLASS_PERF_PROBE=true`），自动驱动跑固定场景
- 原始日志（本地测试产物，未纳入版本库；`docs/glass_perf/` 已被 `.gitignore` 忽略）：
  - `vm_run6_1gb_vram_20261220201221.csv`（成功）
  - `vm_run7_1gb_vram_20261220201336.csv`（成功，与 run6 一致）
  - `vm_run5_1gb_vram_20261220201053.csv`（成功退出，但查询页 raster 计时异常，见下）

## 一、显存与崩溃（256 MB → 1 GB）

在 256 MB 显存下，同一份二进制在虚拟机里 **4 次运行全部崩溃**：

| 配置 | 次数 | 结果 |
|---|---|---|
| 1 vCPU / 2 GB / 256 MB 显存 | 3 次 | 退出码 `0xC0000409`（-1073740791），事件日志：`flutter_windows.dll` 偏移 `0x1034119`；存活 7 s / 19.0 s / 18.9 s；RAM 峰值 289–307 MB |
| 2 vCPU / 4 GB / 256 MB 显存 | 1 次 | 同样 `0xC0000409` @ `flutter_windows.dll+0x1034119`，存活 18.5 s，RAM 峰值 284 MB |

崩溃点：第 1 次在解锁浮层刚显示时；第 2–4 次都在解锁后切到评分页的过渡中（日志 marks 到 `idle_home_unlocked` 后约 3 s）。主机（RTX 3060）同一二进制 4 轮全部正常。

改为 **1 GB 显存** 后（2 vCPU / 4 GB 保持不变）：

| 次数 | 结果 | 耗时 | RAM 峰值 |
|---|---|---|---|
| run5 | 退出码 0，marks 齐全 | 44.5 s | 1124 MB |
| run6 | 退出码 0，marks 齐全 | 44.3 s | 1002 MB |
| run7 | 退出码 0，marks 齐全 | 44.3 s | — |

**结论：显存从 256 MB 提到 1 GB 是崩溃消失的关键变量**（2 vCPU/4 GB + 256 MB 仍崩；改显存后连续 3 次正常）。内存 4 GB 也可能是成功条件之一（未单独测 1 GB 显存 + 2 GB 内存）。

## 二、虚拟机基线数据（2 vCPU / 4 GB / 1 GB 显存，60 Hz）

run6 与 run7 一致，下表为两次数值；`>16.7ms` 是超过 60 Hz 预算的 raster 帧数。

| 场景 | 帧数（run6 / run7） | FPS | raster P50（ms） | raster P95（ms） | raster max（ms） | raster>16.7 | backdrop 中位 |
|---|---|---|---|---|---|---|---|
| idle_locked_home | 15 / 17 | 3.9–4.4 | 26.8 / 23.3 | 45.0 / 38.9 | 48.6 / 43.6 | 12 / 13 | 0（max 3） |
| unlock_overlay_idle | 14 / 15 | 2.9–3.1 | 11.3 / 14.3 | 24.0 / 23.0 | 24.8 / 23.6 | 6 / 4 | 3 |
| idle_home_unlocked | 24 / 28 | 5.5–6.4 | 33.6 / 28.8 | 74.3 / 66.1 | 98.5 / 84.2 | 18 / 21 | 1 |
| score_scroll | 141 / 129 | 46.8 / 42.6 | 18.3 / 20.7 | 42.8 / 40.8 | 56.9 / 66.9 | 92 / 113 | 9 |
| query_idle | 3 / 3 | 1.5 | 98.2 / 102.1 | 100.1 / 107.4 | 100.4 / 108.0 | 3 / 3 | 39 |
| query_scroll | 30 / 29 | 9.7 / 9.5 | 95.0 / 99.3 | 121.3 / 127.2 | 146.2 / 152.2 | 30 / 29 | 42 |
| settings_scroll | 175 / 175 | 58.2 / 57.9 | 4.75 / 4.89 | 6.29 / 6.76 | 20.6 / 10.7 | 1 / 0 | 1 |
| drag_bar | 79 / 80 | 53.7 / 54.6 | 4.50 / 4.60 | 6.38 / 6.50 | 8.75 / 12.54 | 0 / 0 | 1 |
| idle_after_drag | 0 / 0 | — | — | — | — | 0 | 39 |

`score_idle`、`settings_idle`、`idle_after_drag` 均为 0 帧（真正静止不重绘）。
`*_scroll_end` 与 `drag_bar_end` 窗口是松手后/切换页面的过渡（含切页动画与下一页首次构建），不计入稳态。

## 三、与主机基线的对比

| 场景 | 主机 RTX 3060（180 Hz，第三轮） | 虚拟机（60 Hz，run6/run7） |
|---|---|---|
| score_scroll | 55.7 fps，raster P50 10.9 ms / P95 13.0 ms | 42.6–46.8 fps，raster P50 18.3–20.7 ms / P95 40.8–42.8 ms |
| query_scroll | 35.4 fps（第二轮 73 fps），raster P50 26.1 ms / P95 34.4 ms（第二轮 20.8 ms） | **9.5–9.7 fps，raster P50 95–99 ms / P95 121–127 ms** |
| settings_scroll | 64.3 fps，raster P50 4.50 ms / P95 5.82 ms | 57.9–58.2 fps，raster P50 4.75–4.89 ms / P95 6.29–6.76 ms |
| drag_bar | 33.1 fps（第二轮 79.4 fps），raster P95 6.11 ms | 53.7–54.6 fps，raster P95 6.38–6.50 ms |

（主机与虚拟机刷新率不同：主机 180 Hz，虚拟机 60 Hz；帧率数字只能粗比。）

**虚拟机上的结论与主机一致，而且差距更大：**

1. **查询页（39–42 个 `BackdropFilterLayer`）是绝对瓶颈**：滚动只有约 9.6 fps，单帧 raster 约 95–100 ms；页面静止时单帧也要约 100 ms。run6/run7 都复现。
2. **评分页（9 个层）次之**：滚动约 43–47 fps，raster P50 约 18–21 ms。
3. **设置页（1 个层，仅底栏）基本满帧**：约 58 fps，raster P95 约 6.5 ms。
4. **拖动底栏本身不慢**：约 54 fps，raster P95 约 6.4 ms。
5. 查询页截图（运行中 27 s 截取）显示界面渲染完全正常，不是白屏或退化。

因此 P1 的首选仍是**让「轻玻璃」真的不推 `BackdropFilterLayer`**（本地 fork 里 blur=0 时不再按 frost×0.25 抬升）；在低配虚拟机上预期收益比主机更明显——查询页 42 个层 → 1 个层。

## 四、测量注意

- **run5 的查询页 raster 计时异常**：`query_idle` 出现 282/554 ms 长帧后，从第 191 帧起 raster 一直只有 0.02–0.08 ms（totalSpan 曾 555 ms，自相矛盾），query_scroll 记成 59 fps。run6/run7 没有这个现象（raster P50 95–99 ms）。run5 的查询页/其后 raster 数值不可信，已弃用；run6/run7 为准。
- 虚拟机内单次测量仍有波动（如 idle 窗口 15–28 帧），结论以两次一致的数据为准。
- 虚拟 GPU（VMware SVGA 3D）借主机 RTX 3060 的 3D 加速，不等同于真实教室一体机的 Intel 核显；绝对值仅作低配参考，相对关系（层数 ↔ raster）与主机一致。
- 显存 ≥ 1 GB 是该虚拟机稳定运行本应用的前提（256 MB 时 `flutter_windows.dll` fail-fast 0xC0000409）。

## 五、虚拟机内 CUA 代理（本次使用的通道）

主机 CUA 无法向 VMware 客户机注入输入（窗口定向鼠标为 window-message 路线、键盘报 Win32 error 5、系统输入关闭）。本次改用虚拟机内 Python 代理 `tool/vm_cua_agent.py`（交付副本 `build/vm_agent/vm_cua_agent.py`，仅标准库，Python 3.13）：
- `GET /api/status`、`/api/screenshot`（全屏 PNG）、`/api/click|move|drag|scroll|key|type`、`POST /api/shell`、`/api/read`、`/api/quit`；
- 主机侧 `tool/vm_cua_client.py` 调用（默认 `http://127.0.0.1:8766`，用环境变量 `VM_CUA_HOST=http://<虚拟机IP>:8766` 指向虚拟机）；
- 主机 HTTP 服务（端口 8765，`build/vm_agent/`）提供测试包，虚拟机内 `Invoke-WebRequest` 下载约 0.5 s；
- 运行截图：`build/vm_shot_query.png`（查询页）、`build/vm_shot_settings.png`（设置页）。

复现（虚拟机内）：
```powershell
python vm_cua_agent.py          # 需要 Python 3（64 位），无需第三方包
```
主机侧：
```powershell
python tool\vm_cua_client.py status
python tool\vm_cua_client.py shellfile build\vm_run_wait.ps1
python tool\vm_cua_client.py read '<用户目录>\glass_perf_vm\app\data\glass_perf_xxx.csv' > out.csv
```

## 六、P1 修复与复测（2026-12-20 晚）

修改：`third_party/liquid_glass_widgets/lib/widgets/shared/adaptive_glass.dart` 的 `_withoutNativeMaterial`：

```dart
blur: settings.blur > 0
    ? math.max(settings.blur, settings.frost * GlassFrostBudget.blurPerFrost)
    : 0,
```

（其余 rimLight / bodyShade 映射不变；显式 blur > 0 的玻璃不变。守卫 `test/glass_perf_guard_test.dart` 新增断言。）

虚拟机复测（同一 2 vCPU / 4 GB / 1 GB 显存，run8 `docs/glass_perf/vm_run8_fixed_20261220201902.csv`）：

| 场景 | 修复前（run6/run7） | 修复后（run8） |
|---|---|---|
| score_scroll | 42.6–46.8 fps，raster P50 18.3–20.7 ms | **58.3 fps，raster P50 7.42 ms / P95 11.01 ms** |
| query_scroll | 9.5–9.7 fps，raster P50 95–99 ms | **45.9 fps，raster P50 20.23 ms / P95 24.08 ms** |
| settings_scroll | 57.9–58.2 fps，raster P50 4.75–4.89 ms | 58.2 fps，raster P50 4.42 ms / P95 5.76 ms |
| drag_bar | 53.7–54.6 fps，raster P50 4.50–4.60 ms | 54.5 fps，raster P50 4.17 ms / P95 5.59 ms |
| 各页面 backdrop 中位 | query 42 / score 9 / settings 1 | **全部 1（仅底栏）** |
| RAM 峰值 | 1002–1124 MB | **492 MB** |

观感对比：虚拟机修改前后同页面截图（`build/vm_shot_query.png` vs `vm_shot_query_fixed.png`、`vm_shot_settings.png` vs `vm_shot_settings_fixed.png`）——设置页整窗最大差 4/255，查询页底部栏完全一致，查询页工具栏平均差 1.02/255、0.75% 像素 >24（集中在文字行）；肉眼一致。

主机复测（profile，`build/windows/x64/runner/Profile/data/glass_perf_20261220201744.csv`）：query_scroll 35.4→153.5 fps（raster P50 26.1→4.29 ms、P95 34.4→5.58 ms、超 16.7 ms 帧 108→0）；score_scroll 55.7→58.9 fps；settings_scroll 64.3→157.2 fps；drag_bar 33.1→87.2 fps。

桌面实测包：虚拟机桌面上的 `class_score_glass_fix\` 文件夹（快捷方式 `class_score_glass_fix.lnk`），release 构建（无探针 / 无自动驱动），演示库解锁码 000000。

## 七、按压错位回归与修复（同日晚）

用户实测发现：P1 取消 blur 抬升后，“班级图表分析”（prominent 按钮）按下时外圈描边与主体错位（2026-11-24 记录过的旧问题）。

根因：`blur > 0` 时 `LightweightLiquidGlass.paint` 走 `pushLayer(BackdropFilterLayer)`，shader 在独立图层的 canvas 下绘制；`blur = 0` 时直接在父级 canvas 上绘制，祖先 `Transform.scale`（按钮按压放大 `LiquidStretch`）进入 `canvas.getTransform()`，shader 的 `uOrigin/uScale` 与裁剪、绘制区域不一致。

修复（`third_party/liquid_glass_widgets/lib/widgets/shared/lightweight_liquid_glass.dart`）：

- `alwaysNeedsCompositing => _shader != null && !_skipBlur`；
- `paint` 的 `blur = 0` 分支也 `context.pushLayer(ContainerLayer(), ...)`——普通容器层不做整窗背景拷贝/模糊，`BackdropFilterLayer` 仍为 0。

虚拟机复测（run9 `docs/glass_perf/vm_run9_container_fix.csv`，同配置）：

| 场景 | run8（无 ContainerLayer） | run9（含 ContainerLayer） |
|---|---|---|
| score_scroll | 58.3 fps，raster P50 7.42 / P95 11.01 ms | 57.9 fps，P50 7.53 / P95 10.07 ms |
| query_scroll | 45.9 fps，raster P50 20.23 / P95 24.08 ms | 48.6 fps，P50 19.73 / P95 23.40 ms |
| settings_scroll | 58.2 fps，P50 4.42 / P95 5.76 ms | 57.9 fps，P50 4.80 / P95 6.36 ms |
| drag_bar | 54.5 fps，P50 4.17 / P95 5.59 ms | 53.8 fps，P50 4.45 / P95 6.06 ms |
| 各页面 backdrop 中位 | 全部 1（仅底栏） | 全部 1（仅底栏） |
| RAM 峰值 | 492 MB | 484 MB |

观感：在虚拟机里按住“班级图表分析”按钮期间截图（`build/vm_shot_press_crop.png`），按钮是完整的紫色胶囊，外圈与主体不再错位。桌面 release 已重新部署。

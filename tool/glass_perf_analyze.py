"""P0 液态玻璃性能基线：解析探针 CSV 并按场景窗口汇总。

用法：
    python tool/glass_perf_analyze.py <glass_perf_xxx.csv> --scenarios scenarios.json
    python tool/glass_perf_analyze.py <glass_perf_xxx.csv> --dump        # 看原始时间线概览

scenarios.json 是场景列表，时间用「相对探针启动的毫秒」：
    [{"name": "idle_home", "start_ms": 12000, "end_ms": 17000}, ...]
窗口边界与探针日志的 ts_ms 同一坐标系（= 系统 epoch 毫秒 - 日志头 start_ms）。
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def pct(values, p):
    if not values:
        return 0.0
    s = sorted(values)
    k = (len(s) - 1) * p
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


def parse_log(path):
    start_ms = None
    frames = []  # (ts_ms, build_us, raster_us, total_us, vsync_us)
    layers = []  # (ts_ms, total, backdrop, picture, offset, width, height, dpr)
    marks = []  # (ts_ms, name)
    for raw in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#"):
            for token in line.split():
                if token.startswith("start_ms="):
                    start_ms = int(token.split("=", 1)[1])
            continue
        parts = line.split(",")
        try:
            if parts[0] == "frame":
                frames.append(
                    (int(parts[1]), int(parts[3]), int(parts[4]), int(parts[5]), int(parts[6]))
                )
            elif parts[0] == "layer":
                layers.append(
                    (
                        int(parts[1]),
                        int(parts[2]),
                        int(parts[3]),
                        int(parts[4]),
                        int(parts[5]),
                        float(parts[6]),
                        float(parts[7]),
                        float(parts[8]),
                    )
                )
            elif parts[0] == "mark":
                marks.append((int(parts[1]), parts[2]))
        except (IndexError, ValueError):
            continue
    return start_ms, frames, layers, marks


def summarize(name, frames, layers, start_ms, end_ms):
    fs = [f for f in frames if start_ms <= f[0] <= end_ms]
    ls = [l for l in layers if start_ms <= l[0] <= end_ms]
    dur = max((end_ms - start_ms) / 1000.0, 1e-9)
    build = [f[1] / 1000.0 for f in fs]
    raster = [f[2] / 1000.0 for f in fs]
    total = [f[3] / 1000.0 for f in fs]
    bd = [l[2] for l in ls]
    pic = [l[3] for l in ls]
    tot = [l[1] for l in ls]
    return {
        "name": name,
        "window_s": dur,
        "frames": len(fs),
        "fps": len(fs) / dur,
        "build_p50": pct(build, 0.50),
        "build_p95": pct(build, 0.95),
        "build_max": max(build) if build else 0.0,
        "raster_p50": pct(raster, 0.50),
        "raster_p95": pct(raster, 0.95),
        "raster_max": max(raster) if raster else 0.0,
        "total_p50": pct(total, 0.50),
        "total_p95": pct(total, 0.95),
        "total_max": max(total) if total else 0.0,
        "over16_raster": sum(1 for v in raster if v > 16.7),
        "over33_raster": sum(1 for v in raster if v > 33.3),
        "over16_total": sum(1 for v in total if v > 16.7),
        "backdrop_min": min(bd) if bd else 0,
        "backdrop_med": pct(bd, 0.5) if bd else 0.0,
        "backdrop_max": max(bd) if bd else 0,
        "picture_med": pct(pic, 0.5) if pic else 0.0,
        "layers_med": pct(tot, 0.5) if tot else 0.0,
        "layer_samples": len(ls),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--scenarios")
    ap.add_argument("--dump", action="store_true")
    args = ap.parse_args()

    start_ms, frames, layers, marks = parse_log(args.log)
    if start_ms is None:
        # 兼容旧格式：从第一条数据推断（不精确，仅兜底）
        first = frames[0][0] if frames else 0
        start_ms = 0
    print(f"# 日志 {args.log}")
    print(f"start_epoch_ms={start_ms} frames={len(frames)} layer_samples={len(layers)}")
    if frames:
        print(
            f"时间跨度: {frames[0][0]}ms .. {frames[-1][0]}ms "
            f"({(frames[-1][0]-frames[0][0])/1000:.1f}s)"
        )

    if marks:
        print("marks: " + ", ".join(f"{name}@{ts}ms" for ts, name in marks))

    if args.dump:
        # 每 1 秒聚合一行，便于肉眼找空闲/活动区间
        print("\n## 时间线（1s 桶：帧数 / raster P50 / raster max / backdrop 中位）")
        if frames:
            t0 = frames[0][0]
            t_end = frames[-1][0]
            bucket = 1000
            t = (t0 // bucket) * bucket
            while t <= t_end:
                fs = [f for f in frames if t <= f[0] < t + bucket]
                ls = [l for l in layers if t <= l[0] < t + bucket]
                r = [f[2] / 1000.0 for f in fs]
                bd = [l[2] for l in ls]
                print(
                    f"{t:>7}ms  frames={len(fs):>3}  raster_p50={pct(r,0.5):>5.2f}  "
                    f"raster_max={(max(r) if r else 0):>6.2f}  "
                    f"backdrop_med={(pct(bd,0.5) if bd else 0):>4.1f}"
                )
                t += bucket
        return

    if args.scenarios:
        scenarios = json.loads(Path(args.scenarios).read_text(encoding="utf-8"))
    elif marks:
        # 自动按 mark 切窗口：每个 mark 到下一个 mark（最后一个到日志末尾）。
        last_ts = max([f[0] for f in frames] + [l[0] for l in layers] + [0]) + 1
        scenarios = []
        for i, (ts, name) in enumerate(marks):
            end = marks[i + 1][0] if i + 1 < len(marks) else last_ts
            scenarios.append({"name": name, "start_ms": ts, "end_ms": end})
    else:
        print("未提供 --scenarios 且日志里没有 mark，仅输出总览。")
        s = summarize("all", frames, layers, -10**12, 10**12)
        for k, v in s.items():
            print(f"{k}: {v}")
        return

    rows = [summarize(s["name"], frames, layers, s["start_ms"], s["end_ms"]) for s in scenarios]
    cols = [
        ("name", "场景", "s"),
        ("window_s", "时长s", ".1f"),
        ("frames", "帧数", "d"),
        ("fps", "FPS", ".1f"),
        ("build_p50", "build P50", ".2f"),
        ("build_p95", "build P95", ".2f"),
        ("raster_p50", "raster P50", ".2f"),
        ("raster_p95", "raster P95", ".2f"),
        ("raster_max", "raster max", ".2f"),
        ("total_p95", "total P95", ".2f"),
        ("over16_raster", "raster>16.7", "d"),
        ("over33_raster", "raster>33.3", "d"),
        ("backdrop_med", "backdrop 中位", ".1f"),
        ("backdrop_max", "backdrop max", "d"),
    ]
    header = "| " + " | ".join(c[1] for c in cols) + " |"
    sep = "|" + "|".join(["---"] * len(cols)) + "|"
    print("\n" + header)
    print(sep)
    for r in rows:
        cells = []
        for key, _, fmt in cols:
            v = r[key]
            cells.append(v if fmt == "s" else format(v, fmt))
        print("| " + " | ".join(cells) + " |")
    print("\n单位：ms（raster/build/total）；backdrop = 该窗口内 layer 采样到的 BackdropFilterLayer 数量中位数/最大值。")


if __name__ == "__main__":
    sys.exit(main())

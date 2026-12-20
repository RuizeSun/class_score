"""统计探针日志里 BackdropFilterLayer 的滤镜参数直方图（按场景窗口）。"""
import sys
from collections import defaultdict
from pathlib import Path


def median(values):
    if not values:
        return 0.0
    s = sorted(values)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def main():
    path = Path(sys.argv[1])
    marks = []
    # ts -> {filter: count}
    bfl = defaultdict(dict)
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        parts = raw.split(",")
        if not parts:
            continue
        if parts[0] == "mark":
            marks.append((int(parts[1]), parts[2]))
        elif parts[0] == "bfl" and len(parts) >= 4:
            ts = int(parts[1])
            bfl[ts]["".join(parts[3:])] = int(parts[2])
    last = max(bfl) + 1 if bfl else 0
    for i, (ts, name) in enumerate(marks):
        end = marks[i + 1][0] if i + 1 < len(marks) else last
        samples = [bfl[t] for t in bfl if ts <= t < end]
        if not samples:
            print(f"{name}: (no bfl samples)")
            continue
        filters = sorted({k for s in samples for k in s})
        parts = []
        for f in filters:
            counts = [s.get(f, 0) for s in samples]
            parts.append(f"{f} ×med={median(counts):g} max={max(counts)}")
        print(f"{name} [{end-ts}ms, {len(samples)} samples]: " + " | ".join(parts))


if __name__ == "__main__":
    main()

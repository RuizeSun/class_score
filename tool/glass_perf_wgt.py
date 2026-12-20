"""按场景统计 Element 树里玻璃控件的 blur 分布（探针 wgt 行）。"""
import sys
from collections import Counter
from pathlib import Path


def median(values):
    if not values:
        return 0
    s = sorted(values)
    return s[len(s) // 2]


def main():
    path = Path(sys.argv[1])
    marks = []
    rows = []  # (ts, lwTotal, lwBlurPositive, adaptiveTotal, adaptiveBlurPositive, hist)
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        parts = raw.split(",")
        if not parts:
            continue
        try:
            if parts[0] == "mark":
                marks.append((int(parts[1]), parts[2]))
            elif parts[0] == "wgt" and len(parts) >= 7:
                rows.append(
                    (
                        int(parts[1]),
                        int(parts[2]),
                        int(parts[3]),
                        int(parts[4]),
                        int(parts[5]),
                        ",".join(parts[6:]).strip(),
                    )
                )
        except ValueError:
            continue
    last = max(r[0] for r in rows) + 1 if rows else 0
    for i, (ts, name) in enumerate(marks):
        end = marks[i + 1][0] if i + 1 < len(marks) else last
        win = [r for r in rows if ts <= r[0] < end]
        if not win:
            print(f"{name}: (no wgt samples)")
            continue
        hist_mode = Counter(r[5] for r in win).most_common(1)[0][0]
        print(
            f"{name}: lwTotal={median([r[1] for r in win])} "
            f"lwBlur>0={median([r[2] for r in win])} "
            f"adaptiveTotal={median([r[3] for r in win])} "
            f"adaptiveBlur>0={median([r[4] for r in win])} "
            f"hist={hist_mode}"
        )


if __name__ == "__main__":
    main()

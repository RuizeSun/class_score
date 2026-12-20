#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""主机侧小客户端：调用虚拟机内 vm_cua_agent.py 的 HTTP 接口。

用法：
    python tool/vm_cua_client.py status
    python tool/vm_cua_client.py shot out.png
    python tool/vm_cua_client.py shell "<powershell 命令>"
    python tool/vm_cua_client.py shellfile script.ps1
    python tool/vm_cua_client.py click X Y [left|right] [double]
    python tool/vm_cua_client.py key "WIN+R"
    python tool/vm_cua_client.py type "要输入的文本"
    python tool/vm_cua_client.py drag X1 Y1 X2 Y2
    python tool/vm_cua_client.py scroll X Y DELTA
    python tool/vm_cua_client.py get "/api/status"      # 任意 GET，打印文本
    python tool/vm_cua_client.py quit

默认地址 http://127.0.0.1:8766 ；虚拟机里运行代理时，用环境变量
VM_CUA_HOST=http://<虚拟机IP>:8766 指向它（示例：$env:VM_CUA_HOST="http://<虚拟机IP>:8766"）。
"""
from __future__ import annotations

import os
import sys
import urllib.parse
import urllib.request

BASE = os.environ.get("VM_CUA_HOST", "http://127.0.0.1:8766").rstrip("/")


def call(path: str, body: bytes | None = None, timeout: float = 240.0) -> bytes:
    req = urllib.request.Request(BASE + path, data=body)
    if body is not None:
        req.add_header("Content-Type", "text/plain; charset=utf-8")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def q(text: str) -> str:
    return urllib.parse.quote(text, safe="")


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    cmd = args[0]
    if cmd == "status":
        print(call("/api/status").decode("utf-8", errors="replace"))
    elif cmd == "get":
        print(call(args[1]).decode("utf-8", errors="replace"))
    elif cmd == "shot":
        out = args[1] if len(args) > 1 else "vm_shot.png"
        data = call("/api/screenshot", timeout=120)
        with open(out, "wb") as f:
            f.write(data)
        print("saved %s (%d bytes)" % (out, len(data)))
    elif cmd == "shell":
        text = " ".join(args[1:])
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        print(call("/api/shell", body=text.encode("utf-8")).decode("utf-8", errors="replace"))
    elif cmd == "shellfile":
        with open(args[1], "r", encoding="utf-8-sig") as f:
            text = f.read()
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        print(call("/api/shell", body=text.encode("utf-8")).decode("utf-8", errors="replace"))
    elif cmd == "click":
        x, y = args[1], args[2]
        button = args[3] if len(args) > 3 else "left"
        double = "1" if len(args) > 4 and args[4] in ("double", "1", "true") else "0"
        print(call("/api/click?x=%s&y=%s&button=%s&double=%s" % (x, y, button, double)).decode())
    elif cmd == "key":
        print(call("/api/key?keys=" + q(" ".join(args[1:]))).decode())
    elif cmd == "type":
        print(call("/api/type?text=" + q(" ".join(args[1:]))).decode("utf-8", errors="replace"))
    elif cmd == "drag":
        x1, y1, x2, y2 = args[1:5]
        steps = args[5] if len(args) > 5 else "20"
        print(call("/api/drag?x1=%s&y1=%s&x2=%s&y2=%s&steps=%s" % (x1, y1, x2, y2, steps)).decode())
    elif cmd == "scroll":
        x, y, delta = args[1:4]
        print(call("/api/scroll?x=%s&y=%s&delta=%s" % (x, y, delta)).decode())
    elif cmd == "read":
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        print(call("/api/read?path=" + q(args[1])).decode("utf-8", errors="replace"))
    elif cmd == "quit":
        print(call("/api/quit").decode())
    else:
        print("unknown command: " + cmd)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

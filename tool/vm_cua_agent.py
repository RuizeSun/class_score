#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""LowProfile VM 内的 CUA（Computer Use）代理。

用法（在虚拟机里，建议“以管理员身份”运行 PowerShell / CMD）：
    python vm_cua_agent.py
    python vm_cua_agent.py --port 8766

只用 Python 3 标准库（ctypes 调 Win32 API），无需安装任何第三方包。
它在虚拟机内启动一个 HTTP 服务，供主机远程“看见并操作”虚拟机桌面：

安全提示：这是无认证的远程控制接口（截屏、鼠标键盘、执行 PowerShell 命令），
只应在隔离的测试虚拟机（NAT 内网）里临时运行，用完即关；不要绑定到不可信
网络或暴露到公网。

    GET  /                     简易状态页（5 秒自动刷新）
    GET  /api/status           屏幕物理像素尺寸、光标、前台窗口等 JSON
    GET  /api/screenshot       全屏 PNG（物理像素）
    GET  /api/click?x=&y=&button=left&double=0
    GET  /api/move?x=&y=
    GET  /api/drag?x1=&y1=&x2=&y2=&steps=20&holdMs=15
    GET  /api/scroll?x=&y=&delta=-480      （正数向上）
    GET  /api/key?keys=WIN+R               （WIN/CTRL/ALT/SHIFT/ENTER/ESC/TAB/F5/单字符…）
    GET  /api/type?text=...                （剪贴板 + Ctrl+V，支持中文）
    POST /api/shell   body 为 PowerShell 命令文本，返回 stdout/stderr/exit
    GET  /api/read?path=...                读文本文件（UTF-8，最多 4MB）
    GET  /api/quit                         退出代理
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
import zlib
from ctypes import wintypes
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

IS_WINDOWS = os.name == "nt"

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    gdi32 = ctypes.windll.gdi32
    kernel32 = ctypes.windll.kernel32
    # 让进程按物理像素工作（截图与点击坐标一致）。
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            user32.SetProcessDPIAware()
        except Exception:
            pass

    user32.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
    user32.mouse_event.argtypes = [
        wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p,
    ]
    user32.keybd_event.argtypes = [wintypes.BYTE, wintypes.BYTE, wintypes.DWORD, ctypes.c_void_p]
    user32.GetSystemMetrics.argtypes = [ctypes.c_int]
    user32.GetForegroundWindow.restype = wintypes.HWND
    user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    user32.GetWindowTextW.restype = ctypes.c_int
    user32.OpenClipboard.argtypes = [wintypes.HWND]
    user32.SetClipboardData.argtypes = [wintypes.UINT, ctypes.c_void_p]
    user32.SetClipboardData.restype = ctypes.c_void_p
    kernel32.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
    kernel32.GlobalAlloc.restype = ctypes.c_void_p
    kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
    kernel32.GlobalLock.restype = ctypes.c_void_p
    kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
    # GDI（截图）句柄必须按指针宽度声明，否则 64 位下会被截断。
    user32.GetDC.argtypes = [wintypes.HWND]
    user32.GetDC.restype = wintypes.HDC
    user32.ReleaseDC.argtypes = [wintypes.HWND, wintypes.HDC]
    gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
    gdi32.CreateCompatibleDC.restype = wintypes.HDC
    gdi32.CreateCompatibleBitmap.argtypes = [wintypes.HDC, ctypes.c_int, ctypes.c_int]
    gdi32.CreateCompatibleBitmap.restype = wintypes.HBITMAP
    gdi32.SelectObject.argtypes = [wintypes.HDC, wintypes.HGDIOBJ]
    gdi32.SelectObject.restype = wintypes.HGDIOBJ
    gdi32.BitBlt.argtypes = [
        wintypes.HDC, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
        wintypes.HDC, ctypes.c_int, ctypes.c_int, wintypes.DWORD,
    ]
    gdi32.GetDIBits.argtypes = [
        wintypes.HDC, wintypes.HBITMAP, wintypes.UINT, wintypes.UINT,
        ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT,
    ]
    gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]
    gdi32.DeleteDC.argtypes = [wintypes.HDC]

MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_WHEEL = 0x0800
KEYEVENTF_KEYUP = 0x0002
SRCCOPY = 0x00CC0020
CF_UNICODETEXT = 13
GMEM_MOVEABLE = 0x0002

VK = {
    "WIN": 0x5B, "LWIN": 0x5B, "CTRL": 0x11, "CONTROL": 0x11, "ALT": 0x12, "SHIFT": 0x10,
    "ENTER": 0x0D, "RETURN": 0x0D, "ESC": 0x1B, "ESCAPE": 0x1B, "TAB": 0x09,
    "BACKSPACE": 0x08, "BS": 0x08, "DELETE": 0x2E, "DEL": 0x2E,
    "UP": 0x26, "DOWN": 0x28, "LEFT": 0x25, "RIGHT": 0x27,
    "HOME": 0x24, "END": 0x23, "SPACE": 0x20,
}


# ── CUA primitives ──────────────────────────────────────────────────────────

def mouse_click(x: int, y: int, button: str = "left", double: bool = False) -> None:
    user32.SetCursorPos(int(x), int(y))
    time.sleep(0.04)
    right = button == "right"
    down = MOUSEEVENTF_RIGHTDOWN if right else MOUSEEVENTF_LEFTDOWN
    up = MOUSEEVENTF_RIGHTUP if right else MOUSEEVENTF_LEFTUP
    for _ in range(2 if double else 1):
        user32.mouse_event(down, 0, 0, 0, 0)
        time.sleep(0.035)
        user32.mouse_event(up, 0, 0, 0, 0)
        if double:
            time.sleep(0.08)


def mouse_move(x: int, y: int) -> None:
    user32.SetCursorPos(int(x), int(y))


def mouse_drag(x1: int, y1: int, x2: int, y2: int, steps: int = 20, hold_ms: int = 15) -> None:
    steps = max(2, int(steps))
    hold = max(0, int(hold_ms)) / 1000.0
    user32.SetCursorPos(int(x1), int(y1))
    time.sleep(0.06)
    user32.mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0)
    time.sleep(0.06)
    for i in range(1, steps + 1):
        user32.SetCursorPos(int(x1 + (x2 - x1) * i / steps), int(y1 + (y2 - y1) * i / steps))
        time.sleep(hold)
    time.sleep(0.06)
    user32.mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0)


def mouse_scroll(x: int, y: int, delta: int) -> None:
    user32.SetCursorPos(int(x), int(y))
    time.sleep(0.04)
    user32.mouse_event(MOUSEEVENTF_WHEEL, 0, 0, ctypes.c_uint(int(delta)).value, 0)


def _to_vk(name: str) -> int:
    name = name.strip().upper()
    if name in VK:
        return VK[name]
    if len(name) == 1:
        return ord(name)
    if name.startswith("F") and name[1:].isdigit():
        n = int(name[1:])
        if 1 <= n <= 12:
            return 0x6F + n
    return 0


def key_combo(keys: str) -> None:
    if not keys:
        return
    vks = [_to_vk(p) for p in keys.upper().split("+")]
    vks = [v for v in vks if v]
    for vk in vks:
        user32.keybd_event(vk, 0, 0, 0)
    time.sleep(0.05)
    for vk in reversed(vks):
        user32.keybd_event(vk, 0, KEYEVENTF_KEYUP, 0)


def _set_clipboard_text(text: str) -> None:
    data = ctypes.create_unicode_buffer(text)
    size = ctypes.sizeof(data)
    for _ in range(40):
        if user32.OpenClipboard(None):
            break
        time.sleep(0.05)
    else:
        raise RuntimeError("OpenClipboard failed")
    try:
        user32.EmptyClipboard()
        handle = kernel32.GlobalAlloc(GMEM_MOVEABLE, size)
        if not handle:
            raise RuntimeError("GlobalAlloc failed")
        ptr = kernel32.GlobalLock(handle)
        if not ptr:
            raise RuntimeError("GlobalLock failed")
        ctypes.memmove(ptr, data, size)
        kernel32.GlobalUnlock(handle)
        if not user32.SetClipboardData(CF_UNICODETEXT, handle):
            raise RuntimeError("SetClipboardData failed")
    finally:
        user32.CloseClipboard()


def type_text(text: str) -> str:
    try:
        _set_clipboard_text(text)
    except Exception as exc:  # noqa: BLE001
        return "clipboard error: %s" % exc
    time.sleep(0.12)
    user32.keybd_event(0x11, 0, 0, 0)   # Ctrl
    user32.keybd_event(0x56, 0, 0, 0)   # V
    time.sleep(0.05)
    user32.keybd_event(0x56, 0, KEYEVENTF_KEYUP, 0)
    user32.keybd_event(0x11, 0, KEYEVENTF_KEYUP, 0)
    return "ok"


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def screenshot_png() -> bytes:
    """用 GDI BitBlt 截全屏，编码成 PNG（纯标准库）。"""
    width = user32.GetSystemMetrics(0)
    height = user32.GetSystemMetrics(1)
    hdc = user32.GetDC(None)
    mem_dc = gdi32.CreateCompatibleDC(hdc)
    bmp = gdi32.CreateCompatibleBitmap(hdc, width, height)
    old = gdi32.SelectObject(mem_dc, bmp)
    try:
        gdi32.BitBlt(mem_dc, 0, 0, width, height, hdc, 0, 0, SRCCOPY)

        class BITMAPINFOHEADER(ctypes.Structure):
            _fields_ = [
                ("biSize", wintypes.DWORD), ("biWidth", wintypes.LONG), ("biHeight", wintypes.LONG),
                ("biPlanes", wintypes.WORD), ("biBitCount", wintypes.WORD), ("biCompression", wintypes.DWORD),
                ("biSizeImage", wintypes.DWORD), ("biXPelsPerMeter", wintypes.LONG),
                ("biYPelsPerMeter", wintypes.LONG), ("biClrUsed", wintypes.DWORD), ("biClrImportant", wintypes.DWORD),
            ]

        class BITMAPINFO(ctypes.Structure):
            _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wintypes.DWORD * 3)]

        bi = BITMAPINFO()
        bi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bi.bmiHeader.biWidth = width
        bi.bmiHeader.biHeight = -height  # top-down
        bi.bmiHeader.biPlanes = 1
        bi.bmiHeader.biBitCount = 32
        bi.bmiHeader.biCompression = 0
        buf = ctypes.create_string_buffer(width * height * 4)
        gdi32.GetDIBits(mem_dc, bmp, 0, height, buf, ctypes.byref(bi), 0)
    finally:
        gdi32.SelectObject(mem_dc, old)
        gdi32.DeleteObject(bmp)
        gdi32.DeleteDC(mem_dc)
        user32.ReleaseDC(None, hdc)

    raw = buf.raw
    stride = width * 4
    rows = bytearray()
    for y in range(height):
        row = raw[y * stride:(y + 1) * stride]
        rgb = bytearray(width * 3)
        rgb[0::3] = row[2::4]
        rgb[1::3] = row[1::4]
        rgb[2::3] = row[0::4]
        rows.append(0)  # PNG filter type 0
        rows += rgb
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr)
            + _png_chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + _png_chunk(b"IEND", b""))


def run_shell(cmd: str) -> str:
    if not cmd:
        return "empty cmd"
    try:
        wrapped = "$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; " + cmd
        import base64
        encoded = base64.b64encode(wrapped.encode("utf-16-le")).decode("ascii")
        proc = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", encoded],
            capture_output=True, timeout=180,
        )
        out = proc.stdout.decode("utf-8", errors="replace")
        err = proc.stderr.decode("utf-8", errors="replace")
        return out + (("\n[stderr]\n" + err) if err else "") + "\n[exit=%d]" % proc.returncode
    except subprocess.TimeoutExpired as exc:
        out = (exc.stdout or b"").decode("utf-8", errors="replace")
        return "TIMEOUT\n" + out
    except Exception as exc:  # noqa: BLE001
        return "shell error: %s" % exc


def read_text_file(path: str) -> str:
    if not path:
        return "empty path"
    if not os.path.isfile(path):
        return "file not found: " + path
    if os.path.getsize(path) > 4 * 1024 * 1024:
        return "file too large: %d bytes" % os.path.getsize(path)
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        return f.read()


def status_dict() -> dict:
    width = user32.GetSystemMetrics(0)
    height = user32.GetSystemMetrics(1)
    fg = user32.GetForegroundWindow()
    title = ctypes.create_unicode_buffer(512)
    user32.GetWindowTextW(fg, title, 512)

    class POINT(ctypes.Structure):
        _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

    pt = POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    return {
        "ok": True, "port": PORT,
        "screen": {"width": width, "height": height},
        "cursor": {"x": pt.x, "y": pt.y},
        "foreground": title.value,
        "machine": socket.gethostname(),
        "user": os.environ.get("USERNAME", ""),
        "time": time.strftime("%Y-%m-%d %H:%M:%S"),
    }


def index_html() -> str:
    return (
        "<!doctype html><html><head><meta charset='utf-8'>"
        "<meta http-equiv='refresh' content='5'><title>LowProfile VM CUA Agent</title>"
        "<style>body{font-family:Segoe UI,Microsoft YaHei,sans-serif;margin:24px;color:#1c1c1e}"
        "code{background:#f2f2f7;padding:2px 6px;border-radius:4px}</style></head><body>"
        "<h2>LowProfile VM CUA Agent</h2><p>运行中（每 5 秒自动刷新）。虚拟机内的 CUA 代理已就绪。</p>"
        "<p><a href='/api/status'>/api/status</a> · <a href='/api/screenshot'>/api/screenshot</a></p>"
        "<h3>当前状态</h3><pre>%s</pre>"
        "<h3>接口</h3><ul>"
        "<li><code>GET /api/status</code> 状态 JSON</li>"
        "<li><code>GET /api/screenshot</code> 全屏 PNG</li>"
        "<li><code>GET /api/click?x=&amp;y=&amp;button=left&amp;double=0</code> 点击</li>"
        "<li><code>GET /api/move?x=&amp;y=</code> · <code>/api/drag?x1=&amp;y1=&amp;x2=&amp;y2=&amp;steps=</code> · "
        "<code>/api/scroll?x=&amp;y=&amp;delta=</code></li>"
        "<li><code>GET /api/key?keys=WIN+R</code> · <code>/api/type?text=...</code></li>"
        "<li><code>POST /api/shell</code>（body 为 PowerShell 命令）· <code>/api/read?path=...</code> · "
        "<code>/api/quit</code></li></ul></body></html>"
    ) % json.dumps(status_dict(), ensure_ascii=False)


PORT = 8766


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "VmCuaAgent/1.0"

    def log_message(self, fmt, *args):  # noqa: A003
        pass

    def _send(self, code: int, ctype: str, data: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _send_text(self, text: str, ctype: str = "text/plain; charset=utf-8") -> None:
        self._send(200, ctype, text.encode("utf-8"))

    def do_GET(self):  # noqa: N802
        self._handle(b"")

    def do_POST(self):  # noqa: N802
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        body = self.rfile.read(length) if length > 0 else b""
        self._handle(body)

    def _handle(self, body: bytes) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        qs = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query, keep_blank_values=True).items()}
        try:
            if path in ("/", "/index.html"):
                self._send_text(index_html(), "text/html; charset=utf-8")
            elif path == "/api/status":
                self._send_text(json.dumps(status_dict(), ensure_ascii=False), "application/json; charset=utf-8")
            elif path == "/api/screenshot":
                self._send(200, "image/png", screenshot_png())
            elif path == "/api/click":
                mouse_click(int(qs.get("x", 0)), int(qs.get("y", 0)), qs.get("button", "left"), qs.get("double", "0") not in ("", "0", "false"))
                self._send_text('{"ok":true}')
            elif path == "/api/move":
                mouse_move(int(qs.get("x", 0)), int(qs.get("y", 0)))
                self._send_text('{"ok":true}')
            elif path == "/api/drag":
                mouse_drag(int(qs.get("x1", 0)), int(qs.get("y1", 0)), int(qs.get("x2", 0)), int(qs.get("y2", 0)),
                           int(qs.get("steps", 20)), int(qs.get("holdMs", 15)))
                self._send_text('{"ok":true}')
            elif path == "/api/scroll":
                mouse_scroll(int(qs.get("x", 0)), int(qs.get("y", 0)), int(qs.get("delta", -120)))
                self._send_text('{"ok":true}')
            elif path == "/api/key":
                key_combo(qs.get("keys", ""))
                self._send_text('{"ok":true}')
            elif path == "/api/type":
                self._send_text(json.dumps({"result": type_text(qs.get("text", ""))}, ensure_ascii=False))
            elif path == "/api/shell":
                cmd = qs.get("cmd", "") or body.decode("utf-8", errors="replace")
                self._send_text(run_shell(cmd))
            elif path == "/api/read":
                self._send_text(read_text_file(qs.get("path", "")))
            elif path == "/api/quit":
                self._send_text('{"ok":true,"bye":true}')
                threading.Thread(target=lambda: (time.sleep(0.3), os._exit(0)), daemon=True).start()
            else:
                self._send(404, "text/plain; charset=utf-8", ("not found: " + path).encode("utf-8"))
        except Exception as exc:  # noqa: BLE001
            try:
                self._send(500, "text/plain; charset=utf-8", ("error: %r" % exc).encode("utf-8"))
            except Exception:
                pass


def _try_add_firewall_rule(port: int) -> None:
    try:
        subprocess.run(
            ["netsh", "advfirewall", "firewall", "add", "rule", "name=GlassPerf CUA Agent",
             "dir=in", "action=allow", "protocol=TCP", "localport=%d" % port],
            capture_output=True, timeout=15,
        )
    except Exception:
        pass


def main() -> None:
    global PORT
    parser = argparse.ArgumentParser(description="LowProfile VM CUA agent")
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--no-firewall", action="store_true")
    args = parser.parse_args()
    PORT = args.port
    if IS_WINDOWS and not args.no_firewall:
        _try_add_firewall_rule(PORT)
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.daemon_threads = True
    print("[vm_cua_agent] listening on http://0.0.0.0:%d/" % PORT, flush=True)
    try:
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe.connect(("8.8.8.8", 80))
        ip = probe.getsockname()[0]
        probe.close()
        print("[vm_cua_agent] open http://%s:%d/ from the host" % (ip, PORT), flush=True)
    except Exception:
        pass
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()

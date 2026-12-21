#include "single_instance.h"

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00  // GetTickCount64 / QueryFullProcessImageNameW
#endif

#include <dwmapi.h>
#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cwctype>
#include <string>
#include <vector>

namespace {

// The runner's main window class (see win32_window.cpp). The desktop schedule
// capsule is created by desktop_multi_window with a different class
// (FLUTTER_MULTI_WINDOW_WIN32_WINDOW), so matching this class never picks the
// capsule or the floating ball by mistake.
constexpr wchar_t kMainWindowClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kMainWindowTitle[] = L"class_score";

// "Local\" = one instance per Windows session: a second user signed in via
// Fast User Switching / RDP keeps their own instance (and their own data).
constexpr wchar_t kMutexPrefix[] = L"Local\\ClassScore.SingleInstance.";

// How long a repeated launch waits for the primary instance's main window to
// appear (the primary may still be starting up) or for a dying instance to
// release the mutex so this process can take over.
constexpr DWORD kActivationTimeoutMs = 8000;
constexpr DWORD kRetryIntervalMs = 100;
constexpr DWORD kMutexRecheckIntervalMs = 250;
// How long a repeated launch keeps retrying the foreground hand-off after the
// existing window has already been shown / restored.
constexpr DWORD kForegroundRetryMs = 1500;

// DWMWA_CLOAKED (dwmapi.h, Win8+): a window on another virtual desktop is
// still "visible" to IsWindowVisible but the user cannot see it.
constexpr DWORD kDwmwaCloaked = 14;

std::wstring Bit(bool value) { return value ? L"1" : L"0"; }

// Kept open for the whole lifetime of the primary process. When the process
// exits (normally, via TerminateProcess or by crashing) Windows closes the
// handle and destroys the mutex, so the next launch becomes the primary.
HANDLE g_instance_mutex = nullptr;

std::wstring ModulePath() {
  std::vector<wchar_t> buffer(1024);
  for (;;) {
    const DWORD len = GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (len == 0) return std::wstring();
    if (len < buffer.size() - 1) return std::wstring(buffer.data(), len);
    if (buffer.size() >= 32768) return std::wstring(buffer.data(), len);
    buffer.resize(buffer.size() * 2);
  }
}

// Normalizes a path so two processes see the same string: long-name form
// (8.3 short names like ADMINI~1 are expanded), no \\?\ prefix, no trailing
// separator, lower-case (Windows paths are case-insensitive).
std::wstring NormalizePath(std::wstring path) {
  if (path.empty()) return path;
  if (path.rfind(L"\\\\?\\", 0) == 0) path.erase(0, 4);
  std::vector<wchar_t> long_buffer(4096);
  const DWORD long_len = GetLongPathNameW(
      path.c_str(), long_buffer.data(), static_cast<DWORD>(long_buffer.size()));
  if (long_len > 0 && long_len < long_buffer.size()) {
    path.assign(long_buffer.data(), long_len);
  }
  while (path.size() > 1 && (path.back() == L'\\' || path.back() == L'/')) {
    path.pop_back();
  }
  std::transform(path.begin(), path.end(), path.begin(),
                 [](wchar_t ch) { return static_cast<wchar_t>(towlower(ch)); });
  return path;
}

std::wstring ModuleDirectory() {
  const std::wstring path = NormalizePath(ModulePath());
  const size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return std::wstring();
  return path.substr(0, slash);
}

// One mutex per install directory: two launches of the same exe (the same
// data/ folder, the same database) are mutually exclusive, while an isolated
// copy in another directory (demo / test / portable copy) keeps its own data
// and is intentionally allowed to run side by side.
std::wstring BuildMutexName() {
  const std::wstring dir = ModuleDirectory();
  uint64_t hash = 14695981039346656037ULL;
  for (wchar_t ch : dir) {
    hash ^= static_cast<uint64_t>(static_cast<uint16_t>(ch));
    hash *= 1099511628211ULL;
  }
  wchar_t suffix[32] = L"";
  swprintf_s(suffix, L"%016llX", static_cast<unsigned long long>(hash));
  return std::wstring(kMutexPrefix) + suffix;
}

// Lightweight diagnostics next to the app's other logs. Best-effort only: a
// read-only install directory must never break the guard.
void AppendLog(const std::wstring& message) {
  const std::wstring dir = ModuleDirectory();
  if (dir.empty()) return;
  const std::wstring log_path = dir + L"\\data\\single_instance.log";
  HANDLE file = CreateFileW(
      log_path.c_str(), FILE_APPEND_DATA,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  SYSTEMTIME local{};
  GetLocalTime(&local);
  wchar_t prefix[80] = L"";
  swprintf_s(prefix, L"%04u-%02u-%02u %02u:%02u:%02u.%03u pid=%lu ",
             local.wYear, local.wMonth, local.wDay, local.wHour, local.wMinute,
             local.wSecond, local.wMilliseconds, GetCurrentProcessId());
  const std::wstring line = std::wstring(prefix) + message + L"\r\n";
  const int bytes = WideCharToMultiByte(
      CP_UTF8, 0, line.c_str(), static_cast<int>(line.size()), nullptr, 0,
      nullptr, nullptr);
  if (bytes > 0) {
    std::string utf8(static_cast<size_t>(bytes), '\0');
    WideCharToMultiByte(CP_UTF8, 0, line.c_str(),
                        static_cast<int>(line.size()), utf8.data(), bytes,
                        nullptr, nullptr);
    DWORD written = 0;
    WriteFile(file, utf8.data(), static_cast<DWORD>(utf8.size()), &written,
              nullptr);
  }
  CloseHandle(file);
}

bool ProcessMatchesExecutable(HWND hwnd, const std::wstring& current_exe) {
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  if (pid == 0 || pid == GetCurrentProcessId()) return false;
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (process != nullptr) {
    wchar_t path[1024] = L"";
    DWORD size = static_cast<DWORD>(ARRAYSIZE(path));
    const bool ok = QueryFullProcessImageNameW(process, 0, path, &size) != FALSE;
    CloseHandle(process);
    if (ok) return NormalizePath(std::wstring(path, size)) == current_exe;
  }
  // Process path unavailable (for example an elevated instance of the same
  // app): fall back to the runner's fixed main-window title.
  wchar_t title[128] = L"";
  GetWindowTextW(hwnd, title, static_cast<int>(ARRAYSIZE(title)));
  return lstrcmpW(title, kMainWindowTitle) == 0;
}

struct WindowSearch {
  std::wstring exe_path;
  HWND found = nullptr;
};

BOOL CALLBACK FindMainWindowProc(HWND hwnd, LPARAM lparam) {
  auto* search = reinterpret_cast<WindowSearch*>(lparam);
  wchar_t class_name[64] = L"";
  if (GetClassNameW(hwnd, class_name,
                    static_cast<int>(ARRAYSIZE(class_name))) == 0) {
    return TRUE;
  }
  if (lstrcmpW(class_name, kMainWindowClass) != 0) return TRUE;
  if (!ProcessMatchesExecutable(hwnd, search->exe_path)) return TRUE;
  search->found = hwnd;
  return FALSE;
}

HWND FindExistingMainWindow(const std::wstring& exe_path) {
  WindowSearch search;
  search.exe_path = exe_path;
  EnumWindows(FindMainWindowProc, reinterpret_cast<LPARAM>(&search));
  return search.found;
}

bool IsWindowCloaked(HWND hwnd) {
  DWORD cloaked = 0;
  return SUCCEEDED(DwmGetWindowAttribute(hwnd, kDwmwaCloaked, &cloaked,
                                         sizeof(cloaked))) &&
         cloaked != 0;
}

using SwitchToThisWindowFn = void(WINAPI*)(HWND, BOOL);

void TrySwitchToThisWindow(HWND hwnd) {
  // Undocumented but exported by user32 since Windows 2000; it also switches
  // virtual desktops and bypasses the foreground lock, so it is the last
  // resort after the documented calls. Loaded dynamically to avoid depending
  // on a declaration that may be hidden by the SDK headers.
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32 == nullptr) return;
  auto switch_to = reinterpret_cast<SwitchToThisWindowFn>(
      reinterpret_cast<void*>(GetProcAddress(user32, "SwitchToThisWindow")));
  if (switch_to != nullptr) switch_to(hwnd, TRUE);
}

struct MonitorSearch {
  RECT window{};
  RECT primary_work{};
  RECT best_work{};
  LONG best_area = 0;
  bool primary_seen = false;
  bool visible = false;
};

BOOL CALLBACK MonitorProc(HMONITOR monitor, HDC, LPRECT, LPARAM lparam) {
  auto* search = reinterpret_cast<MonitorSearch*>(lparam);
  MONITORINFO info{};
  info.cbSize = sizeof(MONITORINFO);
  if (!GetMonitorInfoW(monitor, &info)) return TRUE;
  RECT overlap{};
  if (IntersectRect(&overlap, &search->window, &info.rcWork)) {
    const LONG width = overlap.right - overlap.left;
    const LONG height = overlap.bottom - overlap.top;
    // Enough of the window must be on a real work area to be seen and grabbed.
    if (width >= 160 && height >= 80) {
      search->visible = true;
      return FALSE;
    }
  }
  const LONG area = (info.rcWork.right - info.rcWork.left) *
                    (info.rcWork.bottom - info.rcWork.top);
  if ((info.dwFlags & MONITORINFOF_PRIMARY) != 0) {
    search->primary_work = info.rcWork;
    search->primary_seen = true;
  }
  if (area > search->best_area) {
    search->best_work = info.rcWork;
    search->best_area = area;
  }
  return TRUE;
}

// If the saved window position is on a monitor that is no longer connected
// (docked laptop, projector unplugged), the restored window would be off every
// screen: re-centre it on the primary monitor's work area.
void EnsureWindowOnScreen(HWND hwnd) {
  RECT rect{};
  if (!GetWindowRect(hwnd, &rect)) return;
  if (rect.right <= rect.left || rect.bottom <= rect.top) return;
  MonitorSearch search;
  search.window = rect;
  EnumDisplayMonitors(nullptr, nullptr, MonitorProc, reinterpret_cast<LPARAM>(&search));
  if (search.visible) return;
  RECT work = search.primary_seen ? search.primary_work : search.best_work;
  if (work.right <= work.left || work.bottom <= work.top) {
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  }
  const LONG width = rect.right - rect.left;
  const LONG height = rect.bottom - rect.top;
  const LONG x = std::max<LONG>(
      work.left, work.left + ((work.right - work.left) - width) / 2);
  const LONG y = std::max<LONG>(
      work.top, work.top + ((work.bottom - work.top) - height) / 2);
  SetWindowPos(hwnd, nullptr, x, y, 0, 0,
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

// Shows, restores and activates the existing main window, including the two
// non-obvious cases: hidden to the tray (IsWindowVisible false) and minimized
// to the taskbar (IsIconic true).
void ActivateMainWindow(HWND hwnd) {
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
  }
  if (!IsWindowVisible(hwnd)) ShowWindow(hwnd, SW_SHOWNORMAL);
  EnsureWindowOnScreen(hwnd);
  SetWindowPos(hwnd, HWND_TOP, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);

  const bool cloaked = IsWindowCloaked(hwnd);
  if (cloaked) TrySwitchToThisWindow(hwnd);

  SetForegroundWindow(hwnd);
  if (GetForegroundWindow() == hwnd) return;

  // Foreground lock workaround: share the input queue with the current
  // foreground thread and the target thread, then hand focus over.
  const HWND foreground = GetForegroundWindow();
  const DWORD current_thread = GetCurrentThreadId();
  const DWORD foreground_thread =
      foreground != nullptr ? GetWindowThreadProcessId(foreground, nullptr) : 0;
  const DWORD target_thread = GetWindowThreadProcessId(hwnd, nullptr);
  const bool attached_foreground =
      foreground_thread != 0 && foreground_thread != current_thread &&
      AttachThreadInput(current_thread, foreground_thread, TRUE) != FALSE;
  const bool attached_target =
      target_thread != 0 && target_thread != current_thread &&
      AttachThreadInput(current_thread, target_thread, TRUE) != FALSE;
  BringWindowToTop(hwnd);
  SetForegroundWindow(hwnd);
  if (attached_target) {
    SetFocus(hwnd);
    AttachThreadInput(current_thread, target_thread, FALSE);
  }
  if (attached_foreground) {
    AttachThreadInput(current_thread, foreground_thread, FALSE);
  }

  if (GetForegroundWindow() != hwnd) TrySwitchToThisWindow(hwnd);
}

}  // namespace

bool EnsureSingleInstanceOrActivateExisting() {
  const std::wstring exe_path = NormalizePath(ModulePath());
  const std::wstring mutex_name = BuildMutexName();

  SetLastError(0);
  HANDLE mutex = CreateMutexW(nullptr, FALSE, mutex_name.c_str());
  if (mutex == nullptr) {
    // Fail open: a broken guard must never make the app impossible to open.
    AppendLog(L"mutex create failed error=" + std::to_wstring(GetLastError()) +
              L"; starting without single-instance guard");
    return true;
  }
  if (GetLastError() != ERROR_ALREADY_EXISTS) {
    g_instance_mutex = mutex;
    AppendLog(L"primary mutex=" + mutex_name);
    return true;
  }
  CloseHandle(mutex);

  AppendLog(L"existing instance detected mutex=" + mutex_name +
            L"; activating its main window");
  const ULONGLONG start = GetTickCount64();
  ULONGLONG shown_at = 0;
  int attempt = 0;
  while (GetTickCount64() - start < kActivationTimeoutMs) {
    attempt++;
    HWND hwnd = FindExistingMainWindow(exe_path);
    if (hwnd != nullptr) {
      ActivateMainWindow(hwnd);
      if (GetForegroundWindow() == hwnd) {
        AppendLog(
            L"activated existing hwnd=" +
            std::to_wstring(reinterpret_cast<uintptr_t>(hwnd)) +
            L" attempt=" + std::to_wstring(attempt) +
            L" visible=" + Bit(IsWindowVisible(hwnd)) +
            L" foreground=1");
        return false;
      }
      if (shown_at == 0) {
        // The window is now visible / restored. The primary instance may
        // still be finishing its own startup and pulling focus back, so keep
        // retrying the foreground hand-off for a short while instead of
        // giving up after a single SetForegroundWindow call.
        shown_at = GetTickCount64();
        AppendLog(L"existing window shown hwnd=" +
                  std::to_wstring(reinterpret_cast<uintptr_t>(hwnd)) +
                  L" visible=" + Bit(IsWindowVisible(hwnd)) +
                  L" foreground=0; retrying");
      } else if (GetTickCount64() - shown_at >= kForegroundRetryMs) {
        AppendLog(L"existing window shown but foreground not granted; "
                  L"leaving it visible and exiting");
        return false;
      }
    } else {
      // The previous instance may be on its way out (its window is already
      // gone but the process still holds the mutex for a moment). Take over
      // as soon as the mutex is released instead of leaving the user with
      // nothing.
      if (GetTickCount64() - start >= kMutexRecheckIntervalMs) {
        SetLastError(0);
        HANDLE takeover = CreateMutexW(nullptr, FALSE, mutex_name.c_str());
        if (takeover != nullptr && GetLastError() != ERROR_ALREADY_EXISTS) {
          g_instance_mutex = takeover;
          AppendLog(L"previous instance exited; took over as primary");
          return true;
        }
        if (takeover != nullptr) CloseHandle(takeover);
      }
    }
    Sleep(kRetryIntervalMs);
  }

  // Last chance: the window may have appeared right at the deadline.
  HWND hwnd = FindExistingMainWindow(exe_path);
  if (hwnd != nullptr) {
    ActivateMainWindow(hwnd);
    AppendLog(L"activated existing hwnd after timeout; visible=" +
              Bit(IsWindowVisible(hwnd)) +
              L" foreground=" + Bit(GetForegroundWindow() == hwnd));
    return false;
  }
  if (shown_at != 0) {
    AppendLog(L"existing window was shown; exiting");
    return false;
  }
  AppendLog(L"timed out waiting for existing main window; exiting to keep single instance");
  return false;
}
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 单实例守卫（`windows/runner/single_instance.cpp`）的源码守卫。
///
/// 这段逻辑跑在 `wWinMain` 最前面、Flutter 引擎启动之前：`flutter test` 与
/// `flutter analyze` 都不会编译或执行它，写错了只会在真机上表现为「还是能多开」
/// 或「重复打开后窗口没出来」。所以把关键判据钉成文本断言：
///
/// - 必须在创建 Flutter 引擎 / 窗口之前拦截，重复实例绝不能碰数据库；
/// - 命名互斥量按安装目录隔离（同一目录只允许一个，隔离副本/演示库可以并存）；
/// - 只认本程序的主窗口（runner 类名 + 同 exe 路径），不能误选桌面浮窗；
/// - 隐藏到托盘、最小化、被遮挡、在别的虚拟桌面、在已拔掉的显示器上都要能拉回来；
/// - 旧实例正在退出时要能接管互斥量，而不是点了没反应；
/// - 守卫自身失败（CreateMutex 返回 null）要放行启动，绝不能把程序锁死。
String _read(String path) => File(path).readAsStringSync();

void main() {
  late String source;
  late String mainSource;
  late String cmake;

  setUpAll(() {
    source = _read('windows/runner/single_instance.cpp');
    mainSource = _read('windows/runner/main.cpp');
    cmake = _read('windows/runner/CMakeLists.txt');
  });

  test('守卫在 wWinMain 最前面、创建 Flutter 引擎之前执行，重复实例直接退出', () {
    final guard = mainSource.indexOf('EnsureSingleInstanceOrActivateExisting()');
    final dartProject = mainSource.indexOf('flutter::DartProject project');
    final windowCreate = mainSource.indexOf('window.Create(');
    expect(guard, greaterThan(0), reason: 'main.cpp 必须调用单实例守卫');
    expect(guard, lessThan(dartProject),
        reason: '守卫必须在构造 DartProject / 启动 Flutter 引擎之前');
    expect(guard, lessThan(windowCreate));
    expect(mainSource, contains('if (!EnsureSingleInstanceOrActivateExisting()) {'));
    final afterGuard = mainSource.substring(guard);
    expect(afterGuard, contains('return EXIT_SUCCESS;'));
    expect(File('windows/runner/single_instance.h').existsSync(), isTrue);
  });

  test('single_instance.cpp 已加入 runner 的 CMake 构建清单', () {
    expect(cmake, contains('"single_instance.cpp"'));
  });

  test('命名互斥量：CreateMutexW + ERROR_ALREADY_EXISTS，失败时 fail open', () {
    expect(source, contains('CreateMutexW('));
    expect(source, contains('ERROR_ALREADY_EXISTS'));
    expect(source, contains("L\"Local\\\\ClassScore.SingleInstance.\""),
        reason: '互斥量必须带 Local\\ 前缀：按登录会话隔离，多用户/远程桌面互不干扰');
    // 创建失败必须放行启动，不能把程序锁死。
    final failOpen = source.indexOf('mutex create failed error=');
    expect(failOpen, greaterThan(0));
    final failOpenReturn = source.indexOf('return true;', failOpen);
    expect(failOpenReturn, greaterThan(failOpen),
        reason: 'CreateMutex 返回 null 时必须返回 true 继续启动');
  });

  test('互斥量按安装目录生成（长名规范化 + 大小写统一 + FNV 哈希），隔离副本可并存', () {
    expect(source, contains('GetModuleFileNameW('));
    expect(source, contains('GetLongPathNameW('),
        reason: '8.3 短名路径必须展开成长名，否则同一目录会被当成两个互斥量');
    expect(source, contains('towlower('));
    expect(source, contains('1099511628211ULL'), reason: 'FNV-1a 64 位哈希');
    expect(source, contains('BuildMutexName()'));
    expect(source, isNot(contains('ClassScore_SingleInstance_Mutex')),
        reason: '不能写死一个全局名称：class_score 的数据跟着安装目录走，隔离副本要能并存');
  });

  test('只匹配本程序的主窗口：runner 类名 + 同 exe 路径，绝不误选桌面浮窗', () {
    expect(source, contains('FLUTTER_RUNNER_WIN32_WINDOW'));
    expect(source, contains('QueryFullProcessImageNameW('));
    expect(source, contains('ProcessMatchesExecutable('));
    expect(source, contains('EnumWindows('));
    expect(source, contains('GetWindowThreadProcessId('));
    expect(
      source,
      isNot(contains('lstrcmpW(class_name, L"FLUTTER_MULTI_WINDOW_WIN32_WINDOW")')),
      reason: '浮窗是 multi_window 的另一个窗口类，不能把它当成主窗口',
    );
  });

  test('重复打开：显示/恢复主窗口并置前（含托盘隐藏、最小化、前台锁兜底）', () {
    expect(source, contains('ShowWindow(hwnd, SW_SHOW)'));
    expect(source, contains('ShowWindow(hwnd, SW_RESTORE)'));
    expect(source, contains('ShowWindow(hwnd, SW_SHOWNORMAL)'));
    expect(source, contains('IsIconic(hwnd)'));
    expect(source, contains('SetForegroundWindow(hwnd)'));
    expect(source, contains('BringWindowToTop(hwnd)'));
    expect(source, contains('AttachThreadInput('),
        reason: 'Windows 前台锁会拦住 SetForegroundWindow，需要 AttachThreadInput 兜底');
    expect(source, contains('SwitchToThisWindow'),
        reason: '窗口在另一个虚拟桌面（cloaked）时要能切过去');
    expect(source, contains('IsWindowCloaked(hwnd)'));
    expect(source, contains('kForegroundRetryMs'),
        reason: '主实例刚启动时可能自己抢回焦点，前台交接要有一个短暂重试窗口');
  });

  test('窗口位置在已断开的显示器上时重新居中到主屏工作区', () {
    expect(source, contains('EnsureWindowOnScreen(hwnd)'));
    expect(source, contains('EnumDisplayMonitors('));
    expect(source, contains('SetWindowPos(hwnd, nullptr, x, y'));
    expect(source, contains('SPI_GETWORKAREA'));
  });

  test('旧实例退出中的竞态：有限等待 + 重新创建互斥量接管，超时不无限卡住', () {
    expect(source, contains('kActivationTimeoutMs'));
    expect(source, contains('kRetryIntervalMs'));
    expect(source, contains('Sleep(kRetryIntervalMs)'));
    final recheck = source.indexOf('HANDLE takeover = CreateMutexW(');
    expect(recheck, greaterThan(0), reason: '等待窗口期间必须重试接管互斥量');
    expect(source, contains('took over as primary'));
    expect(source, contains('timed out waiting for existing main window'));
    // 主实例的互斥量句柄必须活到进程退出（不能拿到就关）。
    expect(source, contains('g_instance_mutex = mutex;'));
    expect(source, contains('g_instance_mutex = takeover;'));
    expect(source, isNot(contains('CloseHandle(g_instance_mutex)')));
  });

  test('诊断日志写入 data/single_instance.log，写不了也不影响启动', () {
    expect(source, contains('single_instance.log'));
    expect(source, contains('FILE_APPEND_DATA'));
    expect(source, contains('FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE'));
    final logOpen = source.indexOf('if (file == INVALID_HANDLE_VALUE) return;');
    expect(logOpen, greaterThan(0), reason: '日志文件打不开时静默返回，不能抛错');
  });
}

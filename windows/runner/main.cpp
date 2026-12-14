#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <shellapi.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "resource.h"
#include "utils.h"

namespace {

constexpr wchar_t kWindowTitle[] = L"实时功耗监控";
constexpr UINT kTrayCallback = WM_APP + 1;
constexpr UINT kTrayId = 1;
constexpr int kTrayShow = 40001;
constexpr int kTrayQuit = 40002;

WNDPROC g_original_wnd_proc = nullptr;
UINT g_taskbar_created = 0;
NOTIFYICONDATAW g_nid{};
HMENU g_tray_menu = nullptr;

void ShowMainWindow(HWND hwnd) {
  ShowWindow(hwnd, SW_SHOW);
  SetForegroundWindow(hwnd);
}

void AddTrayIcon(HWND hwnd) {
  g_nid.cbSize = sizeof(g_nid);
  g_nid.hWnd = hwnd;
  g_nid.uID = kTrayId;
  g_nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_INFO;
  g_nid.uCallbackMessage = kTrayCallback;
  g_nid.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcscpy_s(g_nid.szTip, L"实时功耗监控");
  wcscpy_s(g_nid.szInfoTitle, L"实时功耗监控");
  wcscpy_s(g_nid.szInfo, L"窗口已收进托盘，采样仍在继续；右键图标可退出。");
  Shell_NotifyIconW(NIM_ADD, &g_nid);
}

// 关闭窗口只收进托盘：这是开机自启的常驻监控工具，退出会让「实时监控」
// 悄悄失效。真正退出走托盘菜单。
LRESULT CALLBACK TrayWndProc(HWND hwnd, UINT message, WPARAM wparam,
                             LPARAM lparam) {
  if (message == WM_CLOSE) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  if (message == g_taskbar_created) {
    AddTrayIcon(hwnd);  // 资源管理器重启后托盘图标需要重建。
    return 0;
  }
  if (message == kTrayCallback) {
    const UINT event = LOWORD(lparam);
    if (event == WM_LBUTTONDBLCLK) {
      ShowMainWindow(hwnd);
    } else if (event == WM_RBUTTONUP || event == WM_CONTEXTMENU) {
      POINT pt;
      GetCursorPos(&pt);
      SetForegroundWindow(hwnd);
      const int cmd = TrackPopupMenu(g_tray_menu,
                                     TPM_RETURNCMD | TPM_NONOTIFY, pt.x, pt.y,
                                     0, hwnd, nullptr);
      if (cmd == kTrayShow) {
        ShowMainWindow(hwnd);
      } else if (cmd == kTrayQuit) {
        Shell_NotifyIconW(NIM_DELETE, &g_nid);
        DestroyWindow(hwnd);
      }
    }
    return 0;
  }
  if (message == WM_DESTROY) {
    Shell_NotifyIconW(NIM_DELETE, &g_nid);
  }
  return CallWindowProcW(g_original_wnd_proc, hwnd, message, wparam, lparam);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // 默认尺寸取工作区的 85% 并居中。Win32Window::Create 约定传入 96 DPI 基准的
  // 逻辑坐标并自行乘以显示器缩放系数，而 SPI_GETWORKAREA 在 DPI 感知进程里返回
  // 物理像素，所以这里必须先除回去，否则 150% 缩放下窗口会放大一倍溢出屏幕。
  RECT work{};
  ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  const int work_w = work.right - work.left;
  const int work_h = work.bottom - work.top;
  const int width = std::min(1440, work_w * 85 / 100);
  const int height = std::min(900, work_h * 85 / 100);
  const POINT target = {work.left + (work_w - width) / 2,
                        work.top + (work_h - height) / 2};
  const HMONITOR monitor =
      ::MonitorFromPoint(target, MONITOR_DEFAULTTONEAREST);
  const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  Win32Window::Point origin(static_cast<int>(target.x / scale),
                            static_cast<int>(target.y / scale));
  Win32Window::Size size(static_cast<int>(width / scale),
                         static_cast<int>(height / scale));

  FlutterWindow window(project);
  if (!window.Create(kWindowTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  HWND hwnd = window.GetHandle();
  g_taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
  g_tray_menu = CreatePopupMenu();
  AppendMenuW(g_tray_menu, MF_STRING, kTrayShow, L"显示窗口");
  AppendMenuW(g_tray_menu, MF_STRING, kTrayQuit, L"退出");
  AddTrayIcon(hwnd);
  g_original_wnd_proc = reinterpret_cast<WNDPROC>(
      SetWindowLongPtrW(hwnd, GWLP_WNDPROC,
                        reinterpret_cast<LONG_PTR>(TrayWndProc)));

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}

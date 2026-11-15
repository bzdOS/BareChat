// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>

namespace {
void LaunchLog(const std::string& stage) {
  auto now = std::chrono::system_clock::now();
  auto time = std::chrono::system_clock::to_time_t(now);
  std::tm tm{};
  localtime_s(&tm, &time);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%H:%M:%S", &tm);
  // Not std::getenv: MSVC flags it C4996, and the standard settings build with
  // /W4 /WX, so the warning is an error that stops the runner compiling. The
  // Win32 call needs no suppression. The first call returns the required size
  // (including the terminator), or 0 when TEMP is unset or empty.
  std::string path = ".";
  const DWORD needed = GetEnvironmentVariableA("TEMP", nullptr, 0);
  if (needed > 0) {
    std::string temp(needed, '\0');
    const DWORD written = GetEnvironmentVariableA("TEMP", temp.data(), needed);
    if (written > 0 && written < needed) {
      temp.resize(written);
      path = temp;
    }
  }
  path += "\\barechat-launch.log";
  std::ofstream f(path, std::ios::app);
  if (f) {
    f << "[" << buf << "] " << stage << std::endl;
  }
}
}  // namespace

// Exported by the app_links plugin's own native Windows implementation
// (~/.pub-cache/hosted/pub.dev/app_links-7.2.1/windows/app_links_plugin.cpp,
// a plain hosted pubspec.yaml dependency, not a fork/override -- see
// pubspec.lock). Already linked into this binary: app_links is listed in
// windows/flutter/generated_plugins.cmake's FLUTTER_PLUGIN_LIST, which
// target_link_libraries(${BINARY_NAME} PRIVATE app_links_plugin)s this exe
// against it and (via that target's own INTERFACE include dir) makes this
// header resolvable, with no changes needed to any CMakeLists.txt. SendAppLink
// reads the CALLING process's own single-URI command-line argument (a no-op
// if there isn't one) and delivers it to |hwnd| as a WM_COPYDATA message --
// decoded by the PRIMARY instance's own AppLinksPlugin, which is registered
// via RegisterTopLevelWindowProcDelegate on that instance's FlutterWindow (see
// flutter_window.cpp's FlutterWindow::MessageHandler, which forwards to it via
// flutter::FlutterViewController::HandleTopLevelWindowProc) and forwards the
// link over the exact same com.llfbandit.app_links/events channel backing
// lib/barechat/features/deep_links.dart's DeepLinkHandler
// (AppLinks().uriLinkStream) already uses on every other platform.
#include <app_links/app_links_plugin_c_api.h>

#include "flutter_window.h"
#include "utils.h"
#include "win32_window.h"

namespace {

// Reverse-DNS-style name matching this app's own identity — the same
// "im.barechat" id used as the Android applicationId
// (android/app/build.gradle.kts) and the iOS/macOS bundle id
// (ios/Runner.xcodeproj/project.pbxproj), rather than an unrelated invented
// string, so it can't collide with some other app's mutex. Deliberately not
// prefixed with "Global\", so the mutex — like the rest of this guard — is
// scoped to the current user session: this mirrors the per-session
// single-instance semantics REQ-PLAT-006 already enforces on Linux via the
// GApplication's session D-Bus name (see linux/my_application.cc), rather
// than forcing one instance across all users/sessions on a shared machine.
constexpr const wchar_t kSingleInstanceMutexName[] =
    L"im.barechat.SingleInstanceMutex";

// The title FlutterWindow::CreateAndShow is called with below. Kept as one
// named constant (rather than a literal duplicated at the FindWindow call
// site) so the single-instance guard is guaranteed to search for exactly the
// window this process itself creates.
constexpr const wchar_t kMainWindowTitle[] = L"BareChat";

// Brings an already-running instance's main window to the foreground.
// Windows' foreground-lock restriction means a background process generally
// can't just steal focus outright, so this un-minimizes the window first
// (SW_RESTORE) and calls AllowSetForegroundWindow on the existing process
// before asking it to take the foreground, giving the request the best
// realistic chance of succeeding. Even in the worst case where the OS still
// declines to actually raise focus, this function's caller has already
// guaranteed the one property REQ-PLAT-006 requires above all: no second
// window gets created.
void FocusExistingInstance(HWND existing_window) {
  if (::IsIconic(existing_window)) {
    ::ShowWindow(existing_window, SW_RESTORE);
  } else {
    ::ShowWindow(existing_window, SW_SHOW);
  }

  DWORD existing_process_id = 0;
  ::GetWindowThreadProcessId(existing_window, &existing_process_id);
  if (existing_process_id != 0) {
    ::AllowSetForegroundWindow(existing_process_id);
  }
  ::SetForegroundWindow(existing_window);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                       _In_ wchar_t *command_line, _In_ int show_command) {
  LaunchLog("WinMain enter");
  // Single-instance guard: try to create a named mutex before doing anything
  // else. If one by this name already exists, another instance of this app
  // is already running (CreateMutex returns a handle to the existing object
  // and sets ERROR_ALREADY_EXISTS) -- check GetLastError() immediately,
  // before any other Win32 call has a chance to overwrite it. In that case,
  // find that instance's window and bring it forward instead of creating a
  // second one, then exit without ever constructing a FlutterWindow/engine.
  HANDLE single_instance_mutex =
      ::CreateMutex(nullptr, FALSE, kSingleInstanceMutexName);
  bool another_instance_running =
      single_instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS;

  if (another_instance_running) {
    HWND existing_window =
        ::FindWindow(kWin32WindowClassName, kMainWindowTitle);
    if (existing_window != nullptr) {
      FocusExistingInstance(existing_window);
      // Forward this launch's own command-line argument -- e.g. a
      // matrix.to/im.barechat deep link -- to the already-running instance
      // found above, via app_links_plugin.dll's exported SendAppLink (see the
      // #include above for how this reaches the primary instance's own
      // DeepLinkHandler). A no-op if this launch had no such argument (the
      // plain "already running, just focus it" case), so this doesn't change
      // behavior for a second launch with no deep link.
      SendAppLink(existing_window);
    }
    ::CloseHandle(single_instance_mutex);
    return EXIT_SUCCESS;
  }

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

  FlutterWindow window(project);
  // Start inside the desktop's WORK area, not at a fixed offset from the screen
  // origin. A hardcoded Point(10, 10) plus a fixed 1280x720 is wrong on any
  // display whose work area is smaller than that or whose origin is not the
  // top-left of the screen: the frame then hangs off the left edge and the
  // bottom of it ends up underneath the taskbar, which is exactly what the
  // audit screenshot showed. The work area is what Windows reserves for a
  // maximized window, so it already excludes the taskbar on whichever edge the
  // user keeps it.
  //
  // Sizes below the work area are honoured as given: a deliberately small
  // window is a valid thing to want. What is not valid is a window that starts
  // off-screen, so the clamp is one-sided on purpose.
  Win32Window::Size work_area_size(1280, 720);
  Win32Window::Point work_area_origin(0, 0);
  {
    HMONITOR monitor = ::MonitorFromWindow(nullptr, MONITOR_DEFAULTTOPRIMARY);
    if (monitor != nullptr) {
      MONITORINFO monitor_info = {};
      monitor_info.cbSize = sizeof(MONITORINFO);
      if (::GetMonitorInfoW(monitor, &monitor_info)) {
        const RECT& work = monitor_info.rcWork;
        work_area_origin = Win32Window::Point(work.left, work.top);
        work_area_size = Win32Window::Size(work.right - work.left,
                                          work.bottom - work.top);
      }
    }
  }

  const unsigned int width = std::min(1280u, work_area_size.width);
  const unsigned int height = std::min(720u, work_area_size.height);
  // Centred in the work area, so the frame is visibly inside it on every edge
  // rather than flush against the taskbar, which would otherwise read as "cut
  // off".
  const unsigned int x =
      work_area_origin.x + (work_area_size.width - width) / 2;
  const unsigned int y =
      work_area_origin.y + (work_area_size.height - height) / 2;

  LaunchLog("before CreateAndShow");
  bool created = window.CreateAndShow(kMainWindowTitle,
                                      Win32Window::Point(x, y),
                                      Win32Window::Size(width, height));
  DWORD err = created ? 0 : ::GetLastError();
  LaunchLog("CreateAndShow result=" + std::string(created ? "true" : "false") + " err=" + std::to_string(err));
  if (!created) {
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  LaunchLog("after CreateAndShow, before message loop");

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  return EXIT_SUCCESS;
}

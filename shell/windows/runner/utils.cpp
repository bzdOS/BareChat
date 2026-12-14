#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <chrono>
#include <ctime>
#include <fstream>
#include <iostream>

// START_SHELL_WINDOWS_UTILS_IMPL
/// purpose: Implements the runner helpers declared in utils.h.
/// intent: Every helper is process-wide plumbing and must not throw into the
///   window procedures that call it.
// END_SHELL_WINDOWS_UTILS_IMPL
void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (freopen_s(&unused, "CONOUT$", "w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (freopen_s(&unused, "CONOUT$", "w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  int target_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      -1, nullptr, 0, nullptr, nullptr);
  std::string utf8_string;
  if (target_length == 0 || target_length > utf8_string.max_size()) {
    return utf8_string;
  }
  utf8_string.resize(target_length);
  int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      -1, utf8_string.data(),
      target_length, nullptr, nullptr);
  if (converted_length == 0) {
    return std::string();
  }
  return utf8_string;
}

void LaunchLog(const std::string& stage) {
  // Called from noexcept window procedures: a logging failure must never
  // terminate the process.
  try {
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
  } catch (...) {
  }
}

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <filesystem>
#include <functional>
#include "desktop_bridge.h"

#include "flutter_window.h"
#include "utils.h"

namespace {
std::wstring LibraryKey() {
  std::wstring key = L"DongRanNote.Library";
  // Isolated libraries never contend with or wake the user's installation.
  wchar_t root[32768];
  const DWORD n = GetEnvironmentVariableW(L"DONRANNOTE_DATA_DIR", root, ARRAYSIZE(root));
  if (n && n < ARRAYSIZE(root)) {
    auto path = std::filesystem::absolute(root).lexically_normal().wstring();
    CharLowerBuffW(path.data(), static_cast<DWORD>(path.size()));
    key += L"." + std::to_wstring(std::hash<std::wstring>{}(path));
  }
  return key;
}

bool SameExecutable(HWND window) {
  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return false;
  wchar_t own[32768], other[32768];
  DWORD length = ARRAYSIZE(other);
  const bool same = GetModuleFileNameW(nullptr, own, ARRAYSIZE(own)) &&
      QueryFullProcessImageNameW(process, 0, other, &length) &&
      _wcsicmp(own, other) == 0;
  CloseHandle(process);
  return same;
}

bool WakeLibrary(const std::wstring& key) {
  HWND window = nullptr;
  while ((window = FindWindowExW(nullptr, window,
                                  L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr))) {
    if (!GetPropW(window, key.c_str()) || !SameExecutable(window)) continue;
    if (IsIconic(window)) ShowWindowAsync(window, SW_RESTORE);
    SetForegroundWindow(window);
    DesktopBridge::ForwardLaunchFiles(window);
    return true;
  }
  return false;
}
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  const auto key = LibraryKey();
  HANDLE owner = CreateMutexW(nullptr, TRUE, (L"Local\\" + key).c_str());
  if (!owner) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    // Wait for the first launch to publish its HWND, or for an exiting
    // process to release ownership. Never create a second writer on timeout.
    const auto deadline = GetTickCount64() + 10000;
    for (;;) {
      const auto wait = WaitForSingleObject(owner, 40);
      if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) break;
      if (wait != WAIT_TIMEOUT || GetTickCount64() >= deadline) {
        CloseHandle(owner);
        return EXIT_FAILURE;
      }
      if (WakeLibrary(key)) {
        CloseHandle(owner);
        return EXIT_SUCCESS;
      }
    }
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  const auto ole = ::OleInitialize(nullptr);
  if (FAILED(ole)) return EXIT_FAILURE;

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  if (!window.Create(L"冬冉Note")) {
    return EXIT_FAILURE;
  }
  if (!SetPropW(window.GetHandle(), key.c_str(), owner)) return EXIT_FAILURE;
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::OleUninitialize();
  ReleaseMutex(owner);
  CloseHandle(owner);
  return EXIT_SUCCESS;
}

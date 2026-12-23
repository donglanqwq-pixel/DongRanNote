#include "../../windows/runner/win32_window.h"

#include <iostream>
#include <stdexcept>

namespace {
void Check(bool condition, const char* message) {
  if (!condition) throw std::runtime_error(message);
}
bool Same(RECT a, RECT b) { return EqualRect(&a, &b) != FALSE; }
void Pump(DWORD milliseconds) {
  const auto start = GetTickCount64();
  do {
    MSG message{};
    while (PeekMessage(&message, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&message);
      DispatchMessage(&message);
    }
    Sleep(5);
  } while (GetTickCount64() - start < milliseconds);
}
RECT Bounds(HWND window) {
  RECT bounds{};
  Check(GetWindowRect(window, &bounds) != FALSE, "read host bounds");
  return bounds;
}
class PrivateDesktop {
 public:
  PrivateDesktop() {
    station_ = CreateWindowStationW(nullptr, 0, WINSTA_ALL_ACCESS, nullptr);
    Check(station_ && SetProcessWindowStation(station_), "private host station");
    desktop_ = CreateDesktopW(L"NoteHostFixture", nullptr, nullptr, 0, GENERIC_ALL, nullptr);
    Check(desktop_ && SetThreadDesktop(desktop_), "private host desktop");
  }
 private:
  // The fixture process owns this station until it exits; never activates it.
  HWINSTA station_ = nullptr;
  HDESK desktop_ = nullptr;
};
}

int wmain(int argc, wchar_t** argv) {
  try {
    Check(argc == 2, "project fixture directory required");
    Check(SetEnvironmentVariableW(L"DONRANNOTE_DATA_DIR", argv[1]) != FALSE,
          "isolate native preference path");
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    PrivateDesktop desktop;
    const auto path = notes::WindowPlacementPath();
    std::error_code error;
    std::filesystem::remove(path, error);
    RECT moved{};
    {
      Win32Window host;
      Check(host.Create(L"Host fixture"), "create default host");
      host.Show();
      const HWND window = host.GetHandle();
      const auto capture = notes::CaptureWindowPlacement(window);
      Check(capture.has_value(), "capture host placement");
      const auto target = capture->work;
      SetWindowPos(window, nullptr, target.left + 80, target.top + 60,
                   730, 510, SWP_NOACTIVATE | SWP_NOZORDER);
      moved = Bounds(window);
      Pump(700);
      auto saved = notes::ReadWindowPlacement(path);
      Check(saved && Same(saved->bounds, moved), "500ms message timer saves host bounds");
      SendMessage(window, WM_ENTERSIZEMOVE, 0, 0);
      SetWindowPos(window, nullptr, target.left + 120, target.top + 90,
                   760, 530, SWP_NOACTIVATE | SWP_NOZORDER);
      Pump(650);
      Check(Same(notes::ReadWindowPlacement(path)->bounds, moved),
            "continuous user drag does not write per frame");
      SendMessage(window, WM_EXITSIZEMOVE, 0, 0);
      moved = Bounds(window);
      Check(Same(notes::ReadWindowPlacement(path)->bounds, moved),
            "end-of-gesture writes final bounds immediately");
      SendMessage(window, WM_CLOSE, 0, 0);
      Check(host.GetHandle() == nullptr, "close host through normal message path");
    }
    {
      Win32Window host;
      Check(host.Create(L"Restored host"), "reopen remembered host");
      Check(Same(Bounds(host.GetHandle()), moved), "exact placement before first show");
      host.Show();
      ShowWindow(host.GetHandle(), SW_SHOWMAXIMIZED);
      Pump(700);
      Check(notes::ReadWindowPlacement(path)->maximized, "maximize message persists state");
      ShowWindow(host.GetHandle(), SW_MINIMIZE);
      SendMessage(host.GetHandle(), WM_CLOSE, 0, 0);
    }
    {
      Win32Window host;
      Check(host.Create(L"Maximized host"), "restore maximized host");
      Check(IsZoomed(host.GetHandle()) && !IsWindowVisible(host.GetHandle()),
            "maximized layout is ready while hidden");
      host.Show();
      Check(IsZoomed(host.GetHandle()) && !IsIconic(host.GetHandle()),
            "minimized close reopens maximized, not minimized");
      ShowWindow(host.GetHandle(), SW_RESTORE);
      Check(Same(Bounds(host.GetHandle()), moved), "restore keeps last normal size");
      for (const auto message : {WM_DISPLAYCHANGE, WM_SETTINGCHANGE}) {
        SetWindowPos(host.GetHandle(), nullptr, 30000, -2000, 760, 530,
                     SWP_NOACTIVATE | SWP_NOZORDER);
        SendMessage(host.GetHandle(), message, SPI_SETWORKAREA, 0);
        const auto safe = notes::CaptureWindowPlacement(host.GetHandle());
        Check(safe && Same(safe->bounds,
                           notes::FitWindowToWorkArea(safe->bounds, safe->work)),
              "display/work-area message brings entire frame back onscreen");
      }
      const auto safe = notes::CaptureWindowPlacement(host.GetHandle());
      RECT dpi_target{safe->work.left - 100, safe->work.top - 100,
                      safe->work.right + 500, safe->work.bottom + 500};
      SendMessage(host.GetHandle(), WM_DPICHANGED, 0,
                   reinterpret_cast<LPARAM>(&dpi_target));
      Check(Same(Bounds(host.GetHandle()), safe->work),
            "DPI message constrains suggested frame to work area");
      SendMessage(host.GetHandle(), WM_CLOSE, 0, 0);
    }
    // Exercise the startup loader with a valid but completely offscreen record.
    auto saved = notes::ReadWindowPlacement(path);
    Check(saved.has_value(), "last host geometry exists");
    saved->bounds = {30000, -2000, 30760, -1470};
    Check(notes::WriteWindowPlacement(path, *saved), "seed disconnected position");
    {
      Win32Window host;
      Check(host.Create(L"Safe recovered host"), "restore offscreen record");
      const auto safe = notes::CaptureWindowPlacement(host.GetHandle());
      Check(safe && Same(safe->bounds,
                         notes::FitWindowToWorkArea(safe->bounds, safe->work)),
            "startup clamps whole window before it becomes visible");
      host.Show();
      SendMessage(host.GetHandle(), WM_CLOSE, 0, 0);
    }
    std::cout << "real Win32Window message chain: debounce, gesture-end save, "
                 "close/reopen, hidden-maximize restore, display/work-area/DPI "
                 "correction and offscreen startup passed\n";
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
  return 0;
}

#include "../../windows/runner/window_placement.h"

#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

namespace {
void Check(bool value, const char* message) {
  if (!value) throw std::runtime_error(message);
}
bool Same(RECT a, RECT b) { return EqualRect(&a, &b) != FALSE; }

class PrivateDesktop {
 public:
  PrivateDesktop() {
    original_station_ = GetProcessWindowStation();
    original_desktop_ = GetThreadDesktop(GetCurrentThreadId());
    station_ = CreateWindowStationW(nullptr, 0, WINSTA_ALL_ACCESS, nullptr);
    if (!station_ || !SetProcessWindowStation(station_))
      throw std::runtime_error("cannot isolate fixture window station");
    desktop_ = CreateDesktopW(L"NotePlacementFixture", nullptr, nullptr, 0,
                              GENERIC_ALL, nullptr);
    if (!desktop_ || !SetThreadDesktop(desktop_))
      throw std::runtime_error("cannot isolate fixture desktop");
  }
  ~PrivateDesktop() {
    SetThreadDesktop(original_desktop_);
    SetProcessWindowStation(original_station_);
    if (desktop_) CloseDesktop(desktop_);
    if (station_) CloseWindowStation(station_);
  }
 private:
  HWINSTA original_station_ = nullptr, station_ = nullptr;
  HDESK original_desktop_ = nullptr, desktop_ = nullptr;
};
}

int wmain(int argc, wchar_t** argv) {
  try {
    Check(argc == 2, "test requires project-local fixture directory");
    const std::filesystem::path root = argv[1];
    const auto path = root / L"window-placement-v1.dat";
    const notes::WindowMonitor primary{L"primary", {0, 40, 1920, 1080}, 96};
    const notes::WindowMonitor left{L"left", {-1920, 0, 0, 1040}, 96};
    const std::vector<notes::WindowMonitor> monitors{primary, left};
    const auto initial = notes::ResolveWindowPlacement(std::nullopt, monitors);
    Check(initial.bounds.right - initial.bounds.left == 1132 &&
          initial.bounds.bottom - initial.bounds.top == 751,
          "default matches captured user window size");
    Check(initial.bounds.top >= 40, "default avoids top taskbar");
    notes::WindowPlacement saved{{83, 456, 1215, 1207}, {0, 0, 2560, 1400},
                                 96, false, L"primary"};
    const notes::WindowMonitor original{L"primary", {0, 0, 2560, 1400}, 96};
    Check(Same(notes::ResolveWindowPlacement(saved, {original}).bounds,
               saved.bounds), "unchanged monitor preserves exact geometry");
    saved = {{-1800, 100, -800, 800}, left.work, 96, false, L"left"};
    Check(Same(notes::ResolveWindowPlacement(saved, monitors).bounds,
               saved.bounds), "negative-coordinate monitor stays negative");
    auto moved = notes::ResolveWindowPlacement(saved, {primary});
    Check(moved.bounds.left >= 0 && moved.bounds.top >= 40 &&
          moved.bounds.right <= 1920 && moved.bounds.bottom <= 1080,
          "removed monitor restores inside remaining work area");
    saved = {{1700, -200, 3000, 1300}, primary.work, 96, true, L"primary"};
    moved = notes::ResolveWindowPlacement(saved, {primary});
    Check(moved.bounds.left >= 0 && moved.bounds.top >= 40 &&
          moved.bounds.right <= 1920 && moved.bounds.bottom <= 1080,
          "partly offscreen and oversized frame fits entirely");
    Check(moved.maximized, "maximized state is retained separately");
    const notes::WindowMonitor high{L"primary", {0, 0, 3840, 2120}, 192};
    saved = {{100, 100, 1232, 851}, {0, 0, 1920, 1040}, 96, false, L"primary"};
    moved = notes::ResolveWindowPlacement(saved, {high});
    Check(Same(moved.bounds, {200, 200, 2464, 1702}),
          "DPI change preserves logical size and monitor-relative position");
    const notes::WindowMonitor relocated{L"primary", {-3840, 80, 0, 2200}, 192};
    moved = notes::ResolveWindowPlacement(saved, {relocated});
    Check(Same(moved.bounds, {-3640, 280, -1376, 1782}),
          "relocated monitor and taskbar shift restore relative position");
    const notes::WindowMonitor compact{L"small", {0, 0, 800, 560}, 144};
    moved = notes::ResolveWindowPlacement(std::nullopt, {compact});
    Check(Same(moved.bounds, compact.work), "default fits a small display");
    Check(notes::WriteWindowPlacement(path, saved), "atomic state write");
    auto read = notes::ReadWindowPlacement(path);
    Check(read && Same(read->bounds, saved.bounds) && read->monitor == saved.monitor,
          "state roundtrip");
    saved.maximized = true;
    Check(notes::WriteWindowPlacement(path, saved), "replace prior state");
    Check(notes::ReadWindowPlacement(path)->maximized, "updated state readback");
    {
      std::ofstream corrupt(path, std::ios::binary | std::ios::trunc);
      corrupt << "invalid window preference";
    }
    Check(!notes::ReadWindowPlacement(path), "corrupt state uses default");
    saved.dpi = 0;
    Check(!notes::WriteWindowPlacement(path, saved), "invalid DPI not persisted");
    Check(SetEnvironmentVariableW(L"DONRANNOTE_DATA_DIR", root.c_str()) != FALSE,
          "fixture path override");
    Check(notes::WindowPlacementPath() == path, "test never uses user preferences");

    // Real Windows capture: screen pixels, title bar, normal/maximized/minimized.
    PrivateDesktop isolated;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const HWND window = CreateWindowExW(0, L"STATIC", L"Note window placement test",
        WS_OVERLAPPEDWINDOW, 120, 140, 650, 430, nullptr, nullptr,
        GetModuleHandleW(nullptr), nullptr);
    Check(window != nullptr, "native fixture window");
    ShowWindow(window, SW_SHOWNOACTIVATE);
    RECT normal{};
    GetWindowRect(window, &normal);
    auto capture = notes::CaptureWindowPlacement(window);
    Check(capture && Same(capture->bounds, normal) && !capture->maximized,
          "capture normal outer frame without workspace drift");
    ShowWindow(window, SW_SHOWMAXIMIZED);
    capture = notes::CaptureWindowPlacement(window);
    Check(capture && capture->maximized && Same(capture->bounds, normal),
          "maximize keeps normal restore bounds");
    ShowWindow(window, SW_MINIMIZE);
    capture = notes::CaptureWindowPlacement(window);
    Check(capture && capture->maximized && Same(capture->bounds, normal),
          "minimizing maximized window keeps restore target, not -32000");
    ShowWindow(window, SW_RESTORE);
    ShowWindow(window, SW_RESTORE);
    ShowWindow(window, SW_MINIMIZE);
    capture = notes::CaptureWindowPlacement(window);
    Check(capture && !capture->maximized && Same(capture->bounds, normal),
          "minimized normal window retains its normal frame");
    DestroyWindow(window);
    const HWND hidden_maximized = CreateWindowExW(0, L"STATIC", L"Hidden placement test",
        WS_OVERLAPPEDWINDOW | WS_MAXIMIZE, 120, 140, 650, 430, nullptr, nullptr,
        GetModuleHandleW(nullptr), nullptr);
    Check(hidden_maximized != nullptr && !IsWindowVisible(hidden_maximized) &&
          IsZoomed(hidden_maximized),
          "maximized target is established before first visible frame");
    capture = notes::CaptureWindowPlacement(hidden_maximized);
    Check(capture && capture->maximized && Same(capture->bounds, normal),
          "hidden maximized startup retains normal restore geometry");
    DestroyWindow(hidden_maximized);
    std::cout << "window defaults, persistence, negative/removed monitors, "
                 "DPI, taskbars, offscreen clamping and native min/max passed\n";
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
  return 0;
}

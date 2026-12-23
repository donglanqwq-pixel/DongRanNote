#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

#include <filesystem>
#include <optional>
#include <string>
#include <vector>

namespace notes {

struct WindowMonitor {
  std::wstring name;
  RECT work;
  UINT dpi;
};

struct WindowPlacement {
  RECT bounds;
  RECT work;
  UINT dpi = 96;
  bool maximized = false;
  std::wstring monitor;
};

// Coordinates are signed physical screen pixels, including negative monitors.
RECT FitWindowToWorkArea(RECT bounds, RECT work);
WindowPlacement ResolveWindowPlacement(
    const std::optional<WindowPlacement>& saved,
    const std::vector<WindowMonitor>& monitors);
std::filesystem::path WindowPlacementPath();
std::optional<WindowPlacement> ReadWindowPlacement(
    const std::filesystem::path& path);
bool WriteWindowPlacement(const std::filesystem::path& path,
                          const WindowPlacement& placement);
std::optional<WindowPlacement> CaptureWindowPlacement(HWND window);

}  // namespace notes
#endif

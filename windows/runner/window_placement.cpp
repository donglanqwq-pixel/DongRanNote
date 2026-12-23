#include "window_placement.h"

#include <shlobj.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <limits>

namespace notes {
namespace {

// Measured from the user's current 96-DPI window on 2026-11-24.
constexpr int kDefaultWidth = 1132;
constexpr int kDefaultHeight = 751;
constexpr std::uint32_t kFileVersion = 1;

struct StoredPlacement {
  std::uint32_t version;
  RECT bounds;
  RECT work;
  std::uint32_t dpi;
  std::uint32_t maximized;
  wchar_t monitor[CCHDEVICENAME];
};

bool ValidRect(RECT rect) {
  constexpr LONG limit = 10000000;
  return rect.left >= -limit && rect.top >= -limit &&
         rect.right <= limit && rect.bottom <= limit &&
         rect.right > rect.left && rect.bottom > rect.top;
}

bool ValidPlacement(const WindowPlacement& value) {
  return ValidRect(value.bounds) && ValidRect(value.work) &&
         value.dpi >= 48 && value.dpi <= 960 &&
         value.monitor.size() < CCHDEVICENAME;
}

double DistanceSquared(RECT bounds, RECT work) {
  const double x = (static_cast<double>(bounds.left) + bounds.right) / 2;
  const double y = (static_cast<double>(bounds.top) + bounds.bottom) / 2;
  const double dx = x - std::clamp(x, static_cast<double>(work.left),
                                  static_cast<double>(work.right));
  const double dy = y - std::clamp(y, static_cast<double>(work.top),
                                  static_cast<double>(work.bottom));
  return dx * dx + dy * dy;
}

}  // namespace

RECT FitWindowToWorkArea(RECT bounds, RECT work) {
  // Fit the whole outer frame, including its title bar, above the taskbar.
  const LONG width = std::clamp(bounds.right - bounds.left, 1L,
                                work.right - work.left);
  const LONG height = std::clamp(bounds.bottom - bounds.top, 1L,
                                 work.bottom - work.top);
  const LONG left = std::clamp(bounds.left, work.left, work.right - width);
  const LONG top = std::clamp(bounds.top, work.top, work.bottom - height);
  return {left, top, left + width, top + height};
}

WindowPlacement ResolveWindowPlacement(
    const std::optional<WindowPlacement>& saved,
    const std::vector<WindowMonitor>& monitors) {
  if (monitors.empty()) return {{0, 0, kDefaultWidth, kDefaultHeight},
                               {0, 0, kDefaultWidth, kDefaultHeight}};
  const auto* target = &monitors.front();
  if (saved && ValidPlacement(*saved)) {
    const auto same = std::find_if(monitors.begin(), monitors.end(),
        [&](const auto& monitor) { return monitor.name == saved->monitor; });
    if (same != monitors.end()) {
      target = &*same;
    } else {
      target = &*std::min_element(monitors.begin(), monitors.end(),
          [&](const auto& a, const auto& b) {
            return DistanceSquared(saved->bounds, a.work) <
                   DistanceSquared(saved->bounds, b.work);
          });
    }
    const double scale = static_cast<double>(target->dpi) / saved->dpi;
    const LONG width = static_cast<LONG>(std::lround(
        (saved->bounds.right - saved->bounds.left) * scale));
    const LONG height = static_cast<LONG>(std::lround(
        (saved->bounds.bottom - saved->bounds.top) * scale));
    const LONG left = target->work.left + static_cast<LONG>(std::lround(
        (saved->bounds.left - saved->work.left) * scale));
    const LONG top = target->work.top + static_cast<LONG>(std::lround(
        (saved->bounds.top - saved->work.top) * scale));
    return {FitWindowToWorkArea({left, top, left + width, top + height},
                               target->work),
            target->work, target->dpi, saved->maximized, target->name};
  }
  const LONG width = MulDiv(kDefaultWidth, target->dpi, 96);
  const LONG height = MulDiv(kDefaultHeight, target->dpi, 96);
  const LONG left = target->work.left +
                    (target->work.right - target->work.left - width) / 2;
  const LONG top = target->work.top +
                   (target->work.bottom - target->work.top - height) / 2;
  return {FitWindowToWorkArea({left, top, left + width, top + height},
                             target->work),
          target->work, target->dpi, false, target->name};
}

std::filesystem::path WindowPlacementPath() {
  // Keep automated Runner tests away from the user's window preferences too.
  const DWORD length = GetEnvironmentVariableW(L"DONRANNOTE_DATA_DIR", nullptr, 0);
  if (length) {
    std::wstring directory(length, L'\0');
    const DWORD copied = GetEnvironmentVariableW(
        L"DONRANNOTE_DATA_DIR", directory.data(), length);
    if (copied && copied < length) {
      directory.resize(copied);
      return std::filesystem::path(directory) / L"window-placement-v1.dat";
    }
  }
  PWSTR local = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local)))
    return {};
  const auto path = std::filesystem::path(local) / L"DongLan" /
                    L"DongRanNote" / L"window-placement-v1.dat";
  CoTaskMemFree(local);
  return path;
}

std::optional<WindowPlacement> ReadWindowPlacement(
    const std::filesystem::path& path) {
  if (path.empty()) return std::nullopt;
  StoredPlacement stored{};
  std::ifstream input(path, std::ios::binary);
  if (!input.read(reinterpret_cast<char*>(&stored), sizeof(stored)) ||
      input.peek() != std::char_traits<char>::eof() ||
      stored.version != kFileVersion || stored.maximized > 1 ||
      stored.monitor[CCHDEVICENAME - 1] != L'\0') return std::nullopt;
  WindowPlacement value{stored.bounds, stored.work, stored.dpi,
                         stored.maximized != 0, stored.monitor};
  return ValidPlacement(value) ? std::make_optional(value) : std::nullopt;
}

bool WriteWindowPlacement(const std::filesystem::path& path,
                          const WindowPlacement& placement) {
  if (path.empty() || !ValidPlacement(placement)) return false;
  StoredPlacement stored{};
  stored.version = kFileVersion;
  stored.bounds = placement.bounds;
  stored.work = placement.work;
  stored.dpi = placement.dpi;
  stored.maximized = placement.maximized ? 1 : 0;
  std::copy(placement.monitor.begin(), placement.monitor.end(), stored.monitor);
  std::error_code error;
  std::filesystem::create_directories(path.parent_path(), error);
  if (error) return false;
  const auto temporary = path.wstring() + L".tmp";
  {
    std::ofstream output(temporary, std::ios::binary | std::ios::trunc);
    output.write(reinterpret_cast<const char*>(&stored), sizeof(stored));
    output.flush();
    if (!output) return false;
  }
  if (MoveFileExW(temporary.c_str(), path.c_str(),
                  MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
  DeleteFileW(temporary.c_str());
  return false;
}

std::optional<WindowPlacement> CaptureWindowPlacement(HWND window) {
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  if (!GetWindowPlacement(window, &placement)) return std::nullopt;
  MONITORINFOEXW monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                       reinterpret_cast<MONITORINFO*>(&monitor))) return std::nullopt;
  RECT bounds = placement.rcNormalPosition;
  const bool maximized = placement.showCmd == SW_SHOWMAXIMIZED ||
      (IsIconic(window) && (placement.flags & WPF_RESTORETOMAXIMIZED));
  if (!IsIconic(window) && !IsZoomed(window)) {
    if (!GetWindowRect(window, &bounds)) return std::nullopt;
  } else {
    // WINDOWPLACEMENT uses workspace coordinates; persistence uses screen pixels.
    OffsetRect(&bounds, monitor.rcWork.left - monitor.rcMonitor.left,
               monitor.rcWork.top - monitor.rcMonitor.top);
  }
  return WindowPlacement{bounds, monitor.rcWork, GetDpiForWindow(window),
                          maximized, monitor.szDevice};
}

}  // namespace notes

#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

constexpr UINT_PTR kPlacementTimer = 0x4e50;

std::vector<notes::WindowMonitor> WindowMonitors() {
  std::vector<notes::WindowMonitor> monitors;
  EnumDisplayMonitors(nullptr, nullptr,
      [](HMONITOR monitor, HDC, LPRECT, LPARAM context) -> BOOL {
        auto& items = *reinterpret_cast<std::vector<notes::WindowMonitor>*>(context);
        MONITORINFOEXW info{};
        info.cbSize = sizeof(info);
        if (GetMonitorInfoW(monitor, reinterpret_cast<MONITORINFO*>(&info))) {
          notes::WindowMonitor item{info.szDevice, info.rcWork,
                                    FlutterDesktopGetDpiForMonitor(monitor)};
          if (info.dwFlags & MONITORINFOF_PRIMARY) items.insert(items.begin(), item);
          else items.push_back(item);
        }
        return TRUE;
      }, reinterpret_cast<LPARAM>(&monitors));
  return monitors;
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window(bool persist_placement)
    : placement_path_(notes::WindowPlacementPath()),
      persist_placement_(persist_placement) {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title, HWND cascade_from) {
  Destroy();

  const auto placement = notes::ResolveWindowPlacement(
      notes::ReadWindowPlacement(placement_path_), WindowMonitors());
  auto bounds = placement.bounds;
  maximize_on_show_ = persist_placement_ && placement.maximized;
  if (cascade_from) {
    if (const auto anchor = notes::CaptureWindowPlacement(cascade_from)) {
      bounds = anchor->bounds;
      // Keep the restored size even when the source window is maximized.
      RECT origin = bounds;
      if (!IsIconic(cascade_from)) GetWindowRect(cascade_from, &origin);
      const auto offset = MulDiv(30, static_cast<int>(anchor->dpi), 96);
      OffsetRect(&bounds, origin.left + offset - bounds.left,
                 origin.top + offset - bounds.top);
      bounds = notes::FitWindowToWorkArea(bounds, anchor->work);
    }
  }
  geometry_ready_ = false;

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  HWND window = CreateWindow(
      window_class, title.c_str(),
      WS_OVERLAPPEDWINDOW | (maximize_on_show_ ? WS_MAXIMIZE : 0),
      bounds.left, bounds.top, bounds.right - bounds.left,
      bounds.bottom - bounds.top,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  // Some taskbar hosts query WM_GETICON without falling back to the
  // window class. Publish the class-owned icons on every top-level HWND.
  SendMessageW(window, WM_SETICON, ICON_BIG,
               static_cast<LPARAM>(GetClassLongPtrW(window, GCLP_HICON)));
  SendMessageW(window, WM_SETICON, ICON_SMALL,
               static_cast<LPARAM>(GetClassLongPtrW(window, GCLP_HICONSM)));
  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  const bool previously_visible = ShowWindow(
      window_handle_, maximize_on_show_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  geometry_ready_ = true;
  return previously_visible;
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    if (that->ObservePlacement(window, message, wparam)) return 0;
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      MONITORINFO info{};
      info.cbSize = sizeof(info);
      RECT bounds = *newRectSize;
      if (GetMonitorInfo(MonitorFromRect(&bounds, MONITOR_DEFAULTTONEAREST), &info))
        bounds = notes::FitWindowToWorkArea(bounds, info.rcWork);
      SetWindowPos(hwnd, nullptr, bounds.left, bounds.top,
                   bounds.right - bounds.left, bounds.bottom - bounds.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      // The losing editor must not take keyboard focus back from the new HWND.
      if (LOWORD(wparam) != WA_INACTIVE && child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

bool Win32Window::ObservePlacement(HWND window, UINT message, WPARAM wparam) {
  if (message == WM_TIMER && wparam == kPlacementTimer) {
    KillTimer(window, kPlacementTimer);
    SavePlacement(window);
    return true;
  }
  if (!geometry_ready_) return false;
  switch (message) {
    case WM_ENTERSIZEMOVE:
      sizing_ = true;
      KillTimer(window, kPlacementTimer);
      break;
    case WM_EXITSIZEMOVE:
      sizing_ = false;
      SavePlacement(window);
      break;
    case WM_MOVE:
    case WM_SIZE:
      if (!sizing_ && !IsIconic(window)) SetTimer(window, kPlacementTimer, 500, nullptr);
      break;
    case WM_CLOSE:
      // Window preferences don't bypass the separate Dart document-save guard.
      SavePlacement(window);
      break;
    case WM_DESTROY:
      SavePlacement(window);
      geometry_ready_ = false;
      break;
    case WM_DISPLAYCHANGE:
      FitToCurrentWorkArea(window);
      break;
    case WM_SETTINGCHANGE:
      if (wparam == SPI_SETWORKAREA) FitToCurrentWorkArea(window);
      break;
  }
  return false;
}

void Win32Window::SavePlacement(HWND window) {
  if (!persist_placement_) return;
  if (const auto placement = notes::CaptureWindowPlacement(window)) {
    if (!notes::WriteWindowPlacement(placement_path_, *placement))
      OutputDebugStringW(L"DongRanNote: window placement could not be saved.\n");
  }
}

void Win32Window::FitToCurrentWorkArea(HWND window) {
  if (IsIconic(window) || IsZoomed(window)) return;
  RECT current{};
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetWindowRect(window, &current) ||
      !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &info)) return;
  const auto safe = notes::FitWindowToWorkArea(current, info.rcWork);
  if (!EqualRect(&current, &safe))
    SetWindowPos(window, nullptr, safe.left, safe.top, safe.right - safe.left,
                 safe.bottom - safe.top, SWP_NOZORDER | SWP_NOACTIVATE);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  if (GetActiveWindow() == window_handle_) SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // The hosted HWND may be destroyed synchronously by its controller. Do not
  // send focus/resize messages to it during nested teardown notifications.
  child_content_ = nullptr;
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}

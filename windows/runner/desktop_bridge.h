#pragma once
#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>
#include <optional>
#include <vector>
#include <windows.h>

class DesktopBridge {
public:
  // Nonzero view_id registers only that view's isolated drag/drop channel.
  DesktopBridge(flutter::BinaryMessenger *messenger, HWND window, HWND view,
                int64_t view_id = 0);
  ~DesktopBridge();
  static void ForwardLaunchFiles(HWND window);
  std::optional<LRESULT> Handle(UINT message, WPARAM wparam, LPARAM lparam);
  bool CanClose() const;

private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

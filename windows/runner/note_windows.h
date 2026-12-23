#pragma once

#include <flutter/flutter_engine.h>
#include <memory>
#include <optional>
#include <windows.h>

// Owns borrowed views of the primary engine, never another engine or store.
class NoteWindows {
 public:
  NoteWindows(flutter::FlutterEngine* engine, HWND primary_window);
  ~NoteWindows();
  std::optional<LRESULT> Handle(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

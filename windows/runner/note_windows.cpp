#include "note_windows.h"

#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <map>
#include <stdexcept>
#include <utility>

#include "desktop_bridge.h"
#include "transfer_data.h"
#include "win32_window.h"

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Channel = flutter::MethodChannel<Value>;
constexpr UINT kCollectWindows = WM_APP + 82;
constexpr UINT kCloseApproved = WM_APP + 83;
constexpr UINT_PTR kCloseTimer = 813;

// Exact ABI from Flutter's flutter_windows_internal.h. The SDK does not ship
// that header with its public artifacts. Resolve these two exports explicitly;
// an engine without multi-view support reports an error, never starts another.
struct ViewControllerProperties {
  int width;
  int height;
};
using EngineForId = FlutterDesktopEngineRef (*)(int64_t);
using CreateBorrowedView = FlutterDesktopViewControllerRef (*)(
    FlutterDesktopEngineRef, const ViewControllerProperties*);

const Value* Field(const Map& map, const char* key) {
  const auto found = map.find(Value(key));
  return found == map.end() ? nullptr : &found->second;
}
std::optional<int64_t> Integer(const Map& map, const char* key) {
  const auto* value = Field(map, key);
  if (!value) return std::nullopt;
  if (const auto* number = std::get_if<int64_t>(value)) return *number;
  if (const auto* number = std::get_if<int32_t>(value)) return *number;
  return std::nullopt;
}
std::optional<std::string> String(const Map& map, const char* key) {
  const auto* value = Field(map, key);
  if (value && std::get_if<std::string>(value))
    return std::get<std::string>(*value);
  return std::nullopt;
}
Value ViewArguments(int64_t id) {
  return Value(Map{{Value("viewId"), Value(id)}});
}

class NoteWindow final : public Win32Window {
 public:
  NoteWindow(flutter::FlutterEngine* engine, FlutterDesktopEngineRef native,
             CreateBorrowedView create,
             std::function<void(int64_t)> close_requested,
             std::function<void(int64_t)> closed)
      : Win32Window(false), engine_(engine), native_(native), create_(create),
        close_requested_(std::move(close_requested)), closed_(std::move(closed)) {}
  ~NoteWindow() override { Destroy(); }
  int64_t view_id() const { return view_id_; }
  bool CanClose() const { return !destroying_ && (!bridge_ || bridge_->CanClose()); }
  uint64_t close_generation() const { return close_generation_; }
  void CancelClose() {
    ++close_generation_;
    close_pending_ = false;
    if (GetHandle()) KillTimer(GetHandle(), kCloseTimer);
  }
  void ApproveClose(uint64_t generation) {
    // Queue teardown instead of destroying the view within a channel reply.
    if (GetHandle() && close_pending_ && close_generation_ == generation)
      PostMessage(GetHandle(), kCloseApproved, static_cast<WPARAM>(generation), 0);
  }

 protected:
  bool OnCreate() override {
    destroying_ = false;
    const auto frame = GetClientArea();
    ViewControllerProperties properties{frame.right - frame.left,
                                        frame.bottom - frame.top};
    controller_ = create_(native_, &properties);
    if (!controller_) return false;
    view_id_ = FlutterDesktopViewControllerGetViewId(controller_);
    const auto view = FlutterDesktopViewControllerGetView(controller_);
    SetChildContent(FlutterDesktopViewGetHWND(view));
    bridge_ = std::make_unique<DesktopBridge>(
        engine_->messenger(), GetHandle(), FlutterDesktopViewGetHWND(view), view_id_);
    FlutterDesktopViewControllerForceRedraw(controller_);
    return true;
  }
  void OnDestroy() override {
    if (destroying_) return;
    destroying_ = true;
    // Destroy synchronously reenters the host WndProc while Flutter resets its
    // view. Remove both forwarding targets before either destructor runs.
    const auto controller = std::exchange(controller_, nullptr);
    auto bridge = std::move(bridge_);
    Win32Window::OnDestroy();
    CancelClose();
    bridge.reset();
    if (controller) FlutterDesktopViewControllerDestroy(controller);
    if (!notified_ && view_id_ > 0) {
      notified_ = true;
      closed_(view_id_);
    }
  }
  LRESULT MessageHandler(HWND window, UINT message, WPARAM wparam,
                         LPARAM lparam) noexcept override {
    if (destroying_) {
      if (message == WM_DESTROY)
        return Win32Window::MessageHandler(window, message, wparam, lparam);
      if (message == WM_CLOSE || message == kCloseApproved ||
          (message == WM_TIMER && wparam == kCloseTimer)) return 0;
      return DefWindowProcW(window, message, wparam, lparam);
    }
    if (message == WM_CLOSE) {
      if (!close_pending_ && CanClose()) {
        close_pending_ = true;
        ++close_generation_;
        SetTimer(window, kCloseTimer, 10000, nullptr);
        close_requested_(view_id_);
      }
      return 0;
    }
    if (message == kCloseApproved) {
      if (!close_pending_ || wparam != close_generation_) return 0;
      CancelClose();
      if (CanClose()) Destroy();
      return 0;
    }
    if (message == WM_TIMER && wparam == kCloseTimer) {
      CancelClose();
      return 0;
    }
    if (bridge_) {
      const auto result = bridge_->Handle(message, wparam, lparam);
      if (result) return *result;
    }
    if (controller_) {
      LRESULT result = 0;
      if (FlutterDesktopViewControllerHandleTopLevelWindowProc(
              controller_, window, message, wparam, lparam, &result)) return result;
    }
    return Win32Window::MessageHandler(window, message, wparam, lparam);
  }

 private:
  flutter::FlutterEngine* engine_;
  FlutterDesktopEngineRef native_;
  CreateBorrowedView create_;
  FlutterDesktopViewControllerRef controller_ = nullptr;
  int64_t view_id_ = -1;
  bool close_pending_ = false;
  uint64_t close_generation_ = 0;
  bool notified_ = false;
  bool destroying_ = false;
  std::unique_ptr<DesktopBridge> bridge_;
  std::function<void(int64_t)> close_requested_;
  std::function<void(int64_t)> closed_;
};
}  // namespace

struct NoteWindows::Impl {
  flutter::FlutterEngine* engine;
  HWND primary;
  Channel channel;
  std::map<int64_t, std::unique_ptr<NoteWindow>> windows;
  // Callbacks may arrive after a child, or the whole primary engine, closes.
  std::shared_ptr<Impl*> life = std::make_shared<Impl*>(this);
  bool stopping = false;

  Impl(flutter::FlutterEngine* owner, HWND window)
      : engine(owner), primary(window),
        channel(owner->messenger(), "lightweight_notes/note_windows",
                &flutter::StandardMethodCodec::GetInstance()) {
    channel.SetMethodCallHandler([this](const auto& call, auto result) {
      Call(call, std::move(result));
    });
  }
  ~Impl() {
    stopping = true;
    *life = nullptr;
    channel.SetMethodCallHandler(nullptr);
    // Every borrowed controller is released before the primary controller.
    windows.clear();
  }
  void Closed(int64_t id) {
    if (stopping) return;
    channel.InvokeMethod("closed", std::make_unique<Value>(ViewArguments(id)));
    // Keep the C++ owner alive until the child WndProc has unwound.
    PostMessage(primary, kCollectWindows, 0, 0);
  }
  void RequestClose(int64_t id) {
    if (stopping) return;
    const auto current = windows.find(id);
    if (current == windows.end()) return;
    const auto generation = current->second->close_generation();
    const auto weak = life;
    auto finish = [weak, id, generation](bool approved) {
      auto* self = *weak;
      if (!self) return;
      const auto found = self->windows.find(id);
      if (found == self->windows.end()) return;
      if (found->second->close_generation() != generation) return;
      if (approved) found->second->ApproveClose(generation);
      else found->second->CancelClose();
    };
    channel.InvokeMethod("prepareToClose", std::make_unique<Value>(ViewArguments(id)),
        std::make_unique<flutter::MethodResultFunctions<Value>>(
            [finish](const Value* value) {
              finish(value && std::get_if<bool>(value) && std::get<bool>(*value));
            },
            [finish](const std::string&, const std::string&, const Value*) {
              finish(false);
            }, [finish] { finish(false); }));
  }
  void Call(const flutter::MethodCall<Value>& call,
            std::unique_ptr<flutter::MethodResult<Value>> result) {
    if (stopping) {
      result->Error("note_window_closing", "笔记库正在关闭");
      return;
    }
    const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    if (!args) {
      result->Error("invalid_arguments", "窗口参数无效");
      return;
    }
    const auto& method = call.method_name();
    try {
      if (method == "create") {
        const auto id = Integer(*args, "engineId");
        const auto title = String(*args, "title");
        if (!id || !title) throw std::runtime_error("窗口参数无效");
        const auto module = GetModuleHandleW(L"flutter_windows.dll");
        const auto for_id = reinterpret_cast<EngineForId>(
            GetProcAddress(module, "FlutterDesktopEngineForId"));
        const auto create = reinterpret_cast<CreateBorrowedView>(
            GetProcAddress(module, "FlutterDesktopEngineCreateViewController"));
        if (!for_id || !create) throw std::runtime_error("当前引擎不支持多窗口");
        const auto native = for_id(*id);
        if (!native || FlutterDesktopEngineGetPluginRegistrar(native, "NoteWindows") !=
                           engine->GetRegistrarForPlugin("NoteWindows"))
          throw std::runtime_error("窗口必须使用当前笔记库引擎");
        auto window = std::make_unique<NoteWindow>(engine, native, create,
            [this](int64_t view) { RequestClose(view); },
            [this](int64_t view) { Closed(view); });
        HWND anchor = primary;
        for (auto it = windows.rbegin(); it != windows.rend(); ++it) {
          if (it->second->GetHandle()) {
            anchor = it->second->GetHandle();
            break;
          }
        }
        if (!window->Create(notes::Wide(*title), anchor))
          throw std::runtime_error("无法创建笔记窗口");
        const auto view = window->view_id();
        windows.emplace(view, std::move(window));
        result->Success(Value(view));
        return;
      }
      const auto id = Integer(*args, "viewId");
      if (!id) throw std::runtime_error("窗口参数无效");
      const auto found = windows.find(*id);
      auto* child = found == windows.end() ? nullptr : found->second.get();
      const auto hwnd = *id == 0 ? primary : child ? child->GetHandle() : nullptr;
      if (method == "show" || method == "focus") {
        if (hwnd) {
          if (!IsWindowVisible(hwnd) && child) child->Show();
          else ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
          if (method == "focus") SetForegroundWindow(hwnd);
          SetActiveWindow(hwnd);
        }
        result->Success(Value(hwnd != nullptr));
      } else if (method == "destroy") {
        const bool allowed = child && hwnd && child->CanClose();
        if (allowed) child->Destroy();
        result->Success(Value(allowed));
      } else if (method == "setTitle") {
        const auto title = String(*args, "title");
        if (!title) throw std::runtime_error("窗口标题无效");
        result->Success(Value(hwnd && SetWindowTextW(hwnd, notes::Wide(*title).c_str())));
      } else result->NotImplemented();
    } catch (const std::exception& failure) {
      result->Error("note_window_failed", failure.what());
    }
  }
};

NoteWindows::NoteWindows(flutter::FlutterEngine* engine, HWND primary_window)
    : impl_(std::make_unique<Impl>(engine, primary_window)) {}
NoteWindows::~NoteWindows() = default;
std::optional<LRESULT> NoteWindows::Handle(UINT message, WPARAM, LPARAM) {
  if (message != kCollectWindows) return std::nullopt;
  if (impl_->stopping) return 0;
  for (auto it = impl_->windows.begin(); it != impl_->windows.end();) {
    if (!it->second->GetHandle()) it = impl_->windows.erase(it);
    else ++it;
  }
  return 0;
}

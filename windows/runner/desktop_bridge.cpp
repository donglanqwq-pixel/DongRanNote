#include "desktop_bridge.h"
#include "transfer_data.h"
#include "system_ocr.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <chrono>
#include <condition_variable>
#include <commctrl.h>
#include <deque>
#include <filesystem>
#include <flutter/method_result_functions.h>
#include <fstream>
#include <functional>
#include <mutex>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <thread>
#include <wrl/client.h>
#include <winrt/base.h>
#pragma comment(lib, "comctl32.lib")

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using flutter::MethodCall;
using flutter::MethodResult;
using flutter::MethodResultFunctions;
using Microsoft::WRL::ComPtr;
using Value = EncodableValue;
using Map = EncodableMap;
using Channel = flutter::MethodChannel<Value>;
namespace {
// Observe only this Flutter view. Never capture or synthesize desktop input.
class ViewMouseDrag {
public:
  ~ViewMouseDrag() { Detach(); }
  void Detach() {
    if (view_) RemoveWindowSubclass(view_, Procedure, reinterpret_cast<UINT_PTR>(this));
    view_ = nullptr;
  }
  bool Attach(HWND view, std::function<bool(POINT)> move) noexcept {
    Detach();
    move_ = std::move(move);
    if (!SetWindowSubclass(view, Procedure, reinterpret_cast<UINT_PTR>(this),
                           reinterpret_cast<DWORD_PTR>(this)))
      return false; // The existing beginArmDrag channel remains usable.
    view_ = view;
    return true;
  }
  bool Move(POINT point) noexcept {
    try {
      return move_ && move_(point);
    } catch (...) {
      // An optional fast path must not unwind through the Win32 dispatcher.
      return false;
    }
  }
private:
  static LRESULT CALLBACK Procedure(HWND view, UINT message, WPARAM wparam,
                                    LPARAM lparam, UINT_PTR id, DWORD_PTR data) {
    auto* self = reinterpret_cast<ViewMouseDrag*>(data);
    if (message == WM_NCDESTROY) {
      RemoveWindowSubclass(view, Procedure, id);
      self->view_ = nullptr;
    } else if (message == WM_MOUSEMOVE && (wparam & MK_LBUTTON)) {
      const POINT point{static_cast<short>(LOWORD(lparam)),
                        static_cast<short>(HIWORD(lparam))};
      // A consumed move belonged to the completed modal session. Do not replay
      // it into Flutter after the real mouse-up/cancellation has been handled.
      if (self->Move(point)) return 0;
    }
    return DefSubclassProc(view, message, wparam, lparam);
  }
  HWND view_ = nullptr;
  std::function<bool(POINT)> move_;
};

constexpr ULONG_PTR kLaunchFile = 0x444e4631;
constexpr size_t kLaunchLimit = 256 * 1024 * 1024;
void ReadLaunchFiles(const std::function<void(notes::Item)>& accept) {
  int count = 0;
  auto args = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!args) return;
  std::unique_ptr<void, decltype(&LocalFree)> cleanup(args, LocalFree);
  size_t total = 0;
  int delivered = 0;
  for (int i = 1; i < count && delivered < 32; ++i) {
    auto item = notes::ReadFileItem(args[i], true, true);
    if (!item.text.empty()) {
      auto text = notes::Utf8(item.text);
      item.bytes.assign(text.begin(), text.end());
    }
    if (item.bytes.empty()) continue;
    total += item.bytes.size();
    if (total > kLaunchLimit) break;
    accept(std::move(item));
    ++delivered;
  }
}

constexpr UINT kAction = WM_APP + 81;
const Value *Field(const Map &map, const char *key) {
  auto found = map.find(Value(key));
  return found == map.end() ? nullptr : &found->second;
}
std::string String(const Map &map, const char *key) {
  const auto *v = Field(map, key);
  return v && std::holds_alternative<std::string>(*v)
             ? std::get<std::string>(*v)
             : "";
}
double Number(const Map &map, const char *key) {
  const auto *v = Field(map, key);
  if (!v)
    return 0;
  if (auto x = std::get_if<double>(v))
    return *x;
  if (auto x = std::get_if<int32_t>(v))
    return *x;
  if (auto x = std::get_if<int64_t>(v))
    return static_cast<double>(*x);
  return 0;
}
bool Flag(const Map &map, const char *key) {
  const auto *v = Field(map, key);
  return v && std::get_if<bool>(v) && std::get<bool>(*v);
}
bool MouseDragReady(const Map& offer, POINT point, double scale,
                    ULONGLONG elapsed, bool leftDown) {
  if (!leftDown || !Flag(offer, "mouse")) return false;
  const auto dx = point.x / scale - Number(offer, "gripX");
  const auto dy = point.y / scale - Number(offer, "gripY");
  const auto slop = Number(offer, "dragSlop");
  return static_cast<double>(elapsed) >= Number(offer, "holdMs") && slop >= 0 &&
         dx * dx + dy * dy > slop * slop;
}
notes::Bytes Bytes(const Map &map, const char *key) {
  const auto *v = Field(map, key);
  return v && std::get_if<notes::Bytes>(v) ? std::get<notes::Bytes>(*v)
                                           : notes::Bytes{};
}
Value EncodeItem(const notes::Item &item, double x = 0, double y = 0) {
  Map map{{Value("x"), Value(x)}, {Value("y"), Value(y)}};
  if (!item.text.empty())
    map[Value("text")] = Value(notes::Utf8(item.text));
  else {
    map[Value("name")] = Value(notes::Utf8(item.name));
    map[Value("bytes")] = Value(item.bytes);
    map[Value("document")] = Value(item.document);
  }
  return Value(map);
}
std::wstring Mime(const std::wstring &name) {
  auto ext = std::filesystem::path(name).extension().wstring();
  std::transform(ext.begin(), ext.end(), ext.begin(), towlower);
  if (ext == L".pdf")
    return L"application/pdf";
  if (ext == L".md" || ext == L".markdown")
    return L"text/markdown";
  if (ext == L".png")
    return L"image/png";
  if (ext == L".jpg" || ext == L".jpeg")
    return L"image/jpeg";
  if (ext == L".webp")
    return L"image/webp";
  if (ext == L".bmp")
    return L"image/bmp";
  if (ext == L".txt")
    return L"text/plain";
  return L"application/octet-stream";
}
// DoDragDrop runs a nested STA loop. A lazy Shell request can arrive there;
// Pump only platform wakes, bridge completions and painting/timers. OLE owns
// queued mouse/keyboard input: consuming its release/escape here strands the
// modal drag until a later input arrives.
bool PumpUntil(const std::function<bool()> &done, DWORD timeout) {
  const auto start = GetTickCount64();
  while (!done()) {
    if (GetTickCount64() - start >= timeout)
      return false;
    bool dispatched = false;
    for (const UINT allowed : {UINT(WM_NULL), UINT(WM_PAINT), UINT(WM_TIMER), kAction}) {
      // Flutter's Windows TaskRunnerWindow posts WM_NULL. A 0..0 filter
      // means ALL messages; 0..WM_CREATE selects its wake on this thread
      // without consuming input. WM_CREATE normally arrives synchronously.
      MSG message{};
      if (PeekMessage(&message, nullptr, allowed,
                      allowed == WM_NULL ? WM_CREATE : allowed, PM_REMOVE)) {
        // PeekMessage reports WM_QUIT irrespective of the requested filter.
        if (message.message == WM_QUIT) {
          PostQuitMessage(static_cast<int>(message.wParam));
          return false;
        }
        DispatchMessage(&message);
        dispatched = true;
        if (done()) return true;
        if (GetTickCount64() - start >= timeout) return false;
      }
    }
    // Leave already-observed input to OLE. Wait only for new platform work,
    // sent calls, painting or timers (no MWMO_INPUTAVAILABLE busy wake).
    if (!dispatched)
      MsgWaitForMultipleObjectsEx(0, nullptr, 10,
          QS_POSTMESSAGE | QS_SENDMESSAGE | QS_PAINT | QS_TIMER, 0);
  }
  return true;
}
class Target final : public IDropTarget {
public:
  std::function<bool(IDataObject *, POINTL, bool)> accept;
  std::function<void(IDataObject *, POINTL)> drop;
  std::function<bool()> local;
  std::function<void()> leave;
  Target() {
    CoCreateInstance(CLSID_DragDropHelper, nullptr, CLSCTX_INPROC_SERVER,
                     IID_PPV_ARGS(&helper_));
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
    if (!out)
      return E_POINTER;
    *out = nullptr;
    if (id != IID_IUnknown && id != IID_IDropTarget)
      return E_NOINTERFACE;
    *out = static_cast<IDropTarget *>(this);
    AddRef();
    return S_OK;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    auto n = --refs_;
    if (!n)
      delete this;
    return n;
  }
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject *data, DWORD, POINTL point,
                                      DWORD *effect) override {
    data_ = data;
    Effect(point, effect);
    if (helper_) {
      POINT p{point.x, point.y};
      helper_->DragEnter(WindowFromPoint(p), data, &p, *effect);
    }
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL point,
                                     DWORD *effect) override {
    Effect(point, effect);
    if (helper_) {
      POINT p{point.x, point.y};
      helper_->DragOver(&p, *effect);
    }
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (leave) leave();
    data_.Reset();
    if (helper_)
      helper_->DragLeave();
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE Drop(IDataObject *data, DWORD, POINTL point,
                                 DWORD *effect) override {
    const bool allowed = accept(data, point, true);
    *effect = allowed ? (local() ? DROPEFFECT_MOVE : DROPEFFECT_COPY)
                      : DROPEFFECT_NONE;
    if (helper_) {
      POINT p{point.x, point.y};
      helper_->Drop(data, &p, *effect);
    }
    if (allowed && !local())
      drop(data, point);
    data_.Reset();
    return S_OK;
  }

private:
  void Effect(POINTL point, DWORD *effect) {
    *effect = accept(data_.Get(), point, false)
                  ? (local() ? DROPEFFECT_MOVE : DROPEFFECT_COPY)
                  : DROPEFFECT_NONE;
  }
  std::atomic<ULONG> refs_{1};
  ComPtr<IDataObject> data_;
  ComPtr<IDropTargetHelper> helper_;
};
} // namespace

struct DesktopBridge::Impl {
  struct Lifetime {
    explicit Lifetime(Impl *value) : owner(value) {}
    std::atomic<Impl *> owner;
    std::mutex mutex;
    std::deque<std::function<void()>> actions;
    Impl *load() const { return owner.load(); }
    void stop() {
      std::lock_guard<std::mutex> lock(mutex);
      owner.store(nullptr);
      actions.clear();
    }
    void post(HWND window, std::function<void()> action) {
      std::lock_guard<std::mutex> lock(mutex);
      if (!owner.load())
        return;
      actions.push_back(std::move(action));
      PostMessage(window, kAction, 0, 0);
    }
    void drain() {
      std::deque<std::function<void()>> pendingActions;
      {
        std::lock_guard<std::mutex> lock(mutex);
        pendingActions.swap(actions);
      }
      for (auto &action : pendingActions)
        if (owner.load())
          action();
    }
  };
  HWND window, view;
  ViewMouseDrag mouseDrag;
  ULONGLONG armedAt = 0;
  std::unique_ptr<Channel> files, drops, lifecycle, ocr;
  bool ocr_busy = false;
  std::thread ocr_worker;
  std::mutex ocr_mutex;
  std::condition_variable ocr_ready;
  std::function<void()> ocr_work;
  bool ocr_stopping = false;
  ComPtr<Target> target;
  std::vector<notes::Item> pending;
  Map armed;
  std::string activeDrag;
  bool documents = false, pdf = false, receiving = false, closing = false,
       allowClose = false, ready = false;
  uint64_t closeGeneration = 0;
  bool drainingSync = false;
  std::vector<HWND> closingWindows;
  std::wstring previousTitle;
  int providerDepth = 0;
  int receiver = 0;
  std::shared_ptr<Lifetime> alive;
  std::filesystem::path dragDirectory;
  uint64_t nextFile = 0;
  int64_t dragViewId = 0;
  Impl(flutter::BinaryMessenger *messenger, HWND w, HWND v, int64_t view_id)
      : window(w), view(v), alive(std::make_shared<Lifetime>(this)) {
    dragViewId = view_id;
    auto codec = &flutter::StandardMethodCodec::GetInstance();
    drops = std::make_unique<Channel>(messenger,
        view_id == 0 ? "lightweight_notes/drop"
                     : "lightweight_notes/drop/" + std::to_string(view_id), codec);
    target.Attach(new Target());
    target->local = [this] { return !activeDrag.empty(); };
    target->leave = [this] {
      if (!activeDrag.empty()) {
        drops->InvokeMethod("localDrag", std::make_unique<Value>(
            Map{{Value("id"), Value(activeDrag)}}));
      }
    };
    target->accept = [this](IDataObject *data, POINTL point, bool commit) {
      return Accept(data, point, commit);
    };
    target->drop = [this](IDataObject *data, POINTL point) {
      Receive(data, point);
    };
    if (FAILED(RegisterDragDrop(view, target.Get())))
      throw std::runtime_error("无法注册 Windows 拖放");
    drops->SetMethodCallHandler([this](const auto &call, auto result) {
      Drops(call, std::move(result));
    });
    mouseDrag.Attach(view, [this](POINT point) {
      if (closing || !activeDrag.empty() || String(armed, "id").empty() ||
          !MouseDragReady(armed, point, GetDpiForWindow(this->view) / 96.0,
                          GetTickCount64() - armedAt,
                          (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0))
        return false;
      const auto offer = armed;
      StartDrag(offer);
      return true;
    });
    // A secondary view shares the primary engine's global bridges and plugins.
    // It must never register or remove those handlers, nor replay launch files.
    if (view_id != 0) return;
    files =
        std::make_unique<Channel>(messenger, "lightweight_notes/files", codec);
    lifecycle =
        std::make_unique<Channel>(messenger, "lightweight_notes/window", codec);
    ocr = std::make_unique<Channel>(messenger, "lightweight_notes/ocr", codec);
    ocr->SetMethodCallHandler([this](const auto& call, auto result) {
      Ocr(call, std::move(result));
    });
    files->SetMethodCallHandler([this](const auto &call, auto result) {
      Files(call, std::move(result));
    });
    lifecycle->SetMethodCallHandler([this](const auto &call, auto result) {
      if (call.method_name() == "ready") {
        ready = true;
        result->Success();
      } else
        result->NotImplemented();
    });
    try {
      ReadLaunchFiles([this](notes::Item item) { pending.push_back(std::move(item)); });
    } catch (const std::exception &error) {
      pendingError = error.what();
    }
    // Keep one MTA alive across capability queries and recognition. Releasing
    // it between calls can invalidate cached Windows activation factories.
    ocr_worker = std::thread([this] {
      bool initialized = false;
      try {
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        initialized = true;
      } catch (...) {}
      for (;;) {
        std::function<void()> work;
        {
          std::unique_lock<std::mutex> lock(ocr_mutex);
          ocr_ready.wait(lock, [this] { return ocr_stopping || ocr_work; });
          if (ocr_stopping) break;
          work = std::move(ocr_work);
          ocr_work = nullptr;
        }
        work();
      }
      if (initialized) {
        winrt::clear_factory_cache();
        winrt::uninit_apartment();
      }
    });
  }
  std::string pendingError;
  ~Impl() {
    mouseDrag.Detach();
    alive->stop();
    {
      std::lock_guard<std::mutex> lock(ocr_mutex);
      ocr_stopping = true;
    }
    ocr_ready.notify_one();
    if (ocr_worker.joinable()) ocr_worker.join();
    RevokeDragDrop(view);
    if (files) files->SetMethodCallHandler(nullptr);
    drops->SetMethodCallHandler(nullptr);
    if (lifecycle) lifecycle->SetMethodCallHandler(nullptr);
    if (ocr) ocr->SetMethodCallHandler(nullptr);
    // Files handed to another process live for this session; do not remove
    // them immediately at mouse-up while the receiver may still be reading.
  }
  void Post(std::function<void()> action) {
    alive->post(window, std::move(action));
  }
  void Ocr(const MethodCall<Value>& call,
           std::unique_ptr<MethodResult<Value>> result) {
    const auto method = call.method_name();
    if (method != "capabilities" && method != "recognize") {
      result->NotImplemented();
      return;
    }
    if (ocr_busy) {
      result->Error("ocr_busy", "系统识别正在处理上一张图像");
      return;
    }
    Map arguments;
    if (call.arguments() && std::get_if<Map>(call.arguments())) {
      arguments = std::get<Map>(*call.arguments());
    }
    auto bytes = Bytes(arguments, "bytes");
    const auto language = String(arguments, "language");
    if (method == "recognize" && (bytes.empty() || bytes.size() > 16 * 1024 * 1024)) {
      result->Error("ocr_invalid_image", "识别图像为空或超过16 MiB");
      return;
    }
    ocr_busy = true;
    const auto life = alive;
    const auto hwnd = window;
    auto reply = std::shared_ptr<MethodResult<Value>>(std::move(result));
    auto work = [life, hwnd, reply, method, language, bytes = std::move(bytes)] {
      Value value;
      std::string error;
      try {
        if (method == "capabilities") {
          const auto capabilities = notes::QuerySystemOcr();
          EncodableList languages;
          for (const auto& tag : capabilities.languages) languages.emplace_back(tag);
          value = Value(Map{{Value("languages"), Value(languages)},
                            {Value("maxImageDimension"), Value(capabilities.max_image_dimension)},
                            {Value("available"), Value(!languages.empty())}});
        } else {
          const auto recognized = notes::RecognizeSystemText(bytes, language);
          EncodableList lines;
          for (const auto& line : recognized.lines) {
            EncodableList words;
            for (const auto& word : line.words) {
              words.emplace_back(Map{{Value("text"), Value(word.text)},
                {Value("bounds"), Value(EncodableList{Value(word.x), Value(word.y),
                  Value(word.width), Value(word.height)})}});
            }
            lines.emplace_back(Map{{Value("text"), Value(line.text)},
                                    {Value("words"), Value(words)}});
          }
          value = Value(Map{{Value("width"), Value(recognized.width)},
            {Value("height"), Value(recognized.height)},
            {Value("language"), Value(recognized.language)}, {Value("lines"), Value(lines)}});
        }
      } catch (const std::exception& failure) {
        error = failure.what();
      } catch (...) {
        error = "系统文字识别不可用";
      }
      life->post(hwnd, [life, reply, method, value = std::move(value), error] {
        const auto self = life->load();
        if (!self) return;
        self->ocr_busy = false;
        if (error.empty()) reply->Success(value);
        else if (method == "capabilities") {
          reply->Success(Value(Map{{Value("available"), Value(false)},
            {Value("languages"), Value(EncodableList{})}, {Value("maxImageDimension"), Value(0)}}));
        } else reply->Error("ocr_failed", error);
      });
    };
    {
      std::lock_guard<std::mutex> lock(ocr_mutex);
      ocr_work = std::move(work);
    }
    ocr_ready.notify_one();
  }
  Value Call(Channel &channel, const std::string &method, Value arguments,
             DWORD timeout = 30000) {
    // Channel replies pump a nested message loop; keep the bridge and its
    // owning view alive until the OLE callback has returned.
    struct Lease {
      int& depth;
      explicit Lease(int& value) : depth(value) { ++depth; }
      ~Lease() { --depth; }
    } lease(providerDepth);
    struct Reply {
      bool done = false;
      Value value;
    };
    auto reply = std::make_shared<Reply>();
    auto finish = [reply] { reply->done = true; };
    channel.InvokeMethod(method, std::make_unique<Value>(std::move(arguments)),
                         std::make_unique<MethodResultFunctions<Value>>(
                             [reply](const Value *value) {
                               if (value)
                                 reply->value = *value;
                               reply->done = true;
                             },
                             [finish](const std::string &, const std::string &,
                                      const Value *) { finish(); },
                             finish));
    if (!PumpUntil([reply] { return reply->done; }, timeout))
      return Value();
    return reply->value;
  }
  Map Position(POINTL point) const {
    POINT p{point.x, point.y};
    ScreenToClient(view, &p);
    const auto scale = GetDpiForWindow(view) / 96.0;
    return {{Value("receiver"), Value(receiver)},
            {Value("x"), Value(p.x / scale)},
            {Value("y"), Value(p.y / scale)}};
  }
  bool Accept(IDataObject *data, POINTL point, bool commit) {
    auto position = Position(point);
    if (!activeDrag.empty()) {
      position[Value("id")] = Value(activeDrag);
      position[Value("commit")] = Value(commit);
      const auto reply = Call(*drops, "localDrag", Value(position), 1000);
      return std::get_if<bool>(&reply) && std::get<bool>(reply);
    }
    if (!receiver || receiving || !data)
      return false;
    const bool supported =
        notes::HasFormat(data, CF_HDROP) ||
        notes::HasFormat(data, CF_UNICODETEXT) ||
        notes::HasFormat(data, CF_DIB) || notes::HasFormat(data, CF_DIBV5) ||
        notes::HasFormat(
            data, static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"PNG"))) ||
        notes::HasFormat(data, static_cast<CLIPFORMAT>(RegisterClipboardFormatW(
                                   CFSTR_FILEDESCRIPTORW)));
    if (!supported || !commit)
      return supported;
    const auto reply = Call(*drops, "dropBegin", Value(position), 3000);
    return std::get_if<bool>(&reply) && std::get<bool>(reply);
  }
  void Error(const std::string &message, int id) {
    drops->InvokeMethod("dropError", std::make_unique<Value>(Map{
                                         {Value("receiver"), Value(id)},
                                         {Value("message"), Value(message)}}));
  }
  void Receive(IDataObject *data, POINTL point) {
    receiving = true;
    const int id = receiver;
    auto position = Position(point);
    IStream *stream = nullptr;
    if (FAILED(CoMarshalInterThreadInterfaceInStream(IID_IDataObject, data,
                                                     &stream))) {
      receiving = false;
      Error("无法读取拖入内容", id);
      return;
    }
    const auto life = alive;
    const auto hwnd = window;
    const bool docs = documents, allowPdf = pdf;
    std::thread([life, hwnd, stream, id, position, docs, allowPdf] {
      const auto initialized =
          CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
      ComPtr<IDataObject> source;
      std::vector<notes::Item> items;
      std::string error;
      const auto unmarshaled =
          CoGetInterfaceAndReleaseStream(stream, IID_PPV_ARGS(&source));
      try {
        if (FAILED(initialized) || FAILED(unmarshaled))
          throw std::runtime_error("无法读取拖入内容");
        items = notes::ReadDrop(source.Get(), docs, allowPdf);
      } catch (const std::exception &e) {
        error = e.what();
      }
      source.Reset();
      if (SUCCEEDED(initialized))
        CoUninitialize();
      auto action = [life, id, position, items = std::move(items), error] {
        auto *self = life->load();
        if (!self)
          return;
        if (self->receiver != id) {
          return;
        }
        if (!error.empty()) {
          self->receiving = false;
          self->Error(error, id);
          return;
        }
        EncodableList values;
        for (const auto &item : items)
          values.push_back(
              EncodeItem(item, Number(position, "x"), Number(position, "y")));
        self->drops->InvokeMethod(
            "dropBatch",
            std::make_unique<Value>(Map{{Value("receiver"), Value(id)},
                                        {Value("items"), Value(values)}}),
            std::make_unique<MethodResultFunctions<Value>>(
                [life, id](const Value *) {
                  if (auto *s = life->load(); s && s->receiver == id)
                    s->receiving = false;
                },
                [life, id](const std::string &, const std::string &,
                           const Value *) {
                  if (auto *s = life->load(); s && s->receiver == id)
                    s->receiving = false;
                },
                [life, id] {
                  if (auto *s = life->load(); s && s->receiver == id)
                    s->receiving = false;
                }));
      };
      life->post(hwnd, std::move(action));
    }).detach();
  }
  void Files(const MethodCall<Value> &call,
             std::unique_ptr<MethodResult<Value>> result) {
    try {
      const auto &method = call.method_name();
      if (method == "getPendingFiles") {
        EncodableList values;
        for (const auto &item : pending) {
          Map map{{Value("name"), Value(notes::Utf8(item.name))},
                  {Value("data"), Value(item.bytes)},
                  {Value("mimeType"), Value(notes::Utf8(Mime(item.name)))}};
          values.emplace_back(map);
        }
        pending.clear();
        result->Success(Value(values));
        if (!pendingError.empty()) {
          files->InvokeMethod("incomingFileError",
                              std::make_unique<Value>(pendingError));
          pendingError.clear();
        }
      } else if (method == "clipboardRevision")
        result->Success(Value(std::to_string(GetClipboardSequenceNumber())));
      else if (method == "clipboardContent" || method == "clipboardImage") {
        const auto before = GetClipboardSequenceNumber();
        const auto items = notes::ReadClipboard();
        Map content{{Value("revision"), Value(std::to_string(before))}};
        if (GetClipboardSequenceNumber() != before)
          throw std::runtime_error("剪贴板已变化，请重试");
        if (OpenClipboard(window)) {
          content[Value("ownerToken")] = Value(notes::ClipboardOwner());
          CloseClipboard();
        }
        if (GetClipboardSequenceNumber() != before)
          throw std::runtime_error("剪贴板已变化，请重试");
        for (const auto &item : items) {
          if (!item.text.empty())
            content[Value("text")] = Value(notes::Utf8(item.text));
          else
            content[Value("image")] =
                Value(Map{{Value("name"), Value(notes::Utf8(item.name))},
                          {Value("data"), Value(item.bytes)}});
        }
        if (method == "clipboardImage") {
          const auto *image = Field(content, "image");
          result->Success(image ? *image : Value());
        } else
          result->Success(Value(content));
      } else if (method == "writeClipboard" && call.arguments() &&
                 std::get_if<Map>(call.arguments())) {
        const auto &map = std::get<Map>(*call.arguments());
        DWORD revision = 0;
        if (!notes::WriteClipboard(window, Bytes(map, "png"),
                                   notes::Wide(String(map, "text")),
                                   String(map, "token"), &revision))
          throw std::runtime_error("无法写入系统剪贴板，请重试");
        result->Success(Value(std::to_string(revision)));
      } else if (method == "capabilities")
        result->Success(Value(Map{{Value("clipboardImage"), Value(true)},
                                  {Value("composePdf"), Value(false)}}));
      else
        result->NotImplemented();
    } catch (const std::exception &error) {
      result->Error("transfer_failed", error.what());
    }
  }
  std::wstring Export(const std::string &id, const Map &offer) {
    struct Lease {
      int &depth;
      explicit Lease(int &value) : depth(value) { ++depth; }
      ~Lease() { --depth; }
    } lease(providerDepth);
    const auto value = Call(*drops, "prepareDrag", Value(id));
    const auto *data = std::get_if<notes::Bytes>(&value);
    if (!data || data->empty() || data->size() > 128 * 1024 * 1024)
      return {};
    if (dragDirectory.empty()) {
      wchar_t temp[32768];
      const auto n =
          GetEnvironmentVariableW(L"DONRANNOTE_DATA_DIR", temp, 32768);
      std::filesystem::path base;
      if (n && n < 32768)
        base = temp;
      else {
        PWSTR path = nullptr;
        if (FAILED(
                SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &path)))
          return {};
        base = std::filesystem::path(path) / L"DongRanNote";
        CoTaskMemFree(path);
      }
      dragDirectory =
          base / L"drag-cache" / std::to_wstring(GetCurrentProcessId());
      if (dragViewId != 0) dragDirectory /= std::to_wstring(dragViewId);
      std::filesystem::create_directories(dragDirectory);
    }
    auto name = std::filesystem::path(notes::Wide(String(offer, "name")))
                    .filename()
                    .wstring();
    if (name.empty() || name == L"." || name == L".." ||
        name.find_first_of(L"<>:\"|?*") != std::wstring::npos)
      return {};
    const auto folder = dragDirectory / std::to_wstring(++nextFile);
    std::filesystem::create_directories(folder);
    const auto path = folder / name;
    std::ofstream file(path, std::ios::binary);
    file.write(reinterpret_cast<const char *>(data->data()), data->size());
    if (!file)
      return {};
    return path.wstring();
  }
  void StartDrag(const Map &offer) {
    if (!activeDrag.empty())
      return;
    const auto id = String(offer, "id");
    if (id.empty() || String(armed, "id") != id)
      return;
    if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) {
      // Pointer-aware Flutter hosts do not necessarily receive the promoted
      // mouse stream that OLE requires. Use the system's primary-contact
      // conversion on Windows versions that expose it, never synthesize input.
      using PromotePointer = BOOL(WINAPI *)();
      const auto user32 = GetModuleHandleW(L"user32.dll");
      OSVERSIONINFOEXW version{};
      version.dwOSVersionInfoSize = sizeof(version);
      version.dwMajorVersion = 10;
      version.dwBuildNumber = 22000;
      auto condition =
          VerSetConditionMask(0, VER_MAJORVERSION, VER_GREATER_EQUAL);
      condition =
          VerSetConditionMask(condition, VER_BUILDNUMBER, VER_GREATER_EQUAL);
      if (!VerifyVersionInfoW(&version, VER_MAJORVERSION | VER_BUILDNUMBER,
                              condition))
        return;
      const auto promote = reinterpret_cast<PromotePointer>(
          GetProcAddress(user32, MAKEINTRESOURCEA(2811)));
      if (Flag(offer, "mouse") || !promote || !promote())
        return;
    }
    activeDrag = id;
    drops->InvokeMethod("retainDrag", std::make_unique<Value>(id));
    ComPtr<IDataObject> data;
    data.Attach(notes::DragData(
        notes::Wide(String(offer, "text")),
        String(offer, "name").empty() ? std::function<std::wstring()>{}
                                      : [life = alive, id, offer] {
                                          auto *self = life->load();
                                          return self ? self->Export(id, offer)
                                                      : std::wstring{};
                                        }));
    if (data) {
      const auto pixels = Bytes(offer, "preview");
      const auto scale = GetDpiForWindow(view) / 96.0;
      if (!pixels.empty()) {
        ComPtr<IDragSourceHelper> helper;
        HBITMAP bitmap = notes::PreviewBitmap(
            pixels, static_cast<int>(Number(offer, "previewWidth") * scale),
            static_cast<int>(Number(offer, "previewHeight") * scale));
        if (bitmap && SUCCEEDED(CoCreateInstance(CLSID_DragDropHelper, nullptr,
                                                 CLSCTX_INPROC_SERVER,
                                                 IID_PPV_ARGS(&helper)))) {
          SHDRAGIMAGE image{};
          BITMAP description{};
          GetObject(bitmap, sizeof(description), &description);
          image.sizeDragImage = {description.bmWidth, description.bmHeight};
          image.hbmpDragImage = bitmap;
          image.crColorKey = CLR_NONE;
          image.ptOffset = {
              static_cast<LONG>(Number(offer, "hotspotX") * scale),
              static_cast<LONG>(Number(offer, "hotspotY") * scale)};
          helper->InitializeFromBitmap(&image, data.Get());
        }
        if (bitmap)
          DeleteObject(bitmap);
      }
      drops->InvokeMethod("dragStarted", std::make_unique<Value>(id));
      ComPtr<IDropSource> source;
      source.Attach(notes::DragSource());
      DWORD effect = 0;
      DoDragDrop(data.Get(), source.Get(), DROPEFFECT_COPY | DROPEFFECT_MOVE,
                 &effect);
      drops->InvokeMethod("dragEnded", std::make_unique<Value>(id));
    }
    drops->InvokeMethod("releaseDrag", std::make_unique<Value>(id));
    activeDrag.clear();
    armed.clear();
  }
  void Drops(const MethodCall<Value> &call,
             std::unique_ptr<MethodResult<Value>> result) {
    const auto &method = call.method_name();
    if (method == "enable" && call.arguments() &&
        std::get_if<Map>(call.arguments())) {
      const auto &map = std::get<Map>(*call.arguments());
      receiver = static_cast<int>(Number(map, "receiver"));
      documents = Flag(map, "documents");
      pdf = Flag(map, "pdf");
      receiving = false;
      result->Success();
    } else if (method == "disable") {
      receiver = 0;
      receiving = false;
      result->Success();
    } else if (method == "armDrag" && call.arguments() &&
               std::get_if<Map>(call.arguments())) {
      armed = std::get<Map>(*call.arguments());
      armedAt = GetTickCount64();
      result->Success();
    } else if (method == "disarmDrag") {
      const auto requested = call.arguments()
          ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (requested && *requested == String(armed, "id") &&
          activeDrag.empty() && !armed.empty()) {
        drops->InvokeMethod("discardDrag",
                            std::make_unique<Value>(String(armed, "id")));
        armed.clear();
      }
      result->Success();
    } else if (method == "beginArmDrag") {
      const auto offer = armed;
      result->Success();
      const auto requested = call.arguments()
          ? std::get_if<std::string>(call.arguments()) : nullptr;
      const auto id = String(offer, "id");
      if (!requested || id.empty() || *requested != id)
        return;
      // The reply releases the messenger reply lock before the modal OLE loop.
      // Avoid another message-queue turn for a mouse that is still armed;
      // StartDrag rechecks the real left button and the active session.
      if (Flag(offer, "mouse") && String(armed, "id") == id) {
        StartDrag(offer);
      } else {
        Post([this, offer] { StartDrag(offer); });
      }
    } else
      result->NotImplemented();
  }
  void Close() {
    if (closing)
      return;
    if (!ready) {
      allowClose = true;
      PostMessage(window, WM_CLOSE, 0, 0);
      return;
    }
    if (!activeDrag.empty() || providerDepth)
      return;
    closing = true;
    previousTitle.resize(GetWindowTextLengthW(window) + 1);
    previousTitle.resize(GetWindowTextW(window, previousTitle.data(),
                                        static_cast<int>(previousTitle.size())));
    SetWindowTextW(window, L"冬冉Note · 正在保存");
    // The primary view and detached editors share one repository. Do not
    // accept new edits between the save barrier and actual process exit.
    EnumThreadWindows(GetCurrentThreadId(), [](HWND hwnd, LPARAM param) -> BOOL {
      auto* self = reinterpret_cast<Impl*>(param);
      if (GetClassLongPtrW(hwnd, GCW_ATOM) ==
              GetClassLongPtrW(self->window, GCW_ATOM) &&
          IsWindowEnabled(hwnd)) {
        self->closingWindows.push_back(hwnd);
        EnableWindow(hwnd, FALSE);
      }
      return TRUE;
    }, reinterpret_cast<LPARAM>(this));
    SetTimer(window, 812, 10000, nullptr);
    RequestClosePhase("prepareToClose");
  }
  void RequestClosePhase(const char* method) {
    const auto generation = ++closeGeneration;
    const auto life = alive;
    lifecycle->InvokeMethod(
        method, nullptr,
        std::make_unique<MethodResultFunctions<Value>>(
            [life, generation](const Value *value) {
              auto *self = life->load();
              if (!self || !self->closing ||
                  self->closeGeneration != generation)
                return;
              KillTimer(self->window, 812);
              if (!value || !std::get_if<bool>(value) || !std::get<bool>(*value)) {
                self->CloseFailed();
                return;
              }
              if (!self->drainingSync) {
                // The save succeeded. Outstanding network operations can take
                // longer than the save deadline and cannot be rolled back.
                self->drainingSync = true;
                SetWindowTextW(self->window, L"冬冉Note · 正在退出");
                self->RequestClosePhase("closeSync");
                return;
              }
              self->allowClose = true;
              PostMessage(self->window, WM_CLOSE, 0, 0);
            },
            [life, generation](const std::string &, const std::string &,
                               const Value *) {
              if (auto *self = life->load();
                  self && self->closeGeneration == generation)
                self->CloseFailed();
            },
            [life, generation] {
              if (auto *self = life->load();
                  self && self->closeGeneration == generation)
                self->CloseFailed();
            }));
  }
  void CloseFailed(bool timedOut = false) {
    ++closeGeneration;
    KillTimer(window, 812);
    const auto* message = drainingSync
        ? L"笔记已保存。文件发送服务未能关闭，请重试退出。"
        : timedOut ? L"保存仍在进行，请稍后重试退出。"
                   : L"保存未完成。请检查打开的笔记，保存后再退出。";
    SetWindowTextW(window, previousTitle.c_str());
    drainingSync = false;
    for (const HWND hwnd : closingWindows) {
      if (IsWindow(hwnd)) EnableWindow(hwnd, TRUE);
    }
    closingWindows.clear();
    MessageBoxW(window, message, L"冬冉Note", MB_OK | MB_ICONWARNING);
    closing = false;
  }
};
DesktopBridge::DesktopBridge(flutter::BinaryMessenger *messenger, HWND window,
                             HWND view, int64_t view_id)
    : impl_(std::make_unique<Impl>(messenger, window, view, view_id)) {}
DesktopBridge::~DesktopBridge() = default;
bool DesktopBridge::CanClose() const {
  return impl_->activeDrag.empty() && !impl_->providerDepth && !impl_->receiving;
}

// Only document bytes and a basename cross this untrusted message boundary.
// No path, command, account or SDK operation can be invoked by the sender.
void DesktopBridge::ForwardLaunchFiles(HWND window) {
  try {
    ReadLaunchFiles([window](notes::Item item) {
      const auto name = notes::Utf8(item.name);
      notes::Bytes payload(name.begin(), name.end());
      payload.push_back(0);
      payload.insert(payload.end(), item.bytes.begin(), item.bytes.end());
      COPYDATASTRUCT data{kLaunchFile, static_cast<DWORD>(payload.size()), payload.data()};
      DWORD_PTR accepted = 0;
      if (!SendMessageTimeoutW(window, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                               SMTO_ABORTIFHUNG, 5000, &accepted) || !accepted)
        throw std::runtime_error("传入文件失败");
    });
  } catch (const std::exception&) {
    MessageBoxW(nullptr, L"无法将文件传入已打开的笔记库。", L"冬冉Note", MB_OK | MB_ICONWARNING);
  }
}
std::optional<LRESULT> DesktopBridge::Handle(UINT message, WPARAM wparam,
                                             LPARAM lparam) {
  if (message == WM_COPYDATA && lparam && impl_->files) {
    const auto& data = *reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data.dwData != kLaunchFile) return std::nullopt;
    if (impl_->closing || impl_->pending.size() >= 32 || !data.lpData ||
        data.cbData < 3 || data.cbData > kLaunchLimit + 1024) return FALSE;
    const auto first = static_cast<const char*>(data.lpData);
    const auto end = first + data.cbData;
    const auto sep = static_cast<const char*>(memchr(first, 0, (std::min<DWORD>)(data.cbData, 1024)));
    if (!sep || sep == first || sep + 1 == end) return FALSE;
    try {
      notes::Item item;
      item.name = notes::Wide(std::string(first, sep));
      if (item.name.find_first_of(L"/\\:") != std::wstring::npos ||
          !notes::SupportedFile(item.name, true, true)) return FALSE;
      size_t bytes = end - sep - 1;
      for (const auto& pending : impl_->pending) bytes += pending.bytes.size();
      if (bytes > kLaunchLimit) return FALSE;
      item.bytes.assign(sep + 1, end);
      impl_->pending.push_back(std::move(item));
      impl_->files->InvokeMethod("incomingFiles", nullptr);
      return TRUE;
    } catch (const std::exception&) {
      return FALSE;
    }
  }
  if (message == kAction) {
    impl_->alive->drain();
    return 0;
  }
  if (message == WM_CLOSE && impl_->lifecycle && !impl_->allowClose) {
    impl_->Close();
    return 0;
  }
  if (message == WM_TIMER && wparam == 812) {
    if (impl_->closing && !impl_->drainingSync)
      impl_->CloseFailed(true);
    return 0;
  }
  return std::nullopt;
}

// Include the actual production translation unit so this exercises its anonymous
// namespace Target, not a second implementation of IDropTarget.
#ifndef NOTES_BRIDGE_SOURCE
#define NOTES_CURRENT_BRIDGE
#define NOTES_BRIDGE_SOURCE "../../windows/runner/desktop_bridge.cpp"
#endif
#include NOTES_BRIDGE_SOURCE
#include <iostream>
#include <stdexcept>
#include <type_traits>

namespace {
void Check(bool value, const char* message) {
  if (!value) throw std::runtime_error(message);
}
#ifdef NOTES_CURRENT_BRIDGE
bool pumpReply=false;
LRESULT CALLBACK PumpWindow(HWND w,UINT m,WPARAM a,LPARAM b) {
  if(m==WM_NULL){pumpReply=true;return 0;}
  return DefWindowProcW(w,m,a,b);
}
void CheckPump() {
  WNDCLASSW cls{};cls.lpfnWndProc=PumpWindow;cls.hInstance=GetModuleHandleW(nullptr);cls.lpszClassName=L"FlutterTaskRunnerWindow";
  Check(RegisterClassW(&cls)!=0,"private pump class");
  const auto w=CreateWindowExW(0,cls.lpszClassName,L"pump",0,0,0,10,10,HWND_MESSAGE,nullptr,cls.hInstance,nullptr);
  Check(w!=nullptr,"private pump window");
  Check(PostThreadMessageW(GetCurrentThreadId(),WM_LBUTTONUP,0,0)!=FALSE,"private thread release");
  Check(PostThreadMessageW(GetCurrentThreadId(),WM_KEYUP,VK_ESCAPE,0)!=FALSE,"private thread key");
  Check(PostThreadMessageW(GetCurrentThreadId(),WM_NULL,0,0)!=FALSE,"thread platform wake");
  Check(PostMessageW(w,WM_NULL,0,0)!=FALSE,"platform reply wake");
  Check(PumpUntil([]{return pumpReply;},50),"platform reply still runs");
  MSG msg{};
  Check(!PeekMessageW(&msg,reinterpret_cast<HWND>(-1),WM_NULL,WM_CREATE,PM_REMOVE),"thread wake dispatched without HWND lookup");
  Check(PeekMessageW(&msg,reinterpret_cast<HWND>(-1),WM_LBUTTONUP,WM_LBUTTONUP,PM_REMOVE)!=FALSE,"OLE release must remain queued");
  Check(PeekMessageW(&msg,reinterpret_cast<HWND>(-1),WM_KEYUP,WM_KEYUP,PM_REMOVE)!=FALSE,"OLE escape must remain queued");
  Check(!PumpUntil([]{return false;},5),"bounded timeout with no reply");
  PostQuitMessage(37);
  Check(!PumpUntil([]{return false;},50),"quit interrupts wait");
  Check(PeekMessageW(&msg,nullptr,WM_QUIT,WM_QUIT,PM_REMOVE) && msg.wParam==37,"quit preserved for outer loop");
  DestroyWindow(w);
  std::cout<<"Nested reply pump preserves queued OLE mouse/key input and quit\n";
}
#endif
class PrivateDesktop {
public:
  PrivateDesktop() {
    const auto station = CreateWindowStationW(nullptr, 0, WINSTA_ALL_ACCESS, nullptr);
    Check(station && SetProcessWindowStation(station), "private station required");
    const auto desktop = CreateDesktopW(L"NoteDragTargetFixture", nullptr, nullptr, 0, GENERIC_ALL, nullptr);
    Check(desktop && SetThreadDesktop(desktop), "private desktop required");
  }
};
template<class T, class = void> struct HasLeave : std::false_type {};
template<class T> struct HasLeave<T, std::void_t<decltype(std::declval<T>().leave)>> : std::true_type {};
template<class T> void SetLeave(T* target, std::function<void()> clear) {
  if constexpr (HasLeave<T>::value) target->leave = std::move(clear);
}
void Run(const std::filesystem::path& file, bool localMove, bool cancel) {
  int exports=0, hovers=0, leaves=0, commits=0, receives=0;
  bool hovered=false;
  ComPtr<IDataObject> data;
  data.Attach(notes::DragData(L"", [&] { ++exports; return file.wstring(); }));
  Check(data != nullptr, "production DragData");
  ComPtr<IUnknown> identity;
  Check(SUCCEEDED(data.As(&identity)), "data identity");
  ComPtr<Target> target;
  target.Attach(new Target());
  target->local = [&] { return localMove; };
  target->accept = [&](IDataObject* incoming, POINTL, bool commit) {
    Check(incoming != nullptr, "callback data exists");
    ComPtr<IUnknown> current;
    Check(SUCCEEDED(incoming->QueryInterface(IID_PPV_ARGS(&current))), "callback identity");
    Check(current.Get()==identity.Get(), "same IDataObject across reentry");
    Check(notes::HasFormat(incoming, CF_HDROP), "file metadata available");
    if (commit) ++commits;
    else { ++hovers; hovered=true; }
    return true;
  };
  SetLeave(target.Get(), [&] { ++leaves; hovered=false; });
  target->drop = [&](IDataObject* incoming, POINTL) {
    ++receives;
    for (int read=0; read<2; ++read) {
      const auto items=notes::ReadDrop(incoming,true,false);
      Check(items.size()==1 && items[0].bytes.size()==15, "original synthetic bytes");
    }
  };
  DWORD effect=DROPEFFECT_COPY|DROPEFFECT_MOVE;
  const POINTL point{5,5};
  Check(SUCCEEDED(target->DragEnter(data.Get(),MK_LBUTTON,point,&effect)), "enter");
  Check(SUCCEEDED(target->DragOver(MK_LBUTTON,point,&effect)), "over");
  Check(exports==0, "hover must not serialize");
  Check(SUCCEEDED(target->DragLeave()), "leave");
  Check(leaves==(HasLeave<Target>::value ? 1:0), "version-specific leave notification");
  Check(hovered==!HasLeave<Target>::value, "leave clears hover only with callback");
  Check(SUCCEEDED(target->DragEnter(data.Get(),MK_LBUTTON,point,&effect)), "same data reenter");
  Check(exports==0, "reentry must not serialize");
  if (cancel) {
    ComPtr<IDropSource> source;
    source.Attach(notes::DragSource());
    Check(source->QueryContinueDrag(TRUE,MK_LBUTTON)==DRAGDROP_S_CANCEL, "real drop source escape cancel");
    Check(SUCCEEDED(target->DragLeave()), "cancel leave");
    Check(commits==0 && receives==0 && exports==0, "cancel never commits or exports");
  } else {
    Check(SUCCEEDED(target->Drop(data.Get(),0,point,&effect)), "drop");
    Check(effect==static_cast<DWORD>(localMove ? DROPEFFECT_MOVE:DROPEFFECT_COPY), "local move versus external copy");
    Check(commits==1 && receives==(localMove ? 0:1), "one admission and local drop never reimports");
    Check(exports==(localMove ? 0:1), "external repeated reads export once; local never exports");
  }
  std::cout << "local=" << localMove << " cancel=" << cancel
    << " sameIdentity=1 hovers=" << hovers << " leaveCallbacks=" << leaves
    << " commits=" << commits << " receives=" << receives << " exports=" << exports << '\n';
}
}
int wmain(int argc,wchar_t** argv) {
  try {
    Check(argc==2,"isolated fixture path required");
    PrivateDesktop isolated;
    Check(SUCCEEDED(OleInitialize(nullptr)),"OLE init");
#ifdef NOTES_CURRENT_BRIDGE
    CheckPump();
    const Map offer{{Value("mouse"),Value(true)}, {Value("gripX"),Value(10.0)},
      {Value("gripY"),Value(10.0)}, {Value("dragSlop"),Value(12.0)},
      {Value("holdMs"),Value(0.0)}};
    Check(!MouseDragReady(offer,{22,10},1,0,true),"exact slop does not start");
    Check(MouseDragReady(offer,{23,10},1,0,true),"mouse move starts beyond original slop");
    Check(!MouseDragReady(offer,{23,10},1,0,false),"released real button never starts");
    Check(!MouseDragReady(offer,{44,20},2,0,true),"DPI preserves exact logical slop");
    Check(MouseDragReady(offer,{46,20},2,0,true),"DPI scaled motion starts");
    auto held=offer;
    held[Value("holdMs")]=Value(2000.0);
    Check(!MouseDragReady(held,{23,10},1,1999,true),"preserve stationary hold requirement");
    Check(MouseDragReady(held,{23,10},1,2000,true),"hold deadline remains usable");
    held[Value("mouse")]=Value(false);
    Check(!MouseDragReady(held,{23,10},1,3000,true),"touch retains existing platform route");
    {
      ViewMouseDrag hook;
      const auto window=CreateWindowExW(0,L"STATIC",L"private-view",0,0,0,40,40,
                                         nullptr,nullptr,GetModuleHandleW(nullptr),nullptr);
      Check(window!=nullptr,"private owned view");
      bool input=false;
      Check(!hook.Attach(nullptr,[](POINT){return false;}),"failed optional hook does not throw");
      Check(hook.Attach(window,[&](POINT){input=true;return false;}),"owned view hook attaches");
      Check(DestroyWindow(window)!=FALSE,"view destruction unhooks without input");
      Check(!input,"private fixture receives no mouse input");
    }
    {
      ViewMouseDrag hook;
      Check(!hook.Attach(nullptr,[](POINT)->bool {throw std::runtime_error("callback failure");}),"invalid window remains optional");
      Check(!hook.Move({0,0}),"callback exception cannot escape Win32 boundary");
      const auto window=CreateWindowExW(0,L"STATIC",L"unwind-view",0,0,0,40,40,
                                         nullptr,nullptr,GetModuleHandleW(nullptr),nullptr);
      Check(window!=nullptr,"private unwind view");
      try {
        ViewMouseDrag partiallyConstructed;
        Check(partiallyConstructed.Attach(window,[](POINT){return false;}),"hook before constructor failure");
        throw std::runtime_error("subsequent construction failure");
      } catch (const std::runtime_error&) {}
      Check(DestroyWindow(window)!=FALSE,"unwind removed hook before owner destruction");
    }
    std::cout << "Original mouse slop/hold/button/DPI guards and view hook teardown passed\n";
#endif
    const std::filesystem::path root(argv[1]);
    std::filesystem::create_directories(root);
    const auto file=root/L"synthetic.dlnote";
    { std::ofstream out(file,std::ios::binary); out << "private-fixture"; }
    Run(file,true,false); Run(file,true,true);
    Run(file,false,false); Run(file,false,true);
    std::cout << "Actual Target and DragData lifecycle passed; leaveHook=" << HasLeave<Target>::value << '\n';
    OleUninitialize();
  } catch(const std::exception& error) { std::cerr<<error.what()<<'\n'; return 1; }
  return 0;
}

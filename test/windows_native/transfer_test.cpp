#include "../../windows/runner/transfer_data.h"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <shlobj.h>
#include <stdexcept>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;
namespace {
void Check(bool result, const char *message) {
  if (!result)
    throw std::runtime_error(message);
}
void SetGlobal(IDataObject *object, CLIPFORMAT format,
               const notes::Bytes &bytes, LONG index = -1) {
  STGMEDIUM medium{};
  medium.tymed = TYMED_HGLOBAL;
  medium.hGlobal = GlobalAlloc(GMEM_MOVEABLE, bytes.size());
  Check(medium.hGlobal != nullptr, "fixture allocation");
  void *target = GlobalLock(medium.hGlobal);
  Check(target != nullptr, "fixture memory lock");
  memcpy(target, bytes.data(), bytes.size());
  GlobalUnlock(medium.hGlobal);
  FORMATETC request{format, nullptr, DVASPECT_CONTENT, index, TYMED_HGLOBAL};
  const auto result = object->SetData(&request, &medium, TRUE);
  if (FAILED(result))
    ReleaseStgMedium(&medium);
  Check(SUCCEEDED(result), "fixture virtual file format");
}
// A Windows clipboard belongs to its window station. Never run clipboard
// assertions against the interactive user's station, even if setup fails.
class PrivateClipboard {
public:
  PrivateClipboard() {
    originalStation_ = GetProcessWindowStation();
    originalDesktop_ = GetThreadDesktop(GetCurrentThreadId());
    station_ = CreateWindowStationW(nullptr, 0, WINSTA_ALL_ACCESS, nullptr);
    if (!station_ || !SetProcessWindowStation(station_))
      throw std::runtime_error("cannot create isolated clipboard station");
    desktop_ = CreateDesktopW(L"NoteClipboardFixture", nullptr, nullptr, 0,
                              GENERIC_ALL, nullptr);
    if (!desktop_ || !SetThreadDesktop(desktop_))
      throw std::runtime_error("cannot create isolated clipboard desktop");
  }
  ~PrivateClipboard() {
    SetThreadDesktop(originalDesktop_);
    SetProcessWindowStation(originalStation_);
    if (desktop_)
      CloseDesktop(desktop_);
    if (station_)
      CloseWindowStation(station_);
  }
  PrivateClipboard(const PrivateClipboard &) = delete;
  PrivateClipboard &operator=(const PrivateClipboard &) = delete;

private:
  HWINSTA originalStation_ = nullptr, station_ = nullptr;
  HDESK originalDesktop_ = nullptr, desktop_ = nullptr;
};
} // namespace
int wmain(int argc, wchar_t **argv) {
  if (argc != 2)
    return 2;
  PrivateClipboard isolated;
  const auto initialized = OleInitialize(nullptr);
  if (FAILED(initialized))
    return 3;
  try {
    const std::filesystem::path root(argv[1]);
    std::filesystem::create_directories(root);
    const auto file = root / L"真实拖出.dlnote";
    {
      std::ofstream output(file, std::ios::binary);
      output << "private-fixture";
    }
    Check(notes::SupportedFile(file.wstring(), true, false), "note admission");
    Check(!notes::SupportedFile(file.wstring(), false, true),
          "editor rejects incoming note");
    Check(notes::SupportedFile(L"paper.PDF", false, true),
          "PDF case-insensitive");
    Check(!notes::SupportedFile(L"file.exe", true, true),
          "unsupported extension");
    int resolutions = 0;
    ComPtr<IDataObject> data;
    data.Attach(notes::DragData(L"原生文字", [&] {
      resolutions++;
      return file.wstring();
    }));
    Check(data != nullptr, "drag data creation");
    Check(notes::HasFormat(data.Get(), CF_HDROP), "file offered");
    ComPtr<IEnumFORMATETC> formats;
    Check(SUCCEEDED(data->EnumFormatEtc(DATADIR_GET, &formats)),
          "format enumeration");
    Check(resolutions == 0, "metadata must not export a notebook");
    auto received = notes::ReadDrop(data.Get(), true, true);
    Check(received.size() == 1 && received[0].document &&
              received[0].bytes.size() == 15,
          "actual file bytes");
    notes::ReadDrop(data.Get(), true, true);
    Check(resolutions == 1, "file resolution shared across reads");
    Check(std::filesystem::exists(file), "original retained");
    ComPtr<IDataObject> text;
    text.Attach(notes::DragData(L"冬冉Note\n纯文字", {}));
    const auto plain = notes::ReadDrop(text.Get(), true, true);
    Check(plain.size() == 1 && plain[0].text == L"冬冉Note\n纯文字",
          "unicode text roundtrip");
    Check(!notes::HasFormat(text.Get(), CF_HDROP), "text is not a fake file");
    // Shell virtual files (e.g. an attachment dragged from another app) must
    // use the same text decoder as real files, not become image objects.
    ComPtr<IDataObject> virtualText;
    Check(SUCCEEDED(SHCreateDataObject(nullptr, 0, nullptr, nullptr,
                                       IID_PPV_ARGS(&virtualText))),
          "virtual text data object");
    FILEGROUPDESCRIPTORW descriptor{};
    descriptor.cItems = 1;
    wcscpy_s(descriptor.fgd[0].cFileName, L"附件.txt");
    notes::Bytes descriptorBytes(sizeof(descriptor));
    memcpy(descriptorBytes.data(), &descriptor, sizeof(descriptor));
    SetGlobal(virtualText.Get(),
              static_cast<CLIPFORMAT>(
                  RegisterClipboardFormatW(CFSTR_FILEDESCRIPTORW)),
              descriptorBytes);
    const notes::Bytes utf16{0xff, 0xfe, 0xac, 0x51, 0x89, 0x51};
    SetGlobal(
        virtualText.Get(),
        static_cast<CLIPFORMAT>(RegisterClipboardFormatW(CFSTR_FILECONTENTS)),
        utf16, 0);
    auto attachment = notes::ReadDrop(virtualText.Get(), false, true);
    Check(attachment.size() == 1 && attachment[0].text == L"冬冉" &&
              attachment[0].bytes.empty(),
          "virtual UTF-16 text");
    ComPtr<IDataObject> broken;
    broken.Attach(notes::DragData(L"", []() -> std::wstring {
      throw std::runtime_error("export fixture failed");
    }));
    FORMATETC request{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM failure{};
    Check(broken->GetData(&request, &failure) == STG_E_READFAULT,
          "export exception does not escape COM boundary");
    BITMAPV5HEADER header{};
    header.bV5Size = sizeof(header);
    header.bV5Width = 2;
    header.bV5Height = -1;
    header.bV5Planes = 1;
    header.bV5BitCount = 32;
    header.bV5Compression = BI_BITFIELDS;
    header.bV5RedMask = 0xff0000;
    header.bV5GreenMask = 0xff00;
    header.bV5BlueMask = 0xff;
    header.bV5AlphaMask = 0xff000000;
    header.bV5CSType = LCS_sRGB;
    header.bV5SizeImage = 8;
    notes::Bytes dib(sizeof(header) + 8);
    memcpy(dib.data(), &header, sizeof(header));
    const BYTE pixels[8] = {0, 0, 255, 255, 255, 0, 0, 128};
    memcpy(dib.data() + sizeof(header), pixels, sizeof(pixels));
    const auto png = notes::DibToPng(dib);
    Check(png.size() > 8 && png[1] == 'P' && png[2] == 'N', "DIB to PNG");
    const auto decoded = notes::PngToDib(png);
    Check(decoded.size() == dib.size(), "PNG to DIB size");
    Check(memcmp(decoded.data() + sizeof(header), pixels, 8) == 0,
          "color and alpha retained");
    const auto bitmap = notes::PreviewBitmap(png, 2, 1);
    Check(bitmap != nullptr, "alpha drag preview");
    DeleteObject(bitmap);
    const auto owner = CreateWindowExW(0, L"STATIC", L"Clipboard fixture", 0, 0,
                                       0, 0, 0, HWND_MESSAGE, nullptr,
                                       GetModuleHandleW(nullptr), nullptr);
    Check(owner != nullptr, "private clipboard owner window");
    DWORD published = 0;
    Check(notes::WriteClipboard(owner, {}, L"纯文字\n第二行", "copy-one",
                                &published),
          "write Unicode clipboard");
    Check(published == GetClipboardSequenceNumber(), "exact write revision");
    const auto copiedText = notes::ReadClipboard();
    Check(copiedText.size() == 1 && copiedText[0].text == L"纯文字\n第二行",
          "system clipboard Unicode readback");
    Check(OpenClipboard(owner) != FALSE, "read owner token lock");
    Check(notes::ClipboardOwner() == "copy-one", "clipboard ownership marker");
    CloseClipboard();
    Check(notes::WriteClipboard(owner, png, L"", "copy-two", &published),
          "write transparent PNG clipboard");
    const auto copiedImage = notes::ReadClipboard();
    Check(copiedImage.size() == 1 && copiedImage[0].bytes == png,
          "system clipboard original PNG readback");
    Check(IsClipboardFormatAvailable(CF_DIBV5) != FALSE,
          "system image interoperable DIB format");
    const DWORD imageRevision = published;
    Check(notes::WriteClipboard(owner, {}, L"其他应用", "", &published),
          "subsequent clipboard replacement");
    Check(imageRevision != published, "external replacement has new revision");
    Check(OpenClipboard(owner) != FALSE, "replacement token lock");
    Check(notes::ClipboardOwner().empty(), "old owner marker not reused");
    CloseClipboard();
    Check(!notes::WriteClipboard(owner, {0, 1, 2}, L"", "invalid"),
          "invalid PNG rejected before emptying clipboard");
    Check(notes::ReadClipboard()[0].text == L"其他应用",
          "failed write preserves clipboard content");
    DestroyWindow(owner);
    Check(notes::DibToPng(notes::Bytes{0, 1, 2}).empty(),
          "invalid bitmap rejected");
    const auto large = root / L"large.pdf";
    {
      std::ofstream output(large, std::ios::binary);
      output.seekp(129 * 1024 * 1024);
      output.put(0);
    }
    bool rejected = false;
    try {
      notes::ReadFileItem(large.wstring(), false, true);
    } catch (const std::exception &) {
      rejected = true;
    }
    Check(rejected, "oversized input rejected before loading");
    std::filesystem::remove(large);
    std::cout << "native OLE metadata, lazy file export, unicode, image alpha "
                 "and input limits passed\n";
    std::cout
        << "private window-station clipboard: Unicode, PNG, DIB, ownership, "
           "revision and failed-write preservation passed\n";
  } catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    OleUninitialize();
    return 1;
  }
  OleUninitialize();
  return 0;
}

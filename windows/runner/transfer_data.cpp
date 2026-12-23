#include "transfer_data.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <shlobj.h>
#include <shlwapi.h>
#include <stdexcept>
#include <wincodec.h>
#include <wrl/client.h>

namespace notes {
using Microsoft::WRL::ComPtr;
namespace {
constexpr size_t kDocumentLimit = 128 * 1024 * 1024;
constexpr size_t kImageLimit = 32 * 1024 * 1024;
UINT PngFormat() { return RegisterClipboardFormatW(L"PNG"); }
UINT OwnerFormat() {
  return RegisterClipboardFormatW(L"DongRanNote.SelectionOwner");
}
FORMATETC Format(CLIPFORMAT id, DWORD medium = TYMED_HGLOBAL, LONG index = -1) {
  return {id, nullptr, DVASPECT_CONTENT, index, medium};
}
struct Medium {
  STGMEDIUM value{};
  ~Medium() {
    if (value.tymed)
      ReleaseStgMedium(&value);
  }
};
Bytes GlobalBytes(HGLOBAL value, size_t limit) {
  const auto size = GlobalSize(value);
  if (size > limit)
    throw std::runtime_error("传入内容超过大小限制");
  const auto *data = static_cast<const uint8_t *>(GlobalLock(value));
  if (!data)
    return {};
  Bytes bytes(data, data + size);
  GlobalUnlock(value);
  return bytes;
}
HGLOBAL GlobalCopy(const void *bytes, size_t size) {
  HGLOBAL value =
      GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, std::max(size, size_t{1}));
  if (!value)
    return nullptr;
  auto *target = GlobalLock(value);
  if (!target) {
    GlobalFree(value);
    return nullptr;
  }
  if (size)
    memcpy(target, bytes, size);
  GlobalUnlock(value);
  return value;
}
bool Put(UINT format, const void *bytes, size_t size) {
  auto value = GlobalCopy(bytes, size);
  if (!value)
    return false;
  if (SetClipboardData(format, value))
    return true;
  GlobalFree(value);
  return false;
}
ComPtr<IWICBitmapSource> Decode(const Bytes &bytes) {
  if (bytes.empty() || bytes.size() > kDocumentLimit)
    return {};
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE *>(bytes.data()),
                                          static_cast<DWORD>(bytes.size()))) ||
      FAILED(factory->CreateDecoderFromStream(
          stream.Get(), nullptr, WICDecodeMetadataCacheOnLoad, &decoder)) ||
      FAILED(decoder->GetFrame(0, &frame)))
    return {};
  UINT width = 0, height = 0;
  if (FAILED(frame->GetSize(&width, &height)) || !width || !height ||
      uint64_t{width} * height > 64 * 1024 * 1024)
    return {};
  // Materialize pixels so the returned bitmap does not borrow the input bytes.
  ComPtr<IWICBitmap> bitmap;
  if (FAILED(factory->CreateBitmapFromSource(frame.Get(), WICBitmapCacheOnLoad,
                                             &bitmap)))
    return {};
  ComPtr<IWICBitmapSource> result;
  bitmap.As(&result);
  return result;
}
Bytes EncodePng(IWICBitmapSource *source) {
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  if (!source ||
      FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(
          factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, nullptr)) ||
      FAILED(frame->Initialize(nullptr)) ||
      FAILED(frame->WriteSource(source, nullptr)) || FAILED(frame->Commit()) ||
      FAILED(encoder->Commit()))
    return {};
  STATSTG stat{};
  HGLOBAL global = nullptr;
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) ||
      stat.cbSize.QuadPart > kImageLimit ||
      FAILED(GetHGlobalFromStream(stream.Get(), &global)))
    return {};
  auto result = GlobalBytes(global, kImageLimit);
  result.resize(static_cast<size_t>(stat.cbSize.QuadPart));
  return result;
}
Bytes ReadMedium(IDataObject *data, CLIPFORMAT format, size_t limit,
                 LONG index = -1) {
  Medium medium;
  auto request = Format(format, TYMED_HGLOBAL | TYMED_ISTREAM, index);
  if (FAILED(data->GetData(&request, &medium.value)))
    return {};
  if (medium.value.tymed == TYMED_HGLOBAL)
    return GlobalBytes(medium.value.hGlobal, limit);
  if (medium.value.tymed != TYMED_ISTREAM)
    return {};
  Bytes result;
  BYTE buffer[65536];
  for (;;) {
    ULONG count = 0;
    const auto status = medium.value.pstm->Read(buffer, sizeof(buffer), &count);
    if (FAILED(status))
      throw std::runtime_error("无法读取拖入内容");
    if (result.size() + count > limit)
      throw std::runtime_error("拖入内容超过大小限制");
    result.insert(result.end(), buffer, buffer + count);
    if (!count || status == S_FALSE)
      break;
  }
  return result;
}
std::wstring Extension(const std::wstring &name) {
  auto extension = std::filesystem::path(name).extension().wstring();
  std::transform(extension.begin(), extension.end(), extension.begin(),
                 towlower);
  return extension;
}
bool IsDocument(const std::wstring &name) {
  auto ext = Extension(name);
  return ext == L".dlnote" || ext == L".dlbackup" || ext == L".pdf" ||
         ext == L".md" || ext == L".markdown";
}
void DecodeText(Item &item) {
  const auto &bytes = item.bytes;
  if (bytes.size() >= 2 && ((bytes[0] == 0xff && bytes[1] == 0xfe) ||
                            (bytes[0] == 0xfe && bytes[1] == 0xff))) {
    if (bytes.size() % 2)
      throw std::runtime_error("文字文件编码不完整");
    const bool littleEndian = bytes[0] == 0xff;
    for (size_t i = 2; i < bytes.size(); i += 2) {
      const auto code = littleEndian ? bytes[i] | (bytes[i + 1] << 8)
                                     : (bytes[i] << 8) | bytes[i + 1];
      item.text.push_back(static_cast<wchar_t>(code));
    }
  } else {
    auto text = std::string(bytes.begin(), bytes.end());
    if (text.substr(0, 3) == "\xef\xbb\xbf")
      text.erase(0, 3);
    item.text = Wide(text);
  }
  item.bytes.clear();
  if (item.text.size() > 100000)
    throw std::runtime_error("文字最多 100000 字");
}
} // namespace

std::wstring Wide(const std::string &value) {
  const int count =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                          static_cast<int>(value.size()), nullptr, 0);
  std::wstring result(count, 0);
  if (count)
    MultiByteToWideChar(CP_UTF8, 0, value.data(),
                        static_cast<int>(value.size()), result.data(), count);
  return result;
}
std::string Utf8(const std::wstring &value) {
  const int count = WideCharToMultiByte(CP_UTF8, 0, value.data(),
                                        static_cast<int>(value.size()), nullptr,
                                        0, nullptr, nullptr);
  std::string result(count, 0);
  if (count)
    WideCharToMultiByte(CP_UTF8, 0, value.data(),
                        static_cast<int>(value.size()), result.data(), count,
                        nullptr, nullptr);
  return result;
}
bool SupportedFile(const std::wstring &name, bool documents, bool pdf) {
  auto ext = Extension(name);
  return ext == L".png" || ext == L".jpg" || ext == L".jpeg" ||
         ext == L".webp" || ext == L".bmp" || ext == L".txt" ||
         (pdf && (ext == L".pdf" || ext == L".md" || ext == L".markdown")) ||
         (documents && IsDocument(name));
}
Item ReadFileItem(const std::wstring &path, bool documents, bool pdf) {
  if (!SupportedFile(path, documents, pdf))
    return {};
  std::error_code error;
  if (!std::filesystem::is_regular_file(path, error))
    return {};
  const auto size = std::filesystem::file_size(path, error);
  if (error || size > (IsDocument(path) ? kDocumentLimit : kImageLimit))
    throw std::runtime_error("拖入文件超过大小限制");
  std::ifstream input(std::filesystem::path(path), std::ios::binary);
  Item item;
  item.name = std::filesystem::path(path).filename().wstring();
  item.document = IsDocument(path);
  item.bytes.resize(static_cast<size_t>(size));
  if (!input.read(reinterpret_cast<char *>(item.bytes.data()),
                  static_cast<std::streamsize>(size)))
    throw std::runtime_error("无法读取拖入文件");
  if (Extension(path) == L".txt") {
    DecodeText(item);
  }
  return item;
}
Bytes DibToPng(const Bytes &dib) {
  if (dib.size() < sizeof(BITMAPINFOHEADER))
    return {};
  BITMAPINFOHEADER header{};
  memcpy(&header, dib.data(), sizeof(header));
  if (header.biSize < sizeof(header) || header.biSize > dib.size())
    return {};
  size_t offset = header.biSize;
  if (header.biSize == sizeof(header) && header.biCompression == BI_BITFIELDS)
    offset += 12;
  const auto colors =
      header.biClrUsed ? header.biClrUsed
                       : (header.biBitCount <= 8 ? 1u << header.biBitCount : 0);
  offset += size_t{colors} * sizeof(RGBQUAD);
  if (offset > dib.size())
    return {};
  BITMAPFILEHEADER file{};
  file.bfType = 0x4d42;
  file.bfSize = static_cast<DWORD>(sizeof(file) + dib.size());
  file.bfOffBits = static_cast<DWORD>(sizeof(file) + offset);
  Bytes bmp(sizeof(file) + dib.size());
  memcpy(bmp.data(), &file, sizeof(file));
  memcpy(bmp.data() + sizeof(file), dib.data(), dib.size());
  auto source = Decode(bmp);
  return EncodePng(source.Get());
}
Bytes PngToDib(const Bytes &png) {
  auto source = Decode(png);
  if (!source)
    return {};
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICFormatConverter> converter;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateFormatConverter(&converter)) ||
      FAILED(converter->Initialize(source.Get(), GUID_WICPixelFormat32bppBGRA,
                                   WICBitmapDitherTypeNone, nullptr, 0,
                                   WICBitmapPaletteTypeCustom)))
    return {};
  UINT width = 0, height = 0;
  converter->GetSize(&width, &height);
  BITMAPV5HEADER header{};
  header.bV5Size = sizeof(header);
  header.bV5Width = width;
  header.bV5Height = -static_cast<LONG>(height);
  header.bV5Planes = 1;
  header.bV5BitCount = 32;
  header.bV5Compression = BI_BITFIELDS;
  header.bV5RedMask = 0xff0000;
  header.bV5GreenMask = 0xff00;
  header.bV5BlueMask = 0xff;
  header.bV5AlphaMask = 0xff000000;
  header.bV5CSType = LCS_sRGB;
  header.bV5SizeImage = width * height * 4;
  Bytes result(sizeof(header) + header.bV5SizeImage);
  memcpy(result.data(), &header, sizeof(header));
  if (FAILED(converter->CopyPixels(nullptr, width * 4, header.bV5SizeImage,
                                   result.data() + sizeof(header))))
    return {};
  return result;
}
HBITMAP PreviewBitmap(const Bytes &png, int width, int height) {
  auto source = Decode(png);
  if (!source || width < 1 || height < 1 || width > 1024 || height > 1024)
    return nullptr;
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmapScaler> scaler;
  ComPtr<IWICFormatConverter> pixels;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateBitmapScaler(&scaler)) ||
      FAILED(scaler->Initialize(source.Get(), width, height,
                                WICBitmapInterpolationModeFant)) ||
      FAILED(factory->CreateFormatConverter(&pixels)) ||
      FAILED(pixels->Initialize(scaler.Get(), GUID_WICPixelFormat32bppPBGRA,
                                WICBitmapDitherTypeNone, nullptr, 0,
                                WICBitmapPaletteTypeCustom)))
    return nullptr;
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  void *bits = nullptr;
  HBITMAP bitmap =
      CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (bitmap &&
      FAILED(pixels->CopyPixels(nullptr, width * 4, width * height * 4,
                                static_cast<BYTE *>(bits)))) {
    DeleteObject(bitmap);
    return nullptr;
  }
  return bitmap;
}
bool HasFormat(IDataObject *data, CLIPFORMAT format, DWORD medium) {
  auto request = Format(format, medium);
  return data && data->QueryGetData(&request) == S_OK;
}
std::vector<Item> ReadDrop(IDataObject *data, bool documents, bool pdf) {
  std::vector<Item> items;
  size_t documentBytes = 0, imageBytes = 0;
  auto add = [&](Item item) {
    if (item.bytes.empty() && item.text.empty())
      return;
    if (items.size() == 8)
      throw std::runtime_error("每次最多拖入 8 项");
    (item.document ? documentBytes : imageBytes) += item.bytes.size();
    if (documentBytes > kDocumentLimit || imageBytes > kImageLimit)
      throw std::runtime_error("拖入内容合计超过大小限制");
    items.push_back(std::move(item));
  };
  if (HasFormat(data, CF_HDROP)) {
    auto request = Format(CF_HDROP);
    Medium medium;
    if (FAILED(data->GetData(&request, &medium.value)))
      return {};
    const auto drop = static_cast<HDROP>(medium.value.hGlobal);
    const auto count = DragQueryFileW(drop, 0xffffffff, nullptr, 0);
    for (UINT i = 0; i < count; i++) {
      std::wstring path(DragQueryFileW(drop, i, nullptr, 0) + 1, 0);
      DragQueryFileW(drop, i, path.data(), static_cast<UINT>(path.size()));
      path.pop_back();
      add(ReadFileItem(path, documents, pdf));
    }
    return items;
  }
  const auto descriptor =
      static_cast<CLIPFORMAT>(RegisterClipboardFormatW(CFSTR_FILEDESCRIPTORW));
  if (HasFormat(data, descriptor)) {
    auto bytes = ReadMedium(data, descriptor, 1024 * 1024);
    if (bytes.size() < sizeof(UINT))
      return {};
    const auto *group =
        reinterpret_cast<const FILEGROUPDESCRIPTORW *>(bytes.data());
    if (group->cItems > (bytes.size() - sizeof(UINT)) / sizeof(FILEDESCRIPTORW))
      return {};
    for (UINT i = 0; i < group->cItems; i++) {
      const auto &file = group->fgd[i];
      std::wstring name(file.cFileName, wcsnlen(file.cFileName, MAX_PATH));
      if (!SupportedFile(name, documents, pdf) ||
          (file.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))
        continue;
      Item item;
      item.name = std::filesystem::path(name).filename().wstring();
      item.document = IsDocument(name);
      item.bytes = ReadMedium(
          data,
          static_cast<CLIPFORMAT>(RegisterClipboardFormatW(CFSTR_FILECONTENTS)),
          item.document ? kDocumentLimit : kImageLimit, i);
      if (Extension(item.name) == L".txt")
        DecodeText(item);
      add(std::move(item));
    }
    return items;
  }
  const auto png = static_cast<CLIPFORMAT>(PngFormat());
  if (HasFormat(data, png))
    add({L"图片.png", L"", ReadMedium(data, png, kImageLimit), false});
  else if (HasFormat(data, CF_DIBV5) || HasFormat(data, CF_DIB)) {
    const auto kind = HasFormat(data, CF_DIBV5) ? CF_DIBV5 : CF_DIB;
    add({L"图片.png", L"",
         DibToPng(
             ReadMedium(data, static_cast<CLIPFORMAT>(kind), kDocumentLimit)),
         false});
  } else if (HasFormat(data, CF_UNICODETEXT)) {
    auto text = ReadMedium(data, CF_UNICODETEXT, 200002);
    if (text.size() % sizeof(wchar_t))
      return {};
    const auto *value = reinterpret_cast<const wchar_t *>(text.data());
    add({L"",
         std::wstring(value, wcsnlen(value, text.size() / sizeof(wchar_t))),
         {},
         false});
  }
  return items;
}
std::vector<Item> ReadClipboard() {
  ComPtr<IDataObject> data;
  if (FAILED(OleGetClipboard(&data)))
    throw std::runtime_error("系统剪贴板当前不可用，请重试");
  return ReadDrop(data.Get(), false, false);
}
std::string ClipboardOwner() {
  const auto handle = GetClipboardData(OwnerFormat());
  if (!handle)
    return {};
  auto bytes = GlobalBytes(handle, 129);
  const auto end = std::find(bytes.begin(), bytes.end(), uint8_t{0});
  return std::string(bytes.begin(), end);
}
bool WriteClipboard(HWND owner, const Bytes &png, const std::wstring &text,
                    const std::string &token, DWORD *revision) {
  if (revision)
    *revision = 0;
  if (token.size() > 128 || text.size() > 100000 || png.size() > kImageLimit)
    return false;
  const auto dib = png.empty() ? Bytes{} : PngToDib(png);
  if (!png.empty() && dib.empty())
    return false;
  if (!OpenClipboard(owner))
    return false;
  bool okay = EmptyClipboard() != FALSE;
  if (okay && !png.empty()) {
    okay = Put(PngFormat(), png.data(), png.size());
    if (okay)
      okay = Put(CF_DIBV5, dib.data(), dib.size());
  } else if (okay)
    okay =
        Put(CF_UNICODETEXT, text.c_str(), (text.size() + 1) * sizeof(wchar_t));
  if (okay)
    okay = Put(OwnerFormat(), token.c_str(), token.size() + 1);
  CloseClipboard();
  // Windows publishes the final sequence on CloseClipboard. Reopen read-only
  // and verify this exact writer before stamping it; another application may
  // have replaced the clipboard in between. Never adopt that writer's revision.
  if (okay && revision) {
    if (!OpenClipboard(owner))
      return false;
    const bool retained =
        GetClipboardOwner() == owner && ClipboardOwner() == token;
    if (retained)
      *revision = GetClipboardSequenceNumber();
    CloseClipboard();
    return retained;
  }
  return okay;
}

namespace {
class Source final : public IDropSource {
public:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
    if (!out)
      return E_POINTER;
    *out = nullptr;
    if (id != IID_IUnknown && id != IID_IDropSource)
      return E_NOINTERFACE;
    *out = static_cast<IDropSource *>(this);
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
  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL escape,
                                              DWORD keys) override {
    return escape                ? DRAGDROP_S_CANCEL
           : (keys & MK_LBUTTON) ? S_OK
                                 : DRAGDROP_S_DROP;
  }
  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

private:
  std::atomic<ULONG> refs_{1};
};
// The system Shell owns auxiliary formats (including alpha drag images). Only
// the application file is delayed; QueryGetData and local moves never export.
class Data final : public IDataObject {
public:
  Data(std::wstring text, std::function<std::wstring()> file,
       IDataObject *shell)
      : text_(std::move(text)), file_(std::move(file)), shell_(shell) {}
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
    if (!out)
      return E_POINTER;
    *out = nullptr;
    if (id != IID_IUnknown && id != IID_IDataObject)
      return E_NOINTERFACE;
    *out = static_cast<IDataObject *>(this);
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
  HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *f) override {
    if (!f)
      return E_POINTER;
    if (f->dwAspect != DVASPECT_CONTENT)
      return DV_E_DVASPECT;
    if ((f->cfFormat == CF_HDROP && file_) ||
        (f->cfFormat == CF_UNICODETEXT && !text_.empty()))
      return (f->tymed & TYMED_HGLOBAL) ? S_OK : DV_E_TYMED;
    return shell_->QueryGetData(f);
  }
  HRESULT STDMETHODCALLTYPE GetData(FORMATETC *f, STGMEDIUM *m) override {
    if (!f || !m)
      return E_POINTER;
    *m = {};
    if (f->cfFormat != CF_HDROP && f->cfFormat != CF_UNICODETEXT)
      return shell_->GetData(f, m);
    if (QueryGetData(f) != S_OK)
      return DV_E_FORMATETC;
    if (f->cfFormat == CF_UNICODETEXT)
      m->hGlobal =
          GlobalCopy(text_.c_str(), (text_.size() + 1) * sizeof(wchar_t));
    else {
      if (path_.empty()) {
        try {
          path_ = file_();
        } catch (const std::exception &) {
          return STG_E_READFAULT;
        }
      }
      if (path_.empty())
        return STG_E_READFAULT;
      Bytes buffer(sizeof(DROPFILES) + (path_.size() + 2) * sizeof(wchar_t));
      auto *drop = reinterpret_cast<DROPFILES *>(buffer.data());
      drop->pFiles = sizeof(DROPFILES);
      drop->fWide = TRUE;
      memcpy(buffer.data() + sizeof(DROPFILES), path_.c_str(),
             path_.size() * sizeof(wchar_t));
      m->hGlobal = GlobalCopy(buffer.data(), buffer.size());
    }
    if (!m->hGlobal)
      return E_OUTOFMEMORY;
    m->tymed = TYMED_HGLOBAL;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *, STGMEDIUM *) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *f,
                                                  FORMATETC *out) override {
    return shell_->GetCanonicalFormatEtc(f, out);
  }
  HRESULT STDMETHODCALLTYPE SetData(FORMATETC *f, STGMEDIUM *m,
                                    BOOL own) override {
    return shell_->SetData(f, m, own);
  }
  HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction,
                                          IEnumFORMATETC **out) override {
    if (direction != DATADIR_GET)
      return shell_->EnumFormatEtc(direction, out);
    std::vector<FORMATETC> values;
    if (file_)
      values.push_back(Format(CF_HDROP));
    if (!text_.empty())
      values.push_back(Format(CF_UNICODETEXT));
    ComPtr<IEnumFORMATETC> extra;
    if (SUCCEEDED(shell_->EnumFormatEtc(direction, &extra))) {
      FORMATETC entry{};
      while (extra->Next(1, &entry, nullptr) == S_OK) {
        values.push_back(entry);
      }
    }
    return SHCreateStdEnumFmtEtc(static_cast<UINT>(values.size()),
                                 values.data(), out);
  }
  HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *f, DWORD flags,
                                    IAdviseSink *sink,
                                    DWORD *connection) override {
    return shell_->DAdvise(f, flags, sink, connection);
  }
  HRESULT STDMETHODCALLTYPE DUnadvise(DWORD c) override {
    return shell_->DUnadvise(c);
  }
  HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **out) override {
    return shell_->EnumDAdvise(out);
  }

private:
  ~Data() { shell_->Release(); }
  std::atomic<ULONG> refs_{1};
  std::wstring text_, path_;
  std::function<std::wstring()> file_;
  IDataObject *shell_;
};
} // namespace
IDataObject *DragData(const std::wstring &text,
                      std::function<std::wstring()> file) {
  IDataObject *shell = nullptr;
  if (FAILED(SHCreateDataObject(nullptr, 0, nullptr, nullptr,
                                IID_PPV_ARGS(&shell))))
    return nullptr;
  DWORD copy = DROPEFFECT_COPY;
  STGMEDIUM medium{};
  medium.tymed = TYMED_HGLOBAL;
  medium.hGlobal = GlobalCopy(&copy, sizeof(copy));
  auto preferred = Format(static_cast<CLIPFORMAT>(
      RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT)));
  if (medium.hGlobal && FAILED(shell->SetData(&preferred, &medium, TRUE))) {
    ReleaseStgMedium(&medium);
  }
  return new Data(text, std::move(file), shell);
}
IDropSource *DragSource() { return new Source(); }
} // namespace notes

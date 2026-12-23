#pragma once
#include <functional>
#include <objidl.h>
#include <string>
#include <vector>
#include <windows.h>

namespace notes {
using Bytes = std::vector<uint8_t>;
struct Item {
  std::wstring name, text;
  Bytes bytes;
  bool document = false;
};
bool SupportedFile(const std::wstring &name, bool documents, bool pdf);
Item ReadFileItem(const std::wstring &path, bool documents, bool pdf);
Bytes DibToPng(const Bytes &dib);
Bytes PngToDib(const Bytes &png);
HBITMAP PreviewBitmap(const Bytes &png, int width, int height);
std::wstring Wide(const std::string &value);
std::string Utf8(const std::wstring &value);
bool HasFormat(IDataObject *data, CLIPFORMAT format,
               DWORD medium = TYMED_HGLOBAL);
std::vector<Item> ReadDrop(IDataObject *data, bool documents, bool pdf);
// The file resolver is lazy: local moves never serialize/export a notebook.
IDataObject *DragData(const std::wstring &text,
                      std::function<std::wstring()> file);
IDropSource *DragSource();
std::vector<Item> ReadClipboard();
bool WriteClipboard(HWND owner, const Bytes &png, const std::wstring &text,
                    const std::string &token, DWORD *revision = nullptr);
std::string ClipboardOwner();
} // namespace notes

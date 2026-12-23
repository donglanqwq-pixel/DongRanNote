#include "system_ocr.h"

#include <stdexcept>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

namespace notes {
namespace {
using winrt::Windows::Media::Ocr::OcrEngine;
}  // namespace

SystemOcrCapabilities QuerySystemOcr() {
  SystemOcrCapabilities result;
  for (const auto& language : OcrEngine::AvailableRecognizerLanguages()) {
    result.languages.push_back(winrt::to_string(language.LanguageTag()));
  }
  result.max_image_dimension = static_cast<int>(OcrEngine::MaxImageDimension());
  return result;
}

SystemOcrResult RecognizeSystemText(const std::vector<uint8_t>& encoded_image,
                                  const std::string& language) {
  if (encoded_image.empty() || encoded_image.size() > 16 * 1024 * 1024) {
    throw std::invalid_argument("识别图像为空或超过16 MiB");
  }
  using namespace winrt::Windows;
  const auto engine = language.empty()
      ? OcrEngine::TryCreateFromUserProfileLanguages()
      : OcrEngine::TryCreateFromLanguage(Globalization::Language(winrt::to_hstring(language)));
  if (!engine) {
    throw std::runtime_error("系统没有可用的识别语言");
  }
  Storage::Streams::InMemoryRandomAccessStream stream;
  Storage::Streams::DataWriter writer(stream);
  writer.WriteBytes(encoded_image);
  writer.StoreAsync().get();
  writer.DetachStream();
  stream.Seek(0);
  const auto decoder = Graphics::Imaging::BitmapDecoder::CreateAsync(stream).get();
  const auto limit = OcrEngine::MaxImageDimension();
  if (decoder.PixelWidth() > limit || decoder.PixelHeight() > limit) {
    throw std::invalid_argument("识别图像超过系统尺寸限制");
  }
  const auto bitmap = decoder.GetSoftwareBitmapAsync(
      Graphics::Imaging::BitmapPixelFormat::Bgra8,
      Graphics::Imaging::BitmapAlphaMode::Ignore).get();
  const auto recognized = engine.RecognizeAsync(bitmap).get();
  SystemOcrResult result{bitmap.PixelWidth(), bitmap.PixelHeight(),
                        winrt::to_string(engine.RecognizerLanguage().LanguageTag()), {}};
  for (const auto& source : recognized.Lines()) {
    SystemOcrLine line{winrt::to_string(source.Text()), {}};
    for (const auto& word : source.Words()) {
      const auto bounds = word.BoundingRect();
      line.words.push_back({winrt::to_string(word.Text()), bounds.X, bounds.Y,
                            bounds.Width, bounds.Height});
    }
    result.lines.push_back(std::move(line));
  }
  return result;
}
}  // namespace notes



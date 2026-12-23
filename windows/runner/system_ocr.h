#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace notes {
struct SystemOcrCapabilities {
  std::vector<std::string> languages;
  int max_image_dimension = 0;
};
struct SystemOcrWord {
  std::string text;
  double x, y, width, height;
};
struct SystemOcrLine {
  std::string text;
  std::vector<SystemOcrWord> words;
};
struct SystemOcrResult {
  int width, height;
  std::string language;
  std::vector<SystemOcrLine> lines;
};

// The caller keeps one owning MTA worker alive across queries and recognition.
// Only Windows-provided OCR is used; the application ships or downloads no model.
SystemOcrCapabilities QuerySystemOcr();
SystemOcrResult RecognizeSystemText(const std::vector<uint8_t>& encoded_image,
                                  const std::string& language);
}  // namespace notes

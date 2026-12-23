#include "../../windows/runner/system_ocr.h"
#include <algorithm>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <winrt/base.h>

int main(int argc, char** argv) {
  try {
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    if (argc != 2) throw std::runtime_error("Pass the synthetic PNG fixture");
    const auto capabilities = notes::QuerySystemOcr();
    if (std::find(capabilities.languages.begin(), capabilities.languages.end(), "en-US") ==
        capabilities.languages.end()) {
      std::cout << "{\"fixtureLanguageAvailable\":false}\n";
      return 0;
    }
    std::ifstream file(argv[1], std::ios::binary);
    if (!file) throw std::runtime_error("Cannot read the synthetic PNG fixture");
    const std::vector<uint8_t> image{std::istreambuf_iterator<char>(file), {}};
    const auto result = notes::RecognizeSystemText(image, "en-US");
    if (result.width != 800 || result.height != 180 || result.language != "en-US" ||
        result.lines.size() != 1 || result.lines[0].text != "SYSTEM OCR 123") {
      throw std::runtime_error("System OCR did not preserve the expected fixture text");
    }
    const auto& words = result.lines[0].words;
    if (words.size() != 3 || words[0].text != "SYSTEM" || words[1].text != "OCR" ||
        words[2].text != "123") throw std::runtime_error("Unexpected word structure");
    for (const auto& word : words) {
      if (word.x < 0 || word.y < 0 || word.width <= 0 || word.height <= 0 ||
          word.x + word.width > result.width || word.y + word.height > result.height) {
        throw std::runtime_error("Word coordinates do not match decoded pixels");
      }
    }
    bool empty_rejected = false;
    try { notes::RecognizeSystemText({}, "en-US"); }
    catch (const std::invalid_argument&) { empty_rejected = true; }
    if (!empty_rejected) throw std::runtime_error("Empty image must be rejected");
    std::cout << "{\"fixtureLanguageAvailable\":true,\"recognizedFixture\":true,"
                 "\"wordBoundsMatchPixels\":true,\"emptyRejected\":true,"
                 "\"systemLanguageCount\":" << capabilities.languages.size() << "}\n";
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  } catch (...) {
    std::cerr << "Windows system OCR call failed\n";
    return 1;
  }
}

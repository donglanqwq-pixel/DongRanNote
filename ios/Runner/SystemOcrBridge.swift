import Flutter
import ImageIO
import Vision

/// Reads an in-memory image with the OS recognizer. Source bytes are never changed.
final class NotesSystemOcrBridge: NSObject, FlutterPlugin {
  private static let workQueue = DispatchQueue(
    label: "app.lightweightnotes.system-ocr", qos: .userInitiated)
  private static let maxImageBytes = 16 * 1024 * 1024
  private static let maxImageDimension = 4096

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/ocr", binaryMessenger: registrar.messenger())
    let instance = NotesSystemOcrBridge()
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "capabilities" || call.method == "recognize" else {
      result(FlutterMethodNotImplemented)
      return
    }
    Self.workQueue.async {
      autoreleasepool {
        let response: Any
        if call.method == "capabilities" {
          let languages = (try? Self.makeRequest().supportedRecognitionLanguages()) ?? []
          response = [
            "available": !languages.isEmpty,
            "languages": languages,
            "maxImageDimension": languages.isEmpty ? 0 : Self.maxImageDimension
          ] as [String: Any]
        } else {
          do {
            response = try Self.recognize(call.arguments)
          } catch let error as OcrFailure {
            response = FlutterError(code: error.code, message: error.message, details: nil)
          } catch {
            response = FlutterError(
              code: "ocr_failed", message: error.localizedDescription, details: nil)
          }
        }
        DispatchQueue.main.async { result(response) }
      }
    }
  }

  private struct OcrFailure: Error {
    let code: String
    let message: String
  }

  private static func makeRequest() -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    return request
  }

  private static func recognize(_ arguments: Any?) throws -> [String: Any] {
    guard let arguments = arguments as? [String: Any],
      let bytes = arguments["bytes"] as? FlutterStandardTypedData else {
      throw OcrFailure(code: "invalid_arguments", message: "识别图像参数无效")
    }
    let data = bytes.data
    guard !data.isEmpty, data.count <= maxImageBytes else {
      throw OcrFailure(code: "invalid_image", message: "识别图像为空或超过 16 MiB")
    }
    let language: String?
    if let value = arguments["language"], !(value is NSNull) {
      guard let value = value as? String, !value.isEmpty else {
        throw OcrFailure(code: "invalid_arguments", message: "识别语言参数无效")
      }
      language = value
    } else {
      language = nil
    }

    let request = makeRequest()
    let languages = try request.supportedRecognitionLanguages()
    guard !languages.isEmpty else {
      throw OcrFailure(code: "ocr_unavailable", message: "系统文字识别不可用")
    }
    if let language = language {
      guard languages.contains(language) else {
        throw OcrFailure(code: "unsupported_language", message: "系统不支持所选识别语言")
      }
      request.recognitionLanguages = [language]
    }

    // Inspect dimensions before allocating decoded pixels, including compressed
    // images whose small byte count would otherwise hide a large pixel buffer.
    guard let source = CGImageSourceCreateWithData(data as CFData,
      [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let pixelWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
      let pixelHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
      throw OcrFailure(code: "invalid_image", message: "系统无法解码识别图像")
    }
    let width = pixelWidth.doubleValue
    let height = pixelHeight.doubleValue
    guard width.isFinite, height.isFinite, width > 0, height > 0,
      width <= Double(maxImageDimension), height <= Double(maxImageDimension) else {
      throw OcrFailure(code: "image_too_large", message: "识别图像长边超过 4096 像素或尺寸无效")
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width > 0, image.height > 0,
      image.width <= maxImageDimension, image.height <= maxImageDimension else {
      throw OcrFailure(code: "invalid_image", message: "系统无法解码识别图像")
    }

    // CGImage has raw decoded pixel coordinates; keep the same orientation and
    // dimensions for Vision and the returned bounds, without rewriting the image.
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    try handler.perform([request])
    var lines: [[String: Any]] = []
    for observation in request.results ?? [] {
      guard let candidate = observation.topCandidates(1).first else { continue }
      let text = candidate.string
      var words: [[String: Any]] = []
      var start = text.startIndex
      while start < text.endIndex {
        let end = text.index(after: start)
        let range = start..<end
        // Swift Character boundaries preserve composed characters and emoji.
        // With .accurate Vision may return the whole containing word's box.
        if let rectangle = try candidate.boundingBox(for: range) {
          let box = rectangle.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
          if !box.isNull && !box.isEmpty {
            words.append([
              "text": String(text[range]),
              "bounds": [box.minX * Double(image.width),
                (1 - box.maxY) * Double(image.height),
                box.width * Double(image.width), box.height * Double(image.height)]
            ])
          }
        }
        start = end
      }
      lines.append(["text": text, "words": words])
    }
    return ["width": image.width, "height": image.height,
      "language": language ?? "und", "lines": lines]
  }
}

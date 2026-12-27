import Flutter
import UIKit
import CoreGraphics
import ImageIO

/// Local-only file exchange. No remote URLs are fetched and originals are never
/// modified. Pending share/open-in items survive until Dart explicitly drains.
final class NotesFilesBridge: NSObject, FlutterPlugin {
  private static weak var current: NotesFilesBridge?
  private static var pending: [[String: Any]] = []
  private static var pendingBytes = 0
  private static var pendingErrors: [String] = []
  // Queue state is main-thread confined. Reads are serial so a batch of large
  // open-in files cannot allocate all of their contents at the same time.
  private static var readingCount = 0
  private static let fileQueue = DispatchQueue(
    label: "app.lightweightnotes.file-import", qos: .userInitiated)
  private static let pdfQueue = DispatchQueue(
    label: "app.lightweightnotes.pdf-export", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private static let maxFileBytes = 128 * 1024 * 1024
  private static let maxPendingBytes = 256 * 1024 * 1024

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "lightweight_notes/files", binaryMessenger: registrar.messenger())
    let instance = NotesFilesBridge(channel: channel)
    current = instance
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  static func receive(_ url: URL) {
    guard url.isFileURL else { return }
    guard Thread.isMainThread else {
      DispatchQueue.main.async { receive(url) }
      return
    }
    guard pending.count + readingCount < 32 else {
      enqueueError("等待导入的文件过多，请分批导入")
      return
    }
    readingCount += 1
    fileQueue.async {
      let securityScope = url.startAccessingSecurityScopedResource()
      defer { if securityScope { url.stopAccessingSecurityScopedResource() } }
      var fileData: Data?
      var readError: Error?
      var coordinatorError: NSError?
      let coordinator = NSFileCoordinator()
      coordinator.coordinate(readingItemAt: url, options: .withoutChanges,
        error: &coordinatorError) { readable in
        do {
          let values = try readable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
          guard values.isRegularFile == true,
            let length = values.fileSize, length > 0, length <= maxFileBytes else {
            throw BridgeError.message("导入文件为空、不是常规文件或超过 128 MiB 限制")
          }
          // Copy the bytes while file coordination and security scope are
          // active. A mapped Data could still depend on the provider's file
          // after access has ended. Bound each read even if file size changes.
          fileData = try readBoundedFile(readable, expectedSize: length)
        } catch { readError = error }
      }
      // Do not start the next read until these bytes are admitted or rejected.
      // Only this worker queue synchronously waits for main; main never waits
      // for fileQueue, so this handoff has no circular dependency.
      DispatchQueue.main.sync {
        readingCount -= 1
        if let error = readError ?? coordinatorError {
          enqueueError(error.localizedDescription)
          return
        }
        guard let data = fileData else {
          enqueueError("文件提供方未返回可读取的内容")
          return
        }
        guard pending.count < 32 && pendingBytes + data.count <= maxPendingBytes else {
          enqueueError("等待导入的文件过多，请分批导入")
          return
        }
        pending.append(["name": url.lastPathComponent, "data": FlutterStandardTypedData(bytes: data)])
        pendingBytes += data.count
        current?.channel.invokeMethod("incomingFiles", arguments: nil)
      }
    }
  }

  private static func enqueueError(_ message: String) {
    // Registration can precede the Dart channel handler. Buffer failures just
    // like files; getPendingFiles is the explicit handshake that drains them.
    if pendingErrors.count < 32 { pendingErrors.append(message) }
    current?.channel.invokeMethod("incomingFiles", arguments: nil)
  }

  private static func readBoundedFile(_ url: URL, expectedSize: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var result = Data()
    result.reserveCapacity(expectedSize)
    while let chunk = try handle.read(upToCount: min(1024 * 1024, maxFileBytes - result.count + 1)),
      !chunk.isEmpty {
      guard chunk.count <= maxFileBytes - result.count else {
        throw BridgeError.message("导入文件大小已变化或超过 128 MiB 限制")
      }
      result.append(chunk)
    }
    guard !result.isEmpty else { throw BridgeError.message("导入文件为空") }
    return result
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPendingFiles":
      let files = Self.pending
      for error in Self.pendingErrors { channel.invokeMethod("incomingFileError", arguments: error) }
      Self.pendingErrors.removeAll()
      Self.pending.removeAll()
      Self.pendingBytes = 0
      result(files)
    case "writeClipboard":
      Self.writeClipboard(call.arguments, to: .general, result: result)
    case "clipboardRevision":
      result("ios:\(UIPasteboard.general.changeCount)")
    case "clipboardContent", "clipboardImage":
      let board = UIPasteboard.general
      let before = board.changeCount
      let expectsText = call.method == "clipboardContent" && board.hasStrings
      do {
        let image = try Self.clipboardImage(board)
        let text = call.method == "clipboardContent" ? board.string : nil
        guard before == board.changeCount else {
          throw ClipboardFailure(code: "clipboard_changed", message: "剪贴板已变化，请重新粘贴")
        }
        if expectsText && text == nil {
          throw ClipboardFailure(code: "clipboard_permission", message: "系统未返回剪贴板文字，请检查粘贴权限或重新复制")
        }
        if let text = text, text.utf16.count > 100_000 {
          throw ClipboardFailure(code: "clipboard_text", message: "剪贴板文字超过长度限制")
        }
        if call.method == "clipboardImage" { result(image); return }
        var content: [String: Any] = ["revision": "ios:\(before)"]
        if let image = image { content["image"] = image }
        if let text = text { content["text"] = text }
        result(content)
      } catch let error as ClipboardFailure {
        result(FlutterError(code: error.code, message: error.message, details: nil))
      } catch {
        result(FlutterError(code: "clipboard_image", message: error.localizedDescription, details: nil))
      }
    case "composePdf":
      guard let arguments = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_arguments", message: "PDF 合成参数无效", details: nil))
        return
      }
      Self.pdfQueue.async {
        do {
          let data = try Self.composePdf(arguments)
          DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: data)) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "pdf_composition", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "capabilities":
      result(["composePdf": true, "clipboardImage": true, "openIn": true])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func writeClipboard(_ arguments: Any?, to board: UIPasteboard, result: FlutterResult) {
    let args = arguments as? [String: Any]
    var item: [String: Any] = [:]
    if let png = args?["png"] as? FlutterStandardTypedData, !png.data.isEmpty {
      item["public.png"] = png.data
    }
    if let text = args?["text"] as? String, !text.isEmpty {
      item["public.utf8-plain-text"] = text
    }
    guard !item.isEmpty else {
      result(FlutterError(code: "clipboard_empty", message: "没有可复制的内容", details: nil))
      return
    }
    board.items = [item]
    result("ios:\(board.changeCount)")
  }

  private struct ClipboardFailure: Error {
    let code: String
    let message: String
  }

  private static func clipboardImage(_ board: UIPasteboard) throws -> [String: Any]? {
    let representations = [("public.png", "png"), ("public.jpeg", "jpg"),
      ("org.webmproject.webp", "webp"), ("com.microsoft.bmp", "bmp")]
    for (type, ext) in representations {
      if let bytes = board.data(forPasteboardType: type) {
        guard !bytes.isEmpty, bytes.count <= 64 * 1024 * 1024 else {
          throw ClipboardFailure(code: "image_too_large", message: "剪贴板图片为空或超过 64 MiB 限制")
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData,
          [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
          let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
          throw ClipboardFailure(code: "clipboard_decode", message: "无法读取剪贴板图片尺寸")
        }
        guard width.doubleValue > 0, height.doubleValue > 0,
          width.doubleValue * height.doubleValue <= 24_000_000 else {
          throw ClipboardFailure(code: "image_too_large", message: "剪贴板图片超过 2400 万像素限制")
        }
        return ["name": "粘贴图片.\(ext)", "data": FlutterStandardTypedData(bytes: bytes)]
      }
    }
    guard let image = board.image else {
      if board.hasImages {
        throw ClipboardFailure(code: "clipboard_permission", message: "系统未返回剪贴板图片，请检查粘贴权限或重新复制")
      }
      return nil
    }
    guard image.size.width > 0, image.size.height > 0,
      image.size.width * image.scale * image.size.height * image.scale <= 24_000_000 else {
      throw ClipboardFailure(code: "image_too_large", message: "剪贴板图片超过 2400 万像素限制")
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
    let normalized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
    guard let bytes = normalized.pngData() else {
      throw ClipboardFailure(code: "clipboard_decode", message: "无法读取剪贴板图片")
    }
    guard bytes.count <= 64 * 1024 * 1024 else {
      throw ClipboardFailure(code: "image_too_large", message: "剪贴板图片超过 64 MiB 限制")
    }
    return ["name": "粘贴图片.png", "data": FlutterStandardTypedData(bytes: bytes)]
  }

  private enum BridgeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
  }

  private static func pdfDocument(_ data: Data) throws -> CGPDFDocument {
    guard data.count <= maxFileBytes,
      let provider = CGDataProvider(data: data as CFData),
      let document = CGPDFDocument(provider), !document.isEncrypted || document.isUnlocked else {
      throw BridgeError.message("PDF 无法读取或仍受密码保护")
    }
    return document
  }

  private static func number(_ value: Any?, name: String) throws -> CGFloat {
    guard let value = value as? NSNumber, value.doubleValue.isFinite else {
      throw BridgeError.message("PDF 参数 \(name) 无效")
    }
    return CGFloat(value.doubleValue)
  }

  /// Draws preserved CGPDF pages and the transparent Flutter vector overlay
  /// into a PDF CGContext. Original paths/text remain vector drawing commands.
  // Internal so the Xcode RunnerTests target can exercise the real CoreGraphics
  // path; Flutter widget tests cannot execute this native implementation.
  static func composePdf(_ arguments: [String: Any]) throws -> Data {
    guard let overlayData = arguments["overlay"] as? FlutterStandardTypedData,
      let definitions = arguments["pages"] as? [[String: Any]],
      !definitions.isEmpty, definitions.count <= 2000 else {
      throw BridgeError.message("PDF 叠加页参数无效")
    }
    let overlay = try pdfDocument(overlayData.data)
    guard overlay.numberOfPages == definitions.count else {
      throw BridgeError.message("PDF 叠加页数不一致")
    }
    let sourceData = arguments["sources"] as? [String: FlutterStandardTypedData] ?? [:]
    var sourceDocuments: [String: CGPDFDocument] = [:]
    var sourceBytes = 0
    for (id, data) in sourceData {
      sourceBytes += data.data.count
      guard sourceBytes <= 384 * 1024 * 1024 else { throw BridgeError.message("PDF 原件总量超过合成内存限制") }
      sourceDocuments[id] = try pdfDocument(data.data)
    }

    let output = NSMutableData()
    guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
      throw BridgeError.message("无法创建 PDF 输出")
    }
    var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
    guard let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
      throw BridgeError.message("无法创建 PDF 绘制上下文")
    }
    var didClose = false
    defer { if !didClose { context.closePDF() } }

    for (index, definition) in definitions.enumerated() {
      let width = try number(definition["width"], name: "width")
      let height = try number(definition["height"], name: "height")
      guard width > 0 && height > 0 && width <= 20000 && height <= 20000,
        let overlayPage = overlay.page(at: index + 1) else {
        throw BridgeError.message("PDF 页面尺寸或页码无效")
      }
      var bounds = CGRect(x: 0, y: 0, width: width, height: height)
      let boxData = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
      context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
      context.saveGState()
      context.clip(to: bounds)

      if let sourceId = definition["sourceId"] as? String {
        guard let source = sourceDocuments[sourceId],
          let sourceIndex = definition["sourcePage"] as? NSNumber,
          sourceIndex.doubleValue.isFinite,
          sourceIndex.doubleValue.rounded(.towardZero) == sourceIndex.doubleValue,
          sourceIndex.doubleValue >= 0,
          sourceIndex.doubleValue < Double(source.numberOfPages),
          let sourcePage = source.page(at: sourceIndex.intValue + 1),
          let cropValues = definition["crop"] as? [NSNumber], cropValues.count == 4 else {
          throw BridgeError.message("PDF 原始页或裁剪配置缺失")
        }
        let crop = cropValues.map { CGFloat($0.doubleValue) }
        guard crop.allSatisfy({ $0.isFinite }), crop[0] >= 0, crop[1] >= 0,
          crop[2] >= 0.000001, crop[3] >= 0.000001, crop[0] + crop[2] <= 1.000001,
          crop[1] + crop[3] <= 1.000001 else {
          throw BridgeError.message("PDF 裁剪范围无效")
        }
        let argb = (definition["backgroundColor"] as? NSNumber)?.uint32Value ?? 0xffffffff
        let color = CGColor(red: CGFloat((argb >> 16) & 255) / 255,
          green: CGFloat((argb >> 8) & 255) / 255, blue: CGFloat(argb & 255) / 255,
          alpha: CGFloat((argb >> 24) & 255) / 255)
        context.setFillColor(color)
        context.fill(bounds)
        // PDF page boxes are in unrotated, bottom-left user coordinates. Crop
        // fractions describe the displayed page (after /Rotate, top-left).
        // Build the entire mapping explicitly: subtract the non-zero source
        // origin, rotate clockwise, scale the oriented box, then crop in the
        // output axes. In particular, a quarter turn swaps the scale axes.
        let sourceBox = sourcePage.getBoxRect(.cropBox)
          .intersection(sourcePage.getBoxRect(.mediaBox))
        let sourceTransform = try pdfSourceTransform(box: sourceBox,
          rotation: Int(sourcePage.rotationAngle), outputSize: bounds.size, crop: crop)
        context.saveGState()
        context.concatenate(sourceTransform)
        context.clip(to: sourceBox)
        context.drawPDFPage(sourcePage)
        context.restoreGState()
      }
      context.saveGState()
      context.concatenate(overlayPage.getDrawingTransform(.mediaBox, rect: bounds,
        rotate: 0, preserveAspectRatio: false))
      context.drawPDFPage(overlayPage)
      context.restoreGState()
      context.restoreGState()
      context.endPDFPage()
      guard output.length <= 384 * 1024 * 1024 else {
        throw BridgeError.message("PDF 输出超过大小限制，请分批导出")
      }
    }
    context.closePDF()
    didClose = true
    guard output.length > 0 && output.length <= 384 * 1024 * 1024 else {
      throw BridgeError.message("PDF 输出为空或超过大小限制")
    }
    return output as Data
  }

  /// Map raw PDF coordinates to a cropped display rectangle. Kept independent
  /// of CGContext so tests can verify the actual matrix's four corners in
  /// addition to rendering source/overlay pixels through CoreGraphics.
  static func pdfSourceTransform(box: CGRect, rotation: Int,
                                 outputSize: CGSize, crop: [CGFloat]) throws -> CGAffineTransform {
    guard !box.isNull, !box.isEmpty, crop.count == 4,
      [box.minX, box.minY, box.maxX, box.maxY, box.width, box.height,
       outputSize.width, outputSize.height].allSatisfy({ $0.isFinite }),
      outputSize.width > 0, outputSize.height > 0, rotation % 90 == 0,
      crop.allSatisfy({ $0.isFinite }), crop[0] >= 0, crop[1] >= 0,
      crop[2] >= 0.000001, crop[3] >= 0.000001,
      crop[0] + crop[2] <= 1.000001, crop[1] + crop[3] <= 1.000001 else {
      throw BridgeError.message("PDF 原始页边界或旋转裁剪配置无效")
    }
    let angle = (rotation % 360 + 360) % 360
    let fullWidth = outputSize.width / crop[2]
    let fullHeight = outputSize.height / crop[3]
    let quarterTurn = angle == 90 || angle == 270
    let scaleX = fullWidth / (quarterTurn ? box.height : box.width)
    let scaleY = fullHeight / (quarterTurn ? box.width : box.height)
    let cropX = crop[0] * fullWidth
    let cropY = (1 - crop[1] - crop[3]) * fullHeight
    let transform: CGAffineTransform
    switch angle {
    case 90:
      // (x, y) -> (y - minY, maxX - x), then scale in display axes.
      transform = CGAffineTransform(a: 0, b: -scaleY, c: scaleX, d: 0,
        tx: -box.minY * scaleX - cropX, ty: box.maxX * scaleY - cropY)
    case 180:
      transform = CGAffineTransform(a: -scaleX, b: 0, c: 0, d: -scaleY,
        tx: box.maxX * scaleX - cropX, ty: box.maxY * scaleY - cropY)
    case 270:
      // (x, y) -> (maxY - y, x - minX), then scale in display axes.
      transform = CGAffineTransform(a: 0, b: scaleY, c: -scaleX, d: 0,
        tx: box.maxY * scaleX - cropX, ty: -box.minX * scaleY - cropY)
    default:
      transform = CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
        tx: -box.minX * scaleX - cropX, ty: -box.minY * scaleY - cropY)
    }
    guard [transform.a, transform.b, transform.c, transform.d,
           transform.tx, transform.ty].allSatisfy({ $0.isFinite }) else {
      throw BridgeError.message("PDF 原始页映射超出有效范围")
    }
    return transform
  }
}

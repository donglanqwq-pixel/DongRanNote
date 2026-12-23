import Flutter
import UIKit
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

/// File-backed and in-memory providers are both used by iPad source apps.
/// Encoded image files keep their original bytes; UIKit-only images become
/// full-resolution, orientation-normalized PNGs, never drag-preview thumbnails.
enum NotesDropContent {
  case image(Data)
  case document(String, Data)
  case text(String)
  case ignored

  static let noteType = "app.lightweightnotes.document"
  private static let paperTypes: Set<String> = ["pdf", "md", "markdown"]
  static let maxDocumentBytes = 128 * 1024 * 1024
  static let maxImageBytes = 16 * 1024 * 1024
  static let maxImagePixels: CGFloat = 24_000_000
  private static let imageTypes = [UTType.png.identifier, UTType.jpeg.identifier,
    UTType.webP.identifier, UTType.bmp.identifier]

  static func canLoad(_ provider: NSItemProvider, documents: Bool = false, pdf: Bool = false) -> Bool {
    if let document = documentType(provider) {
      return documents || (pdf && paperTypes.contains(document.ext))
    }
    return encodedImageType(provider) != nil || provider.canLoadObject(ofClass: UIImage.self) ||
      textType(provider) != nil || genericFileURL(provider, documents: documents || pdf)
  }

  private static func textType(_ provider: NSItemProvider) -> String? {
    // Safari links may advertise text too. Don't turn a dragged address into
    // a note or download it.
    guard !provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ||
      provider.suggestedName?.lowercased().hasSuffix(".txt") == true else { return nil }
    return [UTType.utf8PlainText.identifier, UTType.plainText.identifier].first {
      provider.hasItemConformingToTypeIdentifier($0)
    }
  }

  private static func documentType(_ provider: NSItemProvider) -> (kind: String, ext: String)? {
    if provider.hasItemConformingToTypeIdentifier(noteType) { return (noteType, "dlnote") }
    if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
      return (UTType.pdf.identifier, "pdf")
    }
    let ext = ((provider.suggestedName ?? "") as NSString).pathExtension.lowercased()
    if let markdown = provider.registeredTypeIdentifiers.first(where: {
      $0 == "net.daringfireball.markdown" || UTType($0)?.preferredFilenameExtension == "md" ||
        UTType($0)?.preferredFilenameExtension == "markdown"
    }) {
      return (markdown, ext == "markdown" ? ext : "md")
    }
    guard ext == "dlnote" || paperTypes.contains(ext) else { return nil }
    // File providers from other apps can advertise a dynamic or generic UTI.
    guard let kind = provider.registeredTypeIdentifiers.first(where: {
      guard let type = UTType($0) else { return false }
      return type.isDynamic || type == .data || type == .fileURL ||
        ((ext == "md" || ext == "markdown") && type.conforms(to: .plainText))
    }) else { return nil }
    return (kind, ext)
  }

  private static func genericFileURL(_ provider: NSItemProvider, documents: Bool) -> Bool {
    guard documents, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }
    let ext = ((provider.suggestedName ?? "") as NSString).pathExtension.lowercased()
    return ext.isEmpty || ["dlnote", "pdf", "md", "markdown", "png", "jpg", "jpeg", "webp", "bmp", "txt"].contains(ext)
  }

  private static func encodedImageType(_ provider: NSItemProvider) -> String? {
    imageTypes.first { provider.hasItemConformingToTypeIdentifier($0) }
  }

  fileprivate static func failure(_ message: String) -> Error {
    NSError(domain: "NotesDrop", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }

  @discardableResult
  static func load(_ provider: NSItemProvider, documents: Bool = false, pdf: Bool = false,
                   reserveDocumentBytes: @escaping (Int) -> Bool = { _ in true },
                   completion: @escaping (Result<NotesDropContent, Error>) -> Void) -> Progress? {
    if let document = documentType(provider), documents || (pdf && paperTypes.contains(document.ext)),
       document.kind != UTType.fileURL.identifier {
      let filename = fileName(provider.suggestedName, ext: document.ext)
      // The temporary provider URL only exists during the callback.
      return provider.loadFileRepresentation(forTypeIdentifier: document.kind) { url, error in
        guard let url = url else {
          completion(.failure(error ?? failure("无法读取拖入文件")))
          return
        }
        completion(Result { .document(filename, try readFile(url, limit: maxDocumentBytes, reserve: reserveDocumentBytes)) })
      }
    } else if let kind = encodedImageType(provider) {
      return loadBytes(provider, kind: kind) { result in
        completion(result.map { .image($0) })
      }
    } else if provider.canLoadObject(ofClass: UIImage.self) {
      let operation = Progress(totalUnitCount: 1)
      let source = provider.loadObject(ofClass: UIImage.self) { object, error in
        guard !operation.isCancelled else { return }
        guard let image = object as? UIImage else {
          completion(.failure(error ?? failure("无法读取拖入图片")))
          return
        }
        // UIKit drawing is confined to the main thread; the provider may call
        // back on any queue. Check pixels before allocating the PNG surface.
        DispatchQueue.main.async {
          guard !operation.isCancelled else { return }
          completion(Result { .image(try pngBytes(image)) })
        }
      }
      operation.cancellationHandler = { source.cancel() }
      return operation
    } else if let kind = textType(provider), !genericFileURL(provider, documents: documents || pdf) {
      return loadBytes(provider, kind: kind, limit: 400_000) { result in
        completion(result.flatMap { data in Result { try decodeText(data) } })
      }
    } else if genericFileURL(provider, documents: documents || pdf) {
      // loadItem returns Void, unlike the newer representation-loading APIs.
      // Keep a cancellation token so invalidated drops cannot start file reads.
      let operation = Progress(totalUnitCount: 1)
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, error in
        guard !operation.isCancelled else { return }
        defer { operation.completedUnitCount = 1 }
        let address = (value as? String) ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
        guard let url = (value as? URL) ?? address.flatMap({ URL(string: $0) }), url.isFileURL else {
          completion(.failure(error ?? failure("无法读取拖入文件")))
          return
        }
        completion(Result {
          let ext = url.pathExtension.lowercased()
          switch ext {
          case "dlnote", "pdf", "md", "markdown":
            guard documents || (pdf && paperTypes.contains(ext)) else { return .ignored }
            return .document(url.lastPathComponent, try readFile(url, limit: maxDocumentBytes, reserve: reserveDocumentBytes))
          case "png", "jpg", "jpeg", "webp", "bmp":
            return .image(try readFile(url, limit: maxImageBytes))
          case "txt":
            return try decodeText(readFile(url, limit: 400_000))
          default:
            return .ignored
          }
        })
      }
      return operation
    } else {
      completion(.failure(failure("不支持此拖入内容")))
      return nil
    }
  }

  private static func decodeText(_ data: Data) throws -> NotesDropContent {
    guard let text = String(data: data, encoding: .utf8),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          text.utf16.count <= 100000 else {
      throw failure("拖入文字为空或超过 10 万字符")
    }
    return .text(text)
  }

  private static func readFile(_ url: URL, limit: Int,
                               reserve: (Int) -> Bool = { _ in true }) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true, let size = values.fileSize,
          size > 0, size <= limit else {
      throw failure("拖入文件为空或超过大小限制")
    }
    guard reserve(size) else { throw failure("每批拖入文档不能超过 128 MiB") }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: size + 1) ?? Data()
    guard data.count == size else { throw failure("拖入文件已变化或不完整") }
    return data
  }

  private static func fileName(_ offered: String?, ext: String) -> String {
    let name = ((offered ?? "导入文件") as NSString).lastPathComponent
    return (name as NSString).pathExtension.lowercased() == ext ? name : "\(name).\(ext)"
  }

  private static func loadBytes(_ provider: NSItemProvider, kind: String,
                                limit: Int = maxImageBytes,
                                completion: @escaping (Result<Data, Error>) -> Void) -> Progress {
    // Ask for the encoded bytes directly. File, data and object registrations
    // can provide this representation without requiring a temporary-file URL.
    // There is no deferred second provider request outside performDrop.
    provider.loadDataRepresentation(forTypeIdentifier: kind) { data, error in
      guard let data = data, !data.isEmpty, data.count <= limit else {
        completion(.failure(error ?? failure("拖入内容为空或超过大小限制")))
        return
      }
      completion(.success(data))
    }
  }

  static func pngBytes(_ image: UIImage) throws -> Data {
    let pixels = image.size.width * image.scale * image.size.height * image.scale
    guard pixels.isFinite, pixels > 0, pixels <= maxImagePixels else {
      throw failure("拖入图片为空或超过 2400 万像素")
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    let normalized = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }
    guard let bytes = normalized.pngData(), !bytes.isEmpty, bytes.count <= maxImageBytes else {
      throw failure("拖入图片无法编码或超过 16 MiB")
    }
    return bytes
  }
}

/// Collects asynchronous provider results without depending on callback order.
/// Only an accepted, wholly successful batch can reach the editor.
final class NotesDropBatch {
  enum Outcome {
    case rejected
    case success([NotesDropContent])
    case failure(Error)
  }
  private var values: [NotesDropContent?]
  private var accepted: Bool?
  private var error: Error?
  private var imageBytes = 0, documentBytes = 0, received = 0
  private var finished = false
  private let documentBudgetLock = NSLock()
  private var unreservedDocumentBytes = NotesDropContent.maxDocumentBytes

  init(count: Int) { values = Array(repeating: nil, count: count) }

  func reserveDocumentBytes(_ size: Int) -> Bool {
    documentBudgetLock.lock()
    defer { documentBudgetLock.unlock() }
    guard size <= unreservedDocumentBytes else { return false }
    unreservedDocumentBytes -= size
    return true
  }

  func cancel() { finished = true; values.removeAll() }

  func accept(_ value: Bool) -> Outcome? {
    guard !finished else { return nil }
    accepted = value
    return outcome()
  }

  func receive(_ result: Result<NotesDropContent, Error>, at index: Int) -> Outcome? {
    guard !finished, values.indices.contains(index), values[index] == nil else { return nil }
    switch result {
    case .success(let content):
      if case .image(let data) = content { imageBytes += data.count }
      if case .document(_, let data) = content { documentBytes += data.count }
      if imageBytes > 32 * 1024 * 1024 || documentBytes > NotesDropContent.maxDocumentBytes {
        error = NSError(domain: "NotesDrop", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "每批拖入图片不能超过 32 MiB，文档不能超过 128 MiB"])
      }
      values[index] = content
      received += 1
    case .failure(let failure): error = failure
    }
    return outcome()
  }

  private func outcome() -> Outcome? {
    guard !finished, let accepted = accepted else { return nil }
    let result: Outcome
    if !accepted { result = .rejected }
    else if let error = error { result = .failure(error) }
    else if received == values.count { result = .success(values.compactMap { $0 }) }
    else { return nil }
    finished = true
    values.removeAll()
    return result
  }
}

final class NotesDragPreview {
  let rect: CGRect
  let symbol: String
  let id: String
  let local: Bool
  let fileBacked: Bool
  let image: UIImage?
  let size: CGSize
  let center: CGPoint

  init(rect: CGRect, symbol: String, id: String, local: Bool, fileBacked: Bool,
       image: UIImage?, previewSize: CGSize, grab: CGPoint, hotspot: CGPoint) {
    self.rect = rect
    self.symbol = symbol
    self.id = id
    self.local = local
    self.fileBacked = fileBacked
    self.image = image
    if image != nil && previewSize.width > 0 && previewSize.height > 0 {
      size = previewSize
      center = CGPoint(x: grab.x + previewSize.width / 2 - hotspot.x,
                       y: grab.y + previewSize.height / 2 - hotspot.y)
    } else {
      size = CGSize(width: 44, height: 44)
      center = CGPoint(x: rect.midX, y: rect.midY)
    }
  }

  func makeView() -> UIView {
    let view = UIImageView(image: image ?? UIImage(systemName: symbol))
    view.frame = CGRect(origin: .zero, size: size)
    view.contentMode = image == nil ? .center : .scaleAspectFit
    view.tintColor = image == nil ? .label : nil
    view.backgroundColor = image == nil ? .secondarySystemBackground : .clear
    view.isOpaque = false
    view.layer.cornerRadius = image == nil ? 9 : 4
    view.layer.masksToBounds = true
    return view
  }

  func parameters() -> UIDragPreviewParameters {
    let result = UIDragPreviewParameters()
    // The cached image already carries the paper's color and rounded alpha.
    // UIKit's preview backing must not fill its transparent pixels with white.
    result.backgroundColor = .clear
    result.visiblePath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                                      cornerRadius: image == nil ? 9 : 4)
    return result
  }
}

/// Keep an outgoing file alive as long as its provider can answer requests.
private final class NotesDragFile {
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("NotesDrag-\(UUID().uuidString)", isDirectory: true)
  let release: () -> Void
  let work = DispatchQueue(label: "lightweight_notes.drag-file")

  init(release: @escaping () -> Void) { self.release = release }

  deinit {
    let folder = folder
    DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
    release()
  }
}

/// Delays only UIKit's drag recognizers; Flutter keeps the original pointer
/// for tap, scrolling, and the release-to-open menu.
final class NotesDragLiftGate: UIGestureRecognizer {
  var invalidateSource: (() -> Void)?
  private(set) var readySourceID: String?
  private var sourceID: String?
  private var origin: CGPoint?
  private var downAt: TimeInterval = 0
  private var moveDelay: TimeInterval = 0
  private var slop: CGFloat = 8
  private var pendingMoves: [(CGPoint, TimeInterval)] = []
  private var deadline: DispatchWorkItem?

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard origin == nil, touches.count == 1, let touch = touches.first else {
      cancelSource()
      return
    }
    begin(at: touch.location(in: view), time: touch.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = touches.first else { return }
    move(to: touch.location(in: view), time: touch.timestamp)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    cancelSource()
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    cancelSource()
  }

  func begin(at point: CGPoint, time: TimeInterval) {
    deadline?.cancel()
    sourceID = nil
    readySourceID = nil
    pendingMoves.removeAll()
    origin = point
    downAt = time
  }

  /// The Flutter offer arrives after native touchesBegan. Do not fail the gate
  /// before it arrives, and replay any intervening moves at their original time.
  func arm(id: String, hold: TimeInterval, moveAfterHold: TimeInterval,
           slop: CGFloat, mouse: Bool, now: TimeInterval) {
    guard state == .possible else { return }
    sourceID = id
    self.moveDelay = moveAfterHold
    self.slop = slop
    if mouse && hold == 0 { allow(); return }
    guard origin != nil else { cancelSource(); return }
    let moves = pendingMoves
    pendingMoves.removeAll()
    for (point, time) in moves {
      move(to: point, time: time)
      if state != .possible { return }
    }
    // Library cards wait for motion indefinitely, including past 500 ms.
    // The independent two-second object-export contract remains stationary.
    if moveAfterHold > 0 { return }
    let remaining = hold - (now - downAt)
    if remaining <= 0 { allow(); return }
    let work = DispatchWorkItem { [weak self] in self?.allow() }
    deadline = work
    DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
  }

  func move(to point: CGPoint, time: TimeInterval) {
    guard state == .possible, let origin = origin else { return }
    guard sourceID != nil else { pendingMoves.append((point, time)); return }
    guard hypot(point.x - origin.x, point.y - origin.y) > slop else { return }
    if moveDelay > 0 && time - downAt >= moveDelay {
      allow()
    } else {
      // Movement before the lift delay is a scroll, not a postponed drag.
      cancelSource()
    }
  }

  func disarm(id: String? = nil) {
    guard id == nil || id == sourceID || id == readySourceID else { return }
    deadline?.cancel()
    sourceID = nil
    readySourceID = nil
  }

  func cancelSource() {
    disarm()
    invalidateSource?()
    if state == .possible { state = .failed }
  }

  private func allow() {
    guard state == .possible, let id = sourceID else { return }
    deadline?.cancel()
    readySourceID = id
    state = .failed
  }

  override func reset() {
    super.reset()
    deadline?.cancel()
    deadline = nil
    origin = nil
    pendingMoves.removeAll()
    // Keep the authorization until disarm or the next touch. UIKit may ask for
    // the items after this failed gate has reset, within the same drag attempt.
  }
}

/// Native iPad/iPhone external drag-and-drop, not an AirDrop/share extension.
final class NotesDropBridge: NSObject, FlutterPlugin, UIDropInteractionDelegate, UIDragInteractionDelegate {
  private let channel: FlutterMethodChannel
  private weak var registrar: FlutterPluginRegistrar?
  private var interaction: UIDropInteraction?
  private lazy var dragInteraction: UIDragInteraction = {
    let value = UIDragInteraction(delegate: self)
    value.isEnabled = true
    return value
  }()
  private var armedSource: [String: Any]?
  private lazy var liftGate: NotesDragLiftGate = {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    gate.cancelsTouchesInView = false
    gate.delaysTouchesBegan = false
    gate.delaysTouchesEnded = false
    gate.invalidateSource = { [weak self] in self?.armedSource = nil }
    return gate
  }()
  private var localHoverId: String?
  private var localHoverPoint: CGPoint?
  private var localHoverAccepted = true
  private var enabled = false
  private var receiver = 0
  private var documents = false
  private var pdf = false
  private var generation = 0
  private var pendingLoads: [Progress] = []
  private var loading = false
  private var currentBatch: NotesDropBatch?

  private func invalidateLoads() {
    loading = false
    generation += 1
    currentBatch?.cancel()
    currentBatch = nil
    for load in pendingLoads { load.cancel() }
    pendingLoads.removeAll()
  }

  init(channel: FlutterMethodChannel, registrar: FlutterPluginRegistrar) {
    self.channel = channel
    self.registrar = registrar
    super.init()
  }
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "lightweight_notes/drop", binaryMessenger: registrar.messenger())
    let bridge = NotesDropBridge(channel: channel, registrar: registrar)
    registrar.addMethodCallDelegate(bridge, channel: channel)
    registrar.publish(bridge)
  }
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "enable" {
      let args = call.arguments as? [String: Any] ?? [:]
      receiver = args["receiver"] as? Int ?? 0
      documents = args["documents"] as? Bool == true
      pdf = args["pdf"] as? Bool == true
      liftGate.disarm()
      enabled = true
      armedSource = nil
      invalidateLoads()
      if interaction == nil, let view = registrar?.viewController?.view {
        let value = UIDropInteraction(delegate: self)
        view.addInteraction(value)
        interaction = value
        let existingGestures = Set((view.gestureRecognizers ?? []).map(ObjectIdentifier.init))
        view.addGestureRecognizer(liftGate)
        view.addInteraction(dragInteraction)
        for gesture in view.gestureRecognizers ?? [] where
          gesture !== liftGate && !existingGestures.contains(ObjectIdentifier(gesture)) {
          gesture.require(toFail: liftGate)
        }
      }
      result(nil)
    } else if call.method == "disable" {
      enabled = false
      liftGate.disarm()
      armedSource = nil
      invalidateLoads()
      if let value = interaction { value.view?.removeInteraction(value) }
      dragInteraction.view?.removeInteraction(dragInteraction)
      liftGate.view?.removeGestureRecognizer(liftGate)
      interaction = nil
      result(nil)
    } else if call.method == "armDrag" {
      armedSource = call.arguments as? [String: Any]
      if let source = armedSource, let id = source["id"] as? String {
        liftGate.arm(id: id,
          hold: ((source["holdMs"] as? NSNumber)?.doubleValue ?? 0) / 1000,
          moveAfterHold: ((source["moveAfterHoldMs"] as? NSNumber)?.doubleValue ?? 0) / 1000,
          slop: CGFloat((source["dragSlop"] as? NSNumber)?.doubleValue ?? 8),
          mouse: source["mouse"] as? Bool == true,
          now: ProcessInfo.processInfo.systemUptime)
      }
      result(nil)
    } else if call.method == "disarmDrag" {
      if let id = call.arguments as? String {
        if armedSource?["id"] as? String == id { armedSource = nil }
        liftGate.disarm(id: id)
        channel.invokeMethod("discardDrag", arguments: id)
      }
      result(nil)
    } else { result(FlutterMethodNotImplemented) }
  }

  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
    guard enabled, let view = interaction.view, let source = armedSource,
          let id = source["id"] as? String else { return [] }
    guard liftGate.readySourceID == id else { return [] }
    func number(_ key: String) -> CGFloat {
      CGFloat((source[key] as? NSNumber)?.doubleValue ?? 0)
    }
    let width = number("viewWidth"), height = number("viewHeight")
    guard width > 0, height > 0 else { return [] }
    let sx = view.bounds.width / width, sy = view.bounds.height / height
    let rect = CGRect(x: number("x") * sx, y: number("y") * sy,
                      width: number("width") * sx, height: number("height") * sy)
    // A valid hold-and-move can leave the source before UIKit asks for items.
    // Validate where the touch began, not the finger's later drag position.
    let grip = CGPoint(x: number("gripX") * sx, y: number("gripY") * sy)
    guard rect.contains(grip) else { return [] }

    let provider: NSItemProvider
    let symbol: String
    let fileBacked: Bool
    if let text = source["text"] as? String, !text.isEmpty {
      provider = NSItemProvider(object: text as NSString)
      symbol = "text.alignleft"
      fileBacked = false
    } else if let rawName = source["name"] as? String {
      // Export only when the destination requests the representation.
      let name = (rawName.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
      guard !name.isEmpty && name != "." && name != ".." else { return [] }
      let ext = (name as NSString).pathExtension.lowercased()
      let mime = source["mimeType"] as? String
      let type = ext == "dlnote" ? NotesDropContent.noteType :
        (UTType(filenameExtension: ext) ?? mime.flatMap { UTType(mimeType: $0) } ?? .data).identifier
      let isImage = UTType(type)?.conforms(to: .image) == true
      symbol = isImage ? "photo" : "doc"
      fileBacked = true
      provider = NSItemProvider()
      provider.suggestedName = name
      let channel = self.channel
      let lease = NotesDragFile {
        DispatchQueue.main.async { channel.invokeMethod("releaseDrag", arguments: id) }
      }
      func prepare(_ done: @escaping (Result<Data, Error>) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        DispatchQueue.main.async {
          channel.invokeMethod("prepareDrag", arguments: id) { response in
            guard !progress.isCancelled else { done(.failure(CocoaError(.userCancelled))); return }
            guard let data = (response as? FlutterStandardTypedData)?.data, !data.isEmpty else {
              done(.failure(NotesDropContent.failure("无法导出拖动内容")))
              return
            }
            progress.completedUnitCount = 1
            done(.success(data))
          }
        }
        return progress
      }
      provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { completion in
        prepare { result in
          lease.work.async {
            do {
              let data = try result.get()
              let url = lease.folder.appendingPathComponent(name)
              try FileManager.default.createDirectory(at: lease.folder, withIntermediateDirectories: true)
              try data.write(to: url, options: .atomic)
              completion(url, false, nil)
            } catch { completion(nil, false, error) }
          }
        }
      }
      if isImage {
        provider.registerObject(ofClass: UIImage.self, visibility: .all) { completion in
          prepare { result in
            lease.work.async {
              do {
                guard let image = try UIImage(data: result.get()) else {
                  throw CocoaError(.fileReadCorruptFile)
                }
                completion(image, nil)
              } catch { completion(nil, error) }
            }
          }
        }
      }
    } else { return [] }
    channel.invokeMethod("retainDrag", arguments: id)
    let visual = NotesDragPreview(rect: rect, symbol: symbol, id: id,
                                  local: source["local"] as? Bool == true,
                                  fileBacked: fileBacked,
                                  image: (source["preview"] as? FlutterStandardTypedData)
                                    .flatMap { UIImage(data: $0.data) },
                                  previewSize: CGSize(width: number("previewWidth") * sx,
                                                      height: number("previewHeight") * sy),
                                  grab: CGPoint(x: number("gripX") * sx, y: number("gripY") * sy),
                                  hotspot: CGPoint(x: number("hotspotX") * sx, y: number("hotspotY") * sy))
    let item = UIDragItem(itemProvider: provider)
    item.localObject = visual
    item.previewProvider = { UIDragPreview(view: visual.makeView(), parameters: visual.parameters()) }
    return [item]
  }

  func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                       session: UIDragSession) -> UITargetedDragPreview? {
    dragPreview(interaction, item: item)
  }

  func dragInteraction(_ interaction: UIDragInteraction, previewForCancelling item: UIDragItem,
                       withDefault defaultPreview: UITargetedDragPreview) -> UITargetedDragPreview? {
    dragPreview(interaction, item: item)
  }

  private func dragPreview(_ interaction: UIDragInteraction, item: UIDragItem) -> UITargetedDragPreview? {
    guard let view = interaction.view, let visual = item.localObject as? NotesDragPreview else { return nil }
    return UITargetedDragPreview(view: visual.makeView(), parameters: visual.parameters(),
                                 target: UIDragPreviewTarget(container: view, center: visual.center))
  }

  func dragInteraction(_ interaction: UIDragInteraction,
                       sessionAllowsMoveOperation session: UIDragSession) -> Bool {
    (session.items.first?.localObject as? NotesDragPreview)?.local == true
  }

  func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
    guard let visual = session.items.first?.localObject as? NotesDragPreview else { return }
    channel.invokeMethod("dragStarted", arguments: visual.id)
  }

  func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession,
                       didEndWith operation: UIDropOperation) {
    guard let visual = session.items.first?.localObject as? NotesDragPreview else { return }
    clearLocalHover()
    channel.invokeMethod("dragEnded", arguments: visual.id)
    if !visual.fileBacked { channel.invokeMethod("releaseDrag", arguments: visual.id) }
  }

  private func localSource(_ session: UIDropSession) -> NotesDragPreview? {
    guard session.localDragSession != nil,
          let visual = session.items.first?.localObject as? NotesDragPreview,
          visual.local else { return nil }
    return visual
  }

  private func clearLocalHover() {
    if let id = localHoverId {
      channel.invokeMethod("localDrag", arguments: ["id": id])
    }
    localHoverId = nil
    localHoverPoint = nil
    localHoverAccepted = true
  }

  private func supportedItems(_ session: UIDropSession) -> [UIDragItem] {
    session.items.filter {
      !($0.localObject is NotesDragPreview) &&
        NotesDropContent.canLoad($0.itemProvider, documents: documents, pdf: pdf)
    }
  }
  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    // Type negotiation can happen while the previous provider is still
    // finishing. Declining here excludes this interaction for the entire
    // new session; use a transient proposal until the receiver is ready.
    guard enabled else { return false }
    if localSource(session) != nil { return true }
    return (1...8).contains(supportedItems(session).count)
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    guard dropInteraction(interaction, canHandle: session) else { return UIDropProposal(operation: .cancel) }
    guard !loading else { return UIDropProposal(operation: .forbidden) }
    guard let visual = localSource(session), let view = interaction.view else {
      return UIDropProposal(operation: .copy)
    }
    let point = session.location(in: view)
    if localHoverId != visual.id || localHoverPoint != point {
      localHoverId = visual.id
      localHoverPoint = point
      channel.invokeMethod("localDrag", arguments: ["id": visual.id, "x": point.x, "y": point.y]) { [weak self] reply in
        guard let self = self, self.localHoverId == visual.id, self.localHoverPoint == point else { return }
        self.localHoverAccepted = reply as? Bool == true
      }
    }
    return UIDropProposal(operation: localHoverAccepted ? .move : .forbidden)
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
    if localSource(session) != nil { clearLocalHover() }
  }
  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    guard !loading, dropInteraction(interaction, canHandle: session), let view = interaction.view else { return }
    let point = session.location(in: view)
    if let visual = localSource(session) {
      channel.invokeMethod("localDrag", arguments: [
        "id": visual.id, "x": point.x, "y": point.y, "commit": true,
      ])
      return
    }
    invalidateLoads()
    loading = true
    let token = generation
    let receiver = self.receiver
    let items = supportedItems(session)
    let batch = NotesDropBatch(count: items.count)
    currentBatch = batch
    func deliver(_ outcome: NotesDropBatch.Outcome?) {
      guard self.enabled, self.generation == token, let outcome = outcome else { return }
      switch outcome {
      case .rejected:
        self.invalidateLoads()
      case .failure(let failure):
        self.invalidateLoads()
        self.channel.invokeMethod("dropError", arguments: ["receiver": receiver, "message": failure.localizedDescription])
      case .success(let contents):
        self.currentBatch = nil
        self.pendingLoads.removeAll()
        let payloads: [[String: Any]] = contents.compactMap { content in
          var value: [String: Any] = ["x": point.x, "y": point.y]
          switch content {
          case .image(let bytes): value["bytes"] = FlutterStandardTypedData(bytes: bytes)
          case .document(let name, let bytes):
            value["bytes"] = FlutterStandardTypedData(bytes: bytes)
            value["name"] = name
            value["document"] = true
          case .text(let text): value["text"] = text
          case .ignored: return nil
          }
          return value
        }
        // The provider finishing is not the end of the import: Dart still
        // validates/decodes assets and inserts them into the document. Keep
        // proposals transiently forbidden until that acknowledgement arrives.
        self.channel.invokeMethod("dropBatch", arguments: ["receiver": receiver, "items": payloads]) { [weak self] _ in
          guard let self = self, self.generation == token else { return }
          self.loading = false
        }
      }
    }
    // UIKit requires every provider request to start inside performDrop, not
    // after the Dart acknowledgement or another item's asynchronous callback.
    for (index, item) in items.enumerated() {
      if let load = NotesDropContent.load(item.itemProvider, documents: documents, pdf: pdf,
          reserveDocumentBytes: batch.reserveDocumentBytes, completion: { result in
        DispatchQueue.main.async {
          guard self.enabled, self.generation == token else { return }
          deliver(batch.receive(result, at: index))
        }
      }) { pendingLoads.append(load) }
    }
    channel.invokeMethod("dropBegin", arguments: ["receiver": receiver, "x": point.x, "y": point.y]) { response in
      deliver(batch.accept((response as? Bool) == true))
    }
  }
}

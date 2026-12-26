import Flutter
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Adds hardware double-tap events and passive, complete Pencil history.
/// Flutter continues to own live pointer delivery and gesture arbitration.
/// Register once with the same engine used by the visible Flutter view.
final class NotesPencilBridge: NSObject, FlutterPlugin, UIPencilInteractionDelegate {
  private let channel: FlutterMethodChannel
  private weak var registrar: FlutterPluginRegistrar?
  private weak var attachedView: UIView?
  private var interaction: UIPencilInteraction?
  private let history = NotesPencilHistoryStore()
  private var sampleObserver: NotesPencilSampleObserver?
  private var foregroundObserver: NSObjectProtocol?
  private var backgroundObserver: NSObjectProtocol?
  private let toolSwitchBanner = NotesToolSwitchBanner(frame: .zero)
  private var lucideFont: UIFont?
  private var hardwareEventObserved = false
  private var lastTapTime: TimeInterval = -1

  private init(channel: FlutterMethodChannel, registrar: FlutterPluginRegistrar) {
    self.channel = channel
    self.registrar = registrar
    super.init()
    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.attachIfNeeded() }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.sampleObserver?.cancelActive()
      self?.toolSwitchBanner.hide(animated: false)
    }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/pencil", binaryMessenger: registrar.messenger())
    let instance = NotesPencilBridge(channel: channel, registrar: registrar)
    registrar.addMethodCallDelegate(instance, channel: channel)
    let samples = FlutterMethodChannel(
      name: "lightweight_notes/pencil_samples", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: samples)
    registrar.publish(instance)
    DispatchQueue.main.async { instance.attachIfNeeded() }
  }

  private func attachIfNeeded() {
    guard let view = registrar?.viewController?.view else { return }
    if attachedView === view { return }
    sampleObserver?.cancelActive()
    if let observer = sampleObserver { attachedView?.removeGestureRecognizer(observer) }
    history.advanceAttachment()
    let observer = NotesPencilSampleObserver(history: history)
    view.addGestureRecognizer(observer)
    sampleObserver = observer
    toolSwitchBanner.hide(animated: false)
    if let previous = interaction { attachedView?.removeInteraction(previous) }
    let pencil = UIPencilInteraction()
    pencil.delegate = self
    view.addInteraction(pencil)
    attachedView = view
    interaction = pencil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "claimStroke" || call.method == "previewStroke" || call.method == "takeStroke" || call.method == "discardStroke" {
      attachIfNeeded()
      result(history.handle(method: call.method, arguments: call.arguments))
      return
    }
    if call.method == "hideToolSwitch" {
      toolSwitchBanner.hide(animated: false)
      result(nil)
      return
    }
    if call.method == "showToolSwitch" {
      guard let request = NotesToolSwitchBanner.request(call.arguments),
            UIApplication.shared.applicationState == .active,
            let registrar = registrar, let host = registrar.viewController?.view else {
        result(false)
        return
      }
      if lucideFont == nil {
        lucideFont = NotesToolSwitchBanner.lucideFont(
          assetKey: registrar.lookupKey(forAsset: NotesToolSwitchBanner.asset))
      }
      guard let font = lucideFont else { result(false); return }
      result(toolSwitchBanner.show(in: host, glyph: request.glyph, label: request.label,
                                   dark: request.dark, font: font))
      return
    }
    guard call.method == "capabilities" else {
      result(FlutterMethodNotImplemented)
      return
    }
    attachIfNeeded()
    let preference = UIPencilInteraction.preferredTapAction
    let compatible = preference == .switchEraser
    result([
      "platformSupported": true,
      "doubleTap": compatible && attachedView != nil,
      "preferredAction": preferenceName(preference),
      "hardwareConfirmed": hardwareEventObserved,
      "reason": attachedView == nil ? "view_unavailable" :
        (!compatible ? "system_preference_is_not_eraser" :
          (hardwareEventObserved ? "hardware_event_observed" : "hardware_not_yet_observed"))
    ])
  }

  private func preferenceName(_ action: UIPencilPreferredAction) -> String {
    switch action {
    case .ignore: return "ignore"
    case .switchEraser: return "switchEraser"
    case .switchPrevious: return "switchPrevious"
    case .showColorPalette: return "showColorPalette"
    // Palette, ink and shortcut actions remain under system control.
    default: return "other"
    }
  }

  // Kept for devices running older iPadOS. It remains callable in newer SDKs.
  func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
    receiveTap()
  }

  @available(iOS 17.5, *)
  func pencilInteraction(_ interaction: UIPencilInteraction,
                         didReceiveTap tap: UIPencilInteraction.Tap) {
    receiveTap()
  }

  private func receiveTap() {
    hardwareEventObserved = true
    // Honor system disable/color/previous-tool settings; no silent override.
    guard UIPencilInteraction.preferredTapAction == .switchEraser else { return }
    let now = ProcessInfo.processInfo.systemUptime
    // Some OS/SDK combinations can route both compatibility callbacks.
    guard now - lastTapTime > 0.08 else { return }
    lastTapTime = now
    channel.invokeMethod("doubleTap", arguments: nil)
  }

  deinit {
    if let token = foregroundObserver { NotificationCenter.default.removeObserver(token) }
    if let token = backgroundObserver { NotificationCenter.default.removeObserver(token) }
    toolSwitchBanner.hide(animated: false)
    if let pencil = interaction { attachedView?.removeInteraction(pencil) }
    if let observer = sampleObserver { attachedView?.removeGestureRecognizer(observer) }
  }
}

/// Numeric copies only: no UITouch or process-local identity leaves this store.
final class NotesPencilHistoryStore {
  static let sampleLimit = 262144
  static let unclaimedLimit = 32
  struct Sample {
    let values: [Double]
    let estimated: Bool
  }
  private final class Stroke {
    let token: Int
    let epoch: Int
    let identity: UInt
    let downMicros: Int64
    var endMicros: Int64?
    var terminal: String?
    var claimed = false
    var overflow = false
    var incomplete = false
    var estimated = false
    var values: [Double] = []
    init(token: Int, epoch: Int, identity: UInt, downMicros: Int64) {
      self.token = token
      self.epoch = epoch
      self.identity = identity
      self.downMicros = downMicros
    }
  }
  private(set) var attachmentEpoch = 0
  private var nextToken = 0
  private var strokes: [Int: Stroke] = [:]

  func advanceAttachment() { attachmentEpoch += 1 }

  @discardableResult
  func begin(identity: UInt, downMicros: Int64, samples: [Sample]) -> Int {
    nextToken += 1
    let stroke = Stroke(token: nextToken, epoch: attachmentEpoch,
                        identity: identity, downMicros: downMicros)
    strokes[stroke.token] = stroke
    append(samples, to: stroke)
    return stroke.token
  }

  func append(token: Int, samples: [Sample]) {
    guard let stroke = strokes[token], stroke.terminal == nil else { return }
    append(samples, to: stroke)
  }

  private func append(_ samples: [Sample], to stroke: Stroke) {
    stroke.estimated = stroke.estimated || samples.contains { $0.estimated }
    guard !stroke.overflow, !stroke.incomplete else { return }
    guard samples.count <= Self.sampleLimit - stroke.values.count / 6 else {
      stroke.overflow = true
      stroke.values = []
      return
    }
    var previousTime = stroke.values.isEmpty ? nil : stroke.values[stroke.values.count - 4]
    for sample in samples {
      let values = sample.values
      guard values.count == 6, values.allSatisfy({ $0.isFinite }),
            (0...1).contains(values[3]), (0...Double.pi / 2).contains(values[4]),
            previousTime.map({ values[2] >= $0 }) ?? true else {
        stroke.incomplete = true
        stroke.values = []
        return
      }
      previousTime = values[2]
    }
    for sample in samples { stroke.values.append(contentsOf: sample.values) }
  }

  func finish(token: Int, endMicros: Int64, cancelled: Bool, samples: [Sample] = []) {
    guard let stroke = strokes[token], stroke.terminal == nil else { return }
    // Seal before copying the final batch; no subsequent callback may append.
    stroke.terminal = cancelled ? "cancelled" : "ended"
    stroke.endMicros = endMicros
    append(samples, to: stroke)
    trimUnclaimed()
  }

  private func trimUnclaimed() {
    let finished = strokes.values.filter { $0.terminal != nil && !$0.claimed }
      .sorted { $0.token < $1.token }
    for stroke in finished.prefix(max(0, finished.count - Self.unclaimedLimit)) {
      strokes.removeValue(forKey: stroke.token)
    }
  }

  private func unavailable(_ reason: String) -> [String: Any] {
    ["status": "unavailable", "reason": reason]
  }

  /// Codec integers only; bools, fractions and overflowing unsigned values fail.
  static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"]
            .contains(String(cString: number.objCType)),
          number.compare(NSNumber(value: Int64.max)) != .orderedDescending,
          number.compare(NSNumber(value: 0)) != .orderedAscending else { return nil }
    return number.int64Value
  }

  func handle(method: String, arguments: Any?) -> Any {
    guard let args = arguments as? [String: Any] else {
      return unavailable("invalid_arguments")
    }
    if method == "claimStroke" {
      guard let device = Self.integer(args["device"]), device > 0,
            let down = Self.integer(args["downMicros"]) else {
        return unavailable("invalid_arguments")
      }
      let matches = strokes.values.filter {
        $0.identity == UInt(device) && abs($0.downMicros - down) <= 1
      }
      guard matches.count == 1, let stroke = matches.first else {
        return unavailable(matches.isEmpty ? "identity_not_found" : "ambiguous_identity")
      }
      guard !stroke.claimed else { return unavailable("already_claimed") }
      stroke.claimed = true
      return ["status": "ok", "epoch": stroke.epoch, "token": stroke.token, "liveSamples": true]
    }
    guard method == "previewStroke" || method == "takeStroke" || method == "discardStroke",
          let epoch = Self.integer(args["epoch"]),
          let token = Self.integer(args["token"]), token > 0 else {
      return unavailable("invalid_arguments")
    }
    if method == "discardStroke" {
      if let stroke = strokes[Int(token)] {
        guard stroke.epoch == Int(epoch) else { return unavailable("epoch_mismatch") }
        // Removing the record releases all samples. The passive observer keeps
        // its active token until UIKit's terminal callback; append/finish then
        // ignore this missing token and cannot recreate the discarded record.
        strokes.removeValue(forKey: stroke.token)
      }
      return ["status": "ok", "epoch": Int(epoch), "token": Int(token)]
    }
    guard let stroke = strokes[Int(token)], stroke.epoch == Int(epoch) else {
      return unavailable("stroke_not_found")
    }
    guard stroke.claimed else { return unavailable("not_claimed") }
    if method == "previewStroke" {
      let count = stroke.values.count / 6
      guard !stroke.incomplete, !stroke.overflow,
            let offset = Self.integer(args["offset"]), offset <= Int64(count) else {
        return unavailable("invalid_preview_cursor")
      }
      let first = Int(offset), end = min(count, first + 1024)
      let bytes = stroke.values.withUnsafeBufferPointer { buffer -> Data in
        guard end > first, let base = buffer.baseAddress else { return Data() }
        return Data(bytes: base.advanced(by: first * 6),
                    count: (end - first) * 6 * MemoryLayout<Double>.stride)
      }
      // Non-consuming: sealing still returns the complete exact sample stream.
      return ["status": "ok", "epoch": stroke.epoch, "token": stroke.token,
              "offset": first, "more": end < count,
              "samples": FlutterStandardTypedData(float64: bytes)]
    }
    guard let terminal = stroke.terminal, let end = stroke.endMicros else {
      return unavailable("stroke_not_terminal")
    }
    strokes.removeValue(forKey: stroke.token)
    guard !stroke.overflow else { return unavailable("sample_limit_exceeded") }
    guard !stroke.incomplete else { return unavailable("invalid_samples") }
    let bytes = stroke.values.withUnsafeBytes { Data($0) }
    return ["status": "ok", "epoch": stroke.epoch, "token": stroke.token,
            "downMicros": stroke.downMicros, "endMicros": end, "terminal": terminal,
            "estimatedPropertiesPresent": stroke.estimated,
            "samples": FlutterStandardTypedData(float64: bytes),
            "sampleCount": stroke.values.count / 6]
  }
}

/// Observes the existing host without overlays, hit testing or gesture ownership.
final class NotesPencilSampleObserver: UIGestureRecognizer {
  private let history: NotesPencilHistoryStore
  private var active: [UInt: Int] = [:]

  init(history: NotesPencilHistoryStore) {
    self.history = history
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  /// Coalesced input already contains the main touch; never append it twice.
  static func batch<T>(coalesced: [T]?, main: T) -> [T] {
    guard let coalesced = coalesced, !coalesced.isEmpty else { return [main] }
    return coalesced
  }

  private func identity(_ touch: UITouch) -> UInt {
    UInt(bitPattern: Unmanaged.passUnretained(touch).toOpaque())
  }

  private func micros(_ touch: UITouch) -> Int64 { Int64(touch.timestamp * 1_000_000) }

  static func normalizedPressure(force: CGFloat, maximum: CGFloat) -> Double {
    guard force.isFinite, maximum.isFinite else { return .nan }
    let value = maximum > 0 ? Double(force / maximum) : 0.5
    guard value.isFinite else { return .nan }
    return min(1, max(0, value))
  }

  private func samples(_ touch: UITouch, event: UIEvent) -> [NotesPencilHistoryStore.Sample] {
    guard let host = view else { return [] }
    let scale = host.window?.screen.scale ?? host.contentScaleFactor
    return Self.batch(coalesced: event.coalescedTouches(for: touch), main: touch).map { sample in
      let position = sample.location(in: host)
      let pressure = Self.normalizedPressure(force: sample.force, maximum: sample.maximumPossibleForce)
      return NotesPencilHistoryStore.Sample(values: [
        Double(position.x * scale), Double(position.y * scale), Double(micros(sample)),
        Double(pressure), Double(.pi / 2 - sample.altitudeAngle),
        Double(sample.azimuthAngle(in: host) - .pi / 2),
      ], estimated: !sample.estimatedProperties.isEmpty)
    }
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches where touch.type == .pencil {
      let key = identity(touch)
      active[key] = history.begin(identity: key, downMicros: micros(touch),
                                  samples: samples(touch, event: event))
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      guard let token = active[identity(touch)] else { continue }
      history.append(token: token, samples: samples(touch, event: event))
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      guard let token = active.removeValue(forKey: identity(touch)) else { continue }
      history.finish(token: token, endMicros: micros(touch), cancelled: false,
                     samples: samples(touch, event: event))
    }
    if active.isEmpty { state = .failed }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      guard let token = active.removeValue(forKey: identity(touch)) else { continue }
      history.finish(token: token, endMicros: micros(touch), cancelled: true)
    }
    if active.isEmpty { state = .failed }
  }

  func cancelActive() {
    let end = Int64(ProcessInfo.processInfo.systemUptime * 1_000_000)
    for token in active.values { history.finish(token: token, endMicros: end, cancelled: true) }
    active.removeAll()
  }

  override func reset() {
    cancelActive()
    super.reset()
  }
}

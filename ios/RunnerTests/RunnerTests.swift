import CoreGraphics
import CoreText
import CoreImage
import Flutter
import Foundation
import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import Runner

extension RunnerTests {
  @MainActor
  func testScreenshotClipboardPreservesPNGAndRejectsEmptyReplacement() throws {
    let board = UIPasteboard.withUniqueName()
    defer { UIPasteboard.remove(withName: board.name) }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    func png(size: CGSize, color: UIColor) -> Data {
      UIGraphicsImageRenderer(size: size, format: format).pngData { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
    }
    func assertImage(_ bytes: Data, width: Int, height: Int, rgba expected: [UInt8]) throws {
      XCTAssertEqual(board.numberOfItems, 1)
      XCTAssertEqual(board.data(forPasteboardType: UTType.png.identifier), bytes)
      let decoded = try XCTUnwrap(board.image?.cgImage)
      XCTAssertEqual(decoded.width, width)
      XCTAssertEqual(decoded.height, height)
      var rgba = [UInt8](repeating: 0, count: 4)
      try rgba.withUnsafeMutableBytes { buffer in
        let context = try XCTUnwrap(CGContext(
          data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      }
      XCTAssertEqual(rgba, expected)
    }
    let firstPNG = png(size: CGSize(width: 7, height: 5), color: .blue)
    let secondPNG = png(size: CGSize(width: 11, height: 3), color: .red)
    XCTAssertNotEqual(firstPNG, secondPNG)
    var reply: Any?
    NotesFilesBridge.writeClipboard(["png": FlutterStandardTypedData(bytes: firstPNG)], to: board) {
      reply = $0
    }
    XCTAssertEqual(reply as? String, "ios:\(board.changeCount)")
    let firstRevision = board.changeCount
    try assertImage(firstPNG, width: 7, height: 5, rgba: [0, 0, 255, 255])
    NotesFilesBridge.writeClipboard(["png": FlutterStandardTypedData(bytes: secondPNG)], to: board) {
      reply = $0
    }
    XCTAssertGreaterThan(board.changeCount, firstRevision)
    XCTAssertEqual(reply as? String, "ios:\(board.changeCount)")
    let finalRevision = board.changeCount
    try assertImage(secondPNG, width: 11, height: 3, rgba: [255, 0, 0, 255])
    NotesFilesBridge.writeClipboard([:], to: board) { reply = $0 }
    XCTAssertEqual((reply as? FlutterError)?.code, "clipboard_empty")
    XCTAssertEqual(board.changeCount, finalRevision)
    try assertImage(secondPNG, width: 11, height: 3, rgba: [255, 0, 0, 255])
  }

  func testPDFSubstitutionHasChineseSystemFaceAndMetrics() {
    let ready = expectation(description: "Core Text provides the PDF fallback face")
    let call = FlutterMethodCall(methodName: "chineseTables", arguments: nil)
    NotesPdfFontsBridge().handle(call) { reply in
      defer { ready.fulfill() }
      guard let tables = reply as? [String: FlutterStandardTypedData] else {
        XCTFail("No system font with Chinese coverage")
        return
      }
      for tag in ["head", "hhea", "maxp", "hmtx", "name", "cmap"] {
        XCTAssertFalse(tables[tag]?.data.isEmpty ?? true, tag)
      }
      XCTAssertTrue(tables["CFF "] != nil || tables["CFF2"] != nil ||
        (tables["glyf"] != nil && tables["loca"] != nil))
    }
    wait(for: [ready], timeout: 10)
  }
}

// Numeric fixtures only. UIKit delivery and Flutter identity parity require an
// actual Pencil on iPad; these tests must be built/run with Xcode on macOS.
extension RunnerTests {
  func testLibraryNativeLiftRequiresMotionEvenAfterMenuHold() {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    var cancelled = false
    gate.invalidateSource = { cancelled = true }
    gate.begin(at: CGPoint(x: 100, y: 100), time: 10)
    gate.arm(id: "note", hold: 0, moveAfterHold: 0.225, slop: 12,
             mouse: false, now: 11)
    XCTAssertEqual(gate.state, .possible)
    XCTAssertNil(gate.readySourceID)
    gate.move(to: CGPoint(x: 112, y: 100), time: 11)
    XCTAssertNil(gate.readySourceID)
    gate.cancelSource() // Release without leaving the menu's dead zone.
    XCTAssertTrue(cancelled)
    XCTAssertNil(gate.readySourceID)
  }

  func testLibraryNativeLiftStartsOnlyAfterHoldAndMovement() {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    gate.begin(at: CGPoint(x: 100, y: 100), time: 10)
    gate.arm(id: "note", hold: 0, moveAfterHold: 0.225, slop: 12,
             mouse: false, now: 10.01)
    gate.move(to: CGPoint(x: 113, y: 100), time: 10.226)
    XCTAssertEqual(gate.readySourceID, "note")
    XCTAssertEqual(gate.state, .failed) // Releases UIKit's failure dependency.
    gate.disarm(id: "note")
    XCTAssertNil(gate.readySourceID)
  }

  func testLibraryEarlySwipeNeverBecomesALaterNativeLift() {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    var cancelled = false
    gate.invalidateSource = { cancelled = true }
    gate.begin(at: CGPoint(x: 100, y: 100), time: 10)
    gate.arm(id: "note", hold: 0, moveAfterHold: 0.225, slop: 12,
             mouse: false, now: 10.01)
    gate.move(to: CGPoint(x: 113, y: 100), time: 10.1)
    gate.move(to: CGPoint(x: 150, y: 100), time: 11)
    XCTAssertTrue(cancelled)
    XCTAssertNil(gate.readySourceID)
  }

  func testDelayedFlutterOfferUsesOriginalMovementTimestamp() {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    gate.begin(at: CGPoint(x: 100, y: 100), time: 10)
    gate.move(to: CGPoint(x: 113, y: 100), time: 10.1)
    gate.arm(id: "note", hold: 0, moveAfterHold: 0.225, slop: 12,
             mouse: false, now: 11)
    XCTAssertNil(gate.readySourceID)
    XCTAssertEqual(gate.state, .failed)
  }

  func testObjectStationaryExportKeepsItsOwnHoldPolicy() {
    let gate = NotesDragLiftGate(target: nil, action: nil)
    gate.begin(at: CGPoint(x: 100, y: 100), time: 10)
    gate.arm(id: "object", hold: 2, moveAfterHold: 0, slop: 8,
             mouse: false, now: 11)
    XCTAssertNil(gate.readySourceID)
    gate.move(to: CGPoint(x: 109, y: 100), time: 11.1)
    XCTAssertNil(gate.readySourceID)
    XCTAssertEqual(gate.state, .failed)
    let held = NotesDragLiftGate(target: nil, action: nil)
    held.begin(at: CGPoint(x: 100, y: 100), time: 10)
    held.arm(id: "object", hold: 2, moveAfterHold: 0, slop: 8,
             mouse: false, now: 12)
    XCTAssertEqual(held.readySourceID, "object")
  }

  func testMouseBypassesLibraryHoldButNotObjectExportHold() {
    let library = NotesDragLiftGate(target: nil, action: nil)
    library.begin(at: CGPoint(x: 100, y: 100), time: 10)
    library.arm(id: "note", hold: 0, moveAfterHold: 0.225, slop: 12,
                mouse: true, now: 10)
    XCTAssertEqual(library.readySourceID, "note")
    let object = NotesDragLiftGate(target: nil, action: nil)
    object.begin(at: CGPoint(x: 100, y: 100), time: 10)
    object.arm(id: "object", hold: 2, moveAfterHold: 0, slop: 8,
               mouse: true, now: 10)
    XCTAssertNil(object.readySourceID)
    object.disarm(id: "object")
    XCTAssertNil(object.readySourceID)
  }

  func testDragPreviewRetainsDarkAndWarmPaperWithoutAWhiteBacking() {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    for color in [UIColor(white: 0.08, alpha: 1),
                  UIColor(red: 0.8, green: 0.68, blue: 0.5, alpha: 1)] {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 90), format: format)
        .image { context in
          color.setFill()
          context.fill(CGRect(x: 4, y: 4, width: 56, height: 82))
        }
      let preview = NotesDragPreview(rect: CGRect(x: 10, y: 10, width: 140, height: 200),
        symbol: "doc", id: "preview", local: true, fileBacked: true,
        image: image, previewSize: CGSize(width: 64, height: 90),
        grab: CGPoint(x: 30, y: 30), hotspot: CGPoint(x: 20, y: 20))
      let view = preview.makeView() as! UIImageView
      XCTAssertTrue(view.image === image)
      XCTAssertEqual(view.backgroundColor, UIColor.clear)
      XCTAssertFalse(view.isOpaque)
      XCTAssertEqual(preview.parameters().backgroundColor, UIColor.clear)
      XCTAssertEqual(view.layer.cornerRadius, 4)
      XCTAssertTrue(view.layer.masksToBounds)
      XCTAssertEqual(preview.parameters().visiblePath?.bounds,
                     CGRect(origin: .zero, size: CGSize(width: 64, height: 90)))
    }
  }

  func testDragPreviewFallbackKeepsItsOwnSystemSurface() {
    let preview = NotesDragPreview(rect: CGRect(x: 10, y: 10, width: 140, height: 200),
      symbol: "doc", id: "fallback", local: true, fileBacked: true,
      image: nil, previewSize: .zero, grab: .zero, hotspot: .zero)
    XCTAssertEqual(preview.makeView().backgroundColor, UIColor.secondarySystemBackground)
    XCTAssertEqual(preview.makeView().layer.cornerRadius, 9)
    XCTAssertEqual(preview.parameters().backgroundColor, UIColor.clear)
  }

  private func pencilSample(_ micros: Int64, estimated: Bool = false)
    -> NotesPencilHistoryStore.Sample {
    NotesPencilHistoryStore.Sample(values: [12, 34, Double(micros), 0.6, 0.2, -0.4],
                                   estimated: estimated)
  }

  private func pencilResult(_ store: NotesPencilHistoryStore, _ method: String,
                            _ args: [String: Any]) throws -> [String: Any] {
    try XCTUnwrap(store.handle(method: method, arguments: args) as? [String: Any])
  }

  func testPreviewReadsOnlyNewSamplesWithoutConsumingFinalStroke() throws {
    let store = NotesPencilHistoryStore()
    let token = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    let args = ["epoch": 0, "token": token]
    _ = try pencilResult(store, "claimStroke", ["device": 123, "downMicros": 100])
    func preview(_ offset: Int) throws -> Data {
      let result = try pencilResult(store, "previewStroke",
                                    ["epoch": 0, "token": token, "offset": offset])
      XCTAssertEqual(result["status"] as? String, "ok")
      XCTAssertEqual(result["offset"] as? Int, offset)
      return try XCTUnwrap((result["samples"] as? FlutterStandardTypedData)?.data)
    }
    let a = try preview(0)
    XCTAssertEqual(a.count, 6 * MemoryLayout<Double>.stride)
    XCTAssertTrue(try preview(1).isEmpty)
    store.append(token: token, samples: [pencilSample(130), pencilSample(160)])
    let b = try preview(1)
    XCTAssertEqual(b.count, 12 * MemoryLayout<Double>.stride)
    store.finish(token: token, endMicros: 200, cancelled: false, samples: [pencilSample(200)])
    let c = try preview(3)
    let result = try pencilResult(store, "takeStroke", args)
    let sealed = try XCTUnwrap((result["samples"] as? FlutterStandardTypedData)?.data)
    XCTAssertEqual(a + b + c, sealed)
  }

  func testPencilHistoryMatchesIdentityAndTimeWithoutGuessing() throws {
    let store = NotesPencilHistoryStore()
    store.advanceAttachment()
    let token = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    for args in [["device": 456, "downMicros": 100], ["device": 123, "downMicros": 102]] {
      XCTAssertEqual(try pencilResult(store, "claimStroke", args)["status"] as? String,
                     "unavailable")
    }
    let claim = try pencilResult(store, "claimStroke", ["device": 123, "downMicros": 101])
    XCTAssertEqual(claim["status"] as? String, "ok")
    XCTAssertEqual(claim["epoch"] as? Int, 1)
    XCTAssertEqual(claim["token"] as? Int, token)
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 123, "downMicros": 100])
      ["reason"] as? String, "already_claimed")
    store.begin(identity: 999, downMicros: 200, samples: [])
    store.begin(identity: 999, downMicros: 201, samples: [])
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 999, "downMicros": 200])
      ["reason"] as? String, "ambiguous_identity")
  }

  func testPencilHistoryRequiresTerminalAndConsumesCompleteTypedDataOnce() throws {
    let store = NotesPencilHistoryStore()
    store.advanceAttachment()
    let token = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 123, "downMicros": 100])
    let args = ["epoch": 1, "token": token]
    XCTAssertEqual(try pencilResult(store, "takeStroke", args)["reason"] as? String,
                   "stroke_not_terminal")
    store.append(token: token, samples: [pencilSample(150, estimated: true)])
    store.finish(token: token, endMicros: 200, cancelled: false, samples: [pencilSample(200)])
    store.append(token: token, samples: [pencilSample(300)])
    let result = try pencilResult(store, "takeStroke", args)
    XCTAssertEqual(result["status"] as? String, "ok")
    XCTAssertEqual(result["terminal"] as? String, "ended")
    XCTAssertEqual(result["downMicros"] as? Int64, 100)
    XCTAssertEqual(result["endMicros"] as? Int64, 200)
    XCTAssertEqual(result["estimatedPropertiesPresent"] as? Bool, true)
    XCTAssertEqual(result["sampleCount"] as? Int, 3)
    let typed = try XCTUnwrap(result["samples"] as? FlutterStandardTypedData)
    XCTAssertEqual(typed.type, .float64)
    let expected = [100, 150, 200].flatMap { pencilSample(Int64($0)).values }
    XCTAssertEqual(typed.data, expected.withUnsafeBytes { Data($0) })
    XCTAssertEqual(try pencilResult(store, "takeStroke", args)["reason"] as? String,
                   "stroke_not_found")
  }

  func testPencilHistoryEpochMismatchDoesNotConsumeCancelledOldStroke() throws {
    let store = NotesPencilHistoryStore()
    store.advanceAttachment()
    let old = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 123, "downMicros": 100])
    store.finish(token: old, endMicros: 150, cancelled: true)
    store.advanceAttachment()
    let new = store.begin(identity: 123, downMicros: 200, samples: [])
    XCTAssertGreaterThan(new, old)
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 2, "token": old])
      ["status"] as? String, "unavailable")
    let result = try pencilResult(store, "takeStroke", ["epoch": 1, "token": old])
    XCTAssertEqual(result["epoch"] as? Int, 1)
    XCTAssertEqual(result["terminal"] as? String, "cancelled")
  }

  func testPencilHistoryOverflowReleasesSamplesAndStaysBoundToClaim() throws {
    let store = NotesPencilHistoryStore()
    let batch = [NotesPencilHistoryStore.Sample](repeating: pencilSample(100),
                                                count: NotesPencilHistoryStore.sampleLimit)
    let token = store.begin(identity: 123, downMicros: 100, samples: batch)
    store.append(token: token, samples: [pencilSample(101)])
    store.finish(token: token, endMicros: 200, cancelled: false)
    let claim = try pencilResult(store, "claimStroke", ["device": 123, "downMicros": 100])
    XCTAssertEqual(claim["token"] as? Int, token)
    let result = try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
    XCTAssertEqual(result["reason"] as? String, "sample_limit_exceeded")
    XCTAssertNil(result["samples"])
    XCTAssertNil(result["sampleCount"])
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
      ["reason"] as? String, "stroke_not_found")
    // The exact cap is valid; overflow must not be implemented as >= cap.
    let exact = store.begin(identity: 456, downMicros: 300, samples: batch)
    store.finish(token: exact, endMicros: 400, cancelled: false)
    _ = store.handle(method: "claimStroke", arguments: ["device": 456, "downMicros": 300])
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": exact])
      ["sampleCount"] as? Int, NotesPencilHistoryStore.sampleLimit)
  }

  func testPencilHistoryRetentionKeepsClaimedAndActiveRecords() throws {
    let store = NotesPencilHistoryStore()
    let claimed = store.begin(identity: 1, downMicros: 100, samples: [])
    _ = store.handle(method: "claimStroke", arguments: ["device": 1, "downMicros": 100])
    store.finish(token: claimed, endMicros: 101, cancelled: false)
    let active = store.begin(identity: 2, downMicros: 200, samples: [])
    for index in 0...NotesPencilHistoryStore.unclaimedLimit {
      let token = store.begin(identity: UInt(100 + index), downMicros: Int64(1000 + index), samples: [])
      store.finish(token: token, endMicros: Int64(2000 + index), cancelled: false)
    }
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 100, "downMicros": 1000])
      ["reason"] as? String, "identity_not_found")
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 101, "downMicros": 1001])
      ["status"] as? String, "ok")
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 2, "downMicros": 200])
      ["token"] as? Int, active)
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": claimed])
      ["status"] as? String, "ok")
  }

  func testPencilHistoryDiscardCancelledClaimIsIdempotent() throws {
    let store = NotesPencilHistoryStore()
    let token = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 123, "downMicros": 100])
    store.finish(token: token, endMicros: 200, cancelled: true)
    let args = ["epoch": 0, "token": token]
    for _ in 0..<2 {
      let discarded = try pencilResult(store, "discardStroke", args)
      XCTAssertEqual(discarded["status"] as? String, "ok")
      XCTAssertEqual(discarded["token"] as? Int, token)
      XCTAssertEqual(discarded["epoch"] as? Int, 0)
    }
    XCTAssertEqual(try pencilResult(store, "takeStroke", args)["reason"] as? String,
                   "stroke_not_found")
    XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 123, "downMicros": 100])
      ["reason"] as? String, "identity_not_found")
  }

  func testPencilHistoryRejectsMalformedNonfiniteAndOutOfRangeSamples() throws {
    let valid = pencilSample(100).values
    var invalid: [[Double]] = [[], Array(valid.dropLast()), valid + [0]]
    for column in 0..<6 {
      for value in [Double.nan, Double.infinity, -Double.infinity] {
        var values = valid
        values[column] = value
        invalid.append(values)
      }
    }
    for (column, value) in [(3, -0.01), (3, 1.01), (4, -0.01), (4, Double.pi / 2 + 0.01)] {
      var values = valid
      values[column] = value
      invalid.append(values)
    }
    for values in invalid {
      let store = NotesPencilHistoryStore()
      let token = store.begin(identity: 1, downMicros: 100, samples: [pencilSample(100)])
      _ = store.handle(method: "claimStroke", arguments: ["device": 1, "downMicros": 100])
      store.append(token: token, samples: [.init(values: values, estimated: false)])
      store.finish(token: token, endMicros: 200, cancelled: false, samples: [pencilSample(200)])
      let result = try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
      XCTAssertEqual(result["status"] as? String, "unavailable")
      XCTAssertEqual(result["reason"] as? String, "invalid_samples")
      XCTAssertNil(result["samples"])
      XCTAssertNil(result["sampleCount"])
    }
  }

  func testPencilHistoryRejectsBackwardTimeWithinAndAcrossBatches() throws {
    for batches in [[[100, 99]], [[100], [99]], [[100], [150, 149]]] {
      let store = NotesPencilHistoryStore()
      let token = store.begin(identity: 1, downMicros: 100, samples: [])
      _ = store.handle(method: "claimStroke", arguments: ["device": 1, "downMicros": 100])
      for batch in batches {
        store.append(token: token, samples: batch.map { pencilSample(Int64($0)) })
      }
      store.finish(token: token, endMicros: 200, cancelled: false)
      XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
        ["reason"] as? String, "invalid_samples")
    }
    let store = NotesPencilHistoryStore()
    var first = pencilSample(100).values
    first[3] = 0; first[4] = 0
    var last = pencilSample(100).values
    last[3] = 1; last[4] = Double.pi / 2
    let token = store.begin(identity: 1, downMicros: 100,
      samples: [.init(values: first, estimated: false)])
    store.finish(token: token, endMicros: 100, cancelled: false,
      samples: [.init(values: last, estimated: false)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 1, "downMicros": 100])
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
      ["sampleCount"] as? Int, 2)
  }

  @MainActor
  func testPencilObserverClampsFinitePressureAndPreservesNonfiniteFailure() {
    XCTAssertEqual(NotesPencilSampleObserver.normalizedPressure(force: -1, maximum: 2), 0)
    XCTAssertEqual(NotesPencilSampleObserver.normalizedPressure(force: 3, maximum: 2), 1)
    XCTAssertEqual(NotesPencilSampleObserver.normalizedPressure(force: 1, maximum: 2), 0.5)
    XCTAssertEqual(NotesPencilSampleObserver.normalizedPressure(force: 0, maximum: 0), 0.5)
    XCTAssertTrue(NotesPencilSampleObserver.normalizedPressure(force: .nan, maximum: 2).isNaN)
    XCTAssertTrue(NotesPencilSampleObserver.normalizedPressure(force: 1, maximum: .infinity).isNaN)
  }

  func testPencilHistoryDiscardActiveDoesNotReviveOrAffectNextToken() throws {
    let store = NotesPencilHistoryStore()
    let old = store.begin(identity: 123, downMicros: 100, samples: [pencilSample(100)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 123, "downMicros": 100])
    XCTAssertEqual(try pencilResult(store, "discardStroke", ["epoch": 0, "token": old])
      ["status"] as? String, "ok")
    let next = store.begin(identity: 123, downMicros: 300, samples: [pencilSample(300)])
    _ = store.handle(method: "claimStroke", arguments: ["device": 123, "downMicros": 300])
    XCTAssertGreaterThan(next, old)
    store.append(token: old, samples: [pencilSample(150)])
    store.finish(token: old, endMicros: 200, cancelled: false, samples: [pencilSample(200)])
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": old])
      ["reason"] as? String, "stroke_not_found")
    XCTAssertEqual(try pencilResult(store, "discardStroke", ["epoch": 0, "token": old])
      ["status"] as? String, "ok")
    // A wrong epoch must not discard a live record belonging to another attachment.
    XCTAssertEqual(try pencilResult(store, "discardStroke", ["epoch": 1, "token": next])
      ["reason"] as? String, "epoch_mismatch")
    store.finish(token: next, endMicros: 400, cancelled: false, samples: [pencilSample(400)])
    let result = try pencilResult(store, "takeStroke", ["epoch": 0, "token": next])
    XCTAssertEqual(result["status"] as? String, "ok")
    XCTAssertEqual(result["token"] as? Int, next)
    XCTAssertEqual(result["sampleCount"] as? Int, 2)
  }

  func testPencilHistoryRejectsInvalidArgumentsAndUnclaimedTake() throws {
    let store = NotesPencilHistoryStore()
    let invalidValues: [Any] = [true, -1, 1.5, Double.nan, Double.infinity, "1",
                                NSNumber(value: UInt64.max)]
    for value in invalidValues {
      XCTAssertNil(NotesPencilHistoryStore.integer(value))
      XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": value, "downMicros": 100])
        ["reason"] as? String, "invalid_arguments")
      XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": value])
        ["reason"] as? String, "invalid_arguments")
      XCTAssertEqual(try pencilResult(store, "claimStroke", ["device": 1, "downMicros": value])
        ["reason"] as? String, "invalid_arguments")
      XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": value, "token": 1])
        ["reason"] as? String, "invalid_arguments")
      XCTAssertEqual(try pencilResult(store, "discardStroke", ["epoch": 0, "token": value])
        ["reason"] as? String, "invalid_arguments")
      XCTAssertEqual(try pencilResult(store, "discardStroke", ["epoch": value, "token": 1])
        ["reason"] as? String, "invalid_arguments")
    }
    let token = store.begin(identity: 1, downMicros: 100, samples: [])
    store.finish(token: token, endMicros: 200, cancelled: false)
    XCTAssertEqual(try pencilResult(store, "takeStroke", ["epoch": 0, "token": token])
      ["reason"] as? String, "not_claimed")
    XCTAssertEqual(try pencilResult(store, "claimStroke", [:])["reason"] as? String,
                   "invalid_arguments")
    let noMap = try XCTUnwrap(store.handle(method: "takeStroke", arguments: nil) as? [String: Any])
    XCTAssertEqual(noMap["reason"] as? String, "invalid_arguments")
  }

  @MainActor
  func testPencilObserverIsPassiveAndCoalescedBatchDoesNotDuplicateMain() {
    let store = NotesPencilHistoryStore()
    let observer = NotesPencilSampleObserver(history: store)
    let other = UIGestureRecognizer()
    XCTAssertFalse(observer.cancelsTouchesInView)
    XCTAssertFalse(observer.delaysTouchesBegan)
    XCTAssertFalse(observer.delaysTouchesEnded)
    XCTAssertEqual(observer.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.pencil.rawValue)])
    XCTAssertFalse(observer.canPrevent(other))
    XCTAssertFalse(observer.canBePrevented(by: other))
    XCTAssertEqual(NotesPencilSampleObserver.batch(coalesced: [1, 2, 3], main: 3), [1, 2, 3])
    XCTAssertEqual(NotesPencilSampleObserver.batch(coalesced: [], main: 3), [3])
    XCTAssertEqual(NotesPencilSampleObserver.batch(coalesced: nil, main: 3), [3])
    let token = store.begin(identity: 1, downMicros: 100, samples: [])
    store.finish(token: token, endMicros: 200, cancelled: false)
    observer.reset()
    let claim = store.handle(method: "claimStroke", arguments: ["device": 1, "downMicros": 100])
      as? [String: Any]
    XCTAssertEqual(claim?["token"] as? Int, token)
  }
}

extension RunnerTests {
  @MainActor
  func testToolSwitchMaterialAncestorsStayOpaqueDuringReversal() throws {
    let host = UIViewController()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    window.rootViewController = host
    window.isHidden = false
    let banner = NotesToolSwitchBanner(frame: .zero)
    defer { banner.hide(animated: false); window.isHidden = true }
    XCTAssertTrue(banner.show(in: host.view, glyph: "A", label: "笔", dark: false,
                              font: .systemFont(ofSize: 26)))
    let material = try XCTUnwrap(banner.subviews.first as? UIVisualEffectView)
    func assertOpaqueAncestors() {
      var ancestor: UIView? = material
      while let view = ancestor {
        XCTAssertEqual(view.alpha, 1, accuracy: 0.001)
        if let layer = view.layer.presentation() {
          XCTAssertEqual(layer.opacity, 1, accuracy: 0.001)
        }
        ancestor = view.superview
      }
    }
    assertOpaqueAncestors()
    let entry = expectation(description: "Material entry keeps its ancestors opaque")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
      assertOpaqueAncestors()
      banner.hide(animated: true)
      assertOpaqueAncestors()
      entry.fulfill()
    }
    waitForExpectations(timeout: 1)
    let reversal = expectation(description: "Material exit and reversal keep ancestors opaque")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
      assertOpaqueAncestors()
      XCTAssertTrue(banner.show(in: host.view, glyph: "B", label: "橡皮", dark: true,
                                font: .systemFont(ofSize: 26)))
      assertOpaqueAncestors()
      reversal.fulfill()
    }
    waitForExpectations(timeout: 1)
    banner.hide(animated: false)
    XCTAssertEqual(banner.alpha, 1)
    XCTAssertEqual(material.alpha, 1)
    XCTAssertNil(banner.superview)
  }

  @MainActor
  func testToolSwitchBannerUpdatesOneIconAndUsesSafeArea() throws {
    let host = UIViewController()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    window.rootViewController = host
    window.isHidden = false
    host.additionalSafeAreaInsets = UIEdgeInsets(top: 40, left: 0, bottom: 0, right: 0)
    let banner = NotesToolSwitchBanner(frame: .zero)
    defer { banner.hide(animated: false); window.isHidden = true }
    XCTAssertTrue(banner.show(in: host.view, glyph: "A", label: "笔", dark: false,
                              font: .systemFont(ofSize: 26)))
    XCTAssertTrue(banner.show(in: host.view, glyph: "B", label: "橡皮", dark: true,
                              font: .systemFont(ofSize: 26)))
    host.view.layoutIfNeeded()
    XCTAssertEqual(host.view.subviews.filter { $0 is NotesToolSwitchBanner }.count, 1)
    XCTAssertEqual(banner.icon.text, "B")
    XCTAssertEqual(banner.icon.font.pointSize, 26)
    XCTAssertEqual(banner.accessibilityLabel, "橡皮")
    XCTAssertFalse(banner.isUserInteractionEnabled)
    XCTAssertEqual(banner.bounds.size, CGSize(width: 60, height: 52))
    XCTAssertEqual(banner.center.y - 26, host.view.safeAreaLayoutGuide.layoutFrame.minY + 8, accuracy: 0.1)
    XCTAssertEqual(banner.center.x, host.view.safeAreaLayoutGuide.layoutFrame.midX, accuracy: 0.1)
    banner.hide(animated: false)
    XCTAssertNil(banner.superview)
  }

  @MainActor
  func testToolSwitchNewTimerAndShowSurviveOldDismissal() {
    let host = UIViewController()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    window.rootViewController = host
    window.isHidden = false
    let banner = NotesToolSwitchBanner(frame: .zero)
    defer { banner.hide(animated: false); window.isHidden = true }
    XCTAssertTrue(banner.show(in: host.view, glyph: "A", label: "笔", dark: false,
      font: .systemFont(ofSize: 26), duration: 0.02))
    banner.hide(animated: true)
    XCTAssertTrue(banner.show(in: host.view, glyph: "B", label: "橡皮", dark: false,
      font: .systemFont(ofSize: 26), duration: 0.8))
    let oldDismissal = expectation(description: "Old animation and timer ignored")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
      XCTAssertNotNil(banner.superview)
      XCTAssertEqual(banner.icon.text, "B")
      oldDismissal.fulfill()
    }
    waitForExpectations(timeout: 1)
    let newDismissal = expectation(description: "New timer removes banner")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      XCTAssertNil(banner.superview)
      newDismissal.fulfill()
    }
    waitForExpectations(timeout: 2)
  }

  @MainActor
  func testToolSwitchRejectsDetachedHostAndClosesWhenHostDisappears() {
    let host = UIViewController()
    let banner = NotesToolSwitchBanner(frame: .zero)
    XCTAssertFalse(banner.show(in: host.view, glyph: "A", label: "笔", dark: false,
                               font: .systemFont(ofSize: 26)))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    window.rootViewController = host
    window.isHidden = false
    XCTAssertTrue(banner.show(in: host.view, glyph: "A", label: "笔", dark: false,
                              font: .systemFont(ofSize: 26)))
    host.view.removeFromSuperview()
    XCTAssertNil(banner.superview)
    window.isHidden = true
  }

  func testToolSwitchValidatesScalarLabelAndTheme() {
    XCTAssertNotNil(NotesToolSwitchBanner.request(["codePoint": 0xe123, "label": "笔", "dark": true]))
    for code in [NSNumber(value: -1), NSNumber(value: 0xD800), NSNumber(value: 0x110000),
                 NSNumber(value: 1.5), NSNumber(value: true), NSNumber(value: Double.nan)] {
      XCTAssertNil(NotesToolSwitchBanner.request(["codePoint": code, "label": "笔", "dark": true]))
    }
    for label in ["", "  ", "\n", String(repeating: "字", count: 81)] {
      XCTAssertNil(NotesToolSwitchBanner.request(["codePoint": 0xe123, "label": label, "dark": true]))
    }
    XCTAssertNil(NotesToolSwitchBanner.request(["codePoint": 0xe123, "label": "笔", "dark": 1]))
  }

  @MainActor
  func testToolSwitchLoadsPackagedLucideFontAndGlyph() throws {
    let key = FlutterDartProject.lookupKey(forAsset: NotesToolSwitchBanner.asset)
    let font = try XCTUnwrap(NotesToolSwitchBanner.lucideFont(assetKey: key))
    XCTAssertEqual(font.pointSize, 26)
    let ctFont = CTFontCreateWithName(font.fontName as CFString, 26, nil)
    // The current package's eraser code point; also retained by the editor UI.
    var character: UniChar = 57999
    var glyph: CGGlyph = 0
    XCTAssertTrue(CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1))
    XCTAssertNotEqual(glyph, 0)
    XCTAssertNil(NotesToolSwitchBanner.lucideFont(assetKey: "missing-font.ttf"))
  }
}

// The provider contract explicitly permits object-only sources (for example
// Photos), as well as data-only sources with no temporary file representation.
private final class ObjectOnlyDropProvider: NSItemProvider {
  let image: UIImage
  init(image: UIImage) { self.image = image; super.init() }
  override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool { false }
  override func canLoadObject(ofClass aClass: NSItemProviderReading.Type) -> Bool { true }
  override func loadObject(ofClass aClass: NSItemProviderReading.Type,
                          completionHandler: @escaping (NSItemProviderReading?, Error?) -> Void) -> Progress {
    completionHandler(image, nil)
    return Progress(totalUnitCount: 1)
  }
}

private final class DataOnlyDropProvider: NSItemProvider {
  let type: String
  let bytes: Data
  init(type: String, bytes: Data) { self.type = type; self.bytes = bytes; super.init() }
  override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool { typeIdentifier == type }
  override func canLoadObject(ofClass aClass: NSItemProviderReading.Type) -> Bool { false }
  override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String,
      completionHandler: @escaping (URL?, Error?) -> Void) -> Progress {
    completionHandler(nil, NSError(domain: "DataOnlyProvider", code: 1))
    return Progress(totalUnitCount: 1)
  }
  override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String,
      completionHandler: @escaping (Data?, Error?) -> Void) -> Progress {
    completionHandler(bytes, nil)
    return Progress(totalUnitCount: 1)
  }
}

private final class FileURLOnlyDropProvider: NSItemProvider {
  private var pending: NSItemProvider.CompletionHandler?
  override var registeredTypeIdentifiers: [String] { [UTType.fileURL.identifier] }
  override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
    typeIdentifier == UTType.fileURL.identifier
  }
  override func canLoadObject(ofClass aClass: NSItemProviderReading.Type) -> Bool { false }
  override func loadItem(forTypeIdentifier typeIdentifier: String,
                         options: [AnyHashable: Any]?,
                         completionHandler: NSItemProvider.CompletionHandler?) {
    pending = completionHandler
  }
  func complete(_ value: NSSecureCoding?, error: Error? = nil) {
    let callback = pending
    pending = nil
    callback?(value, error)
  }
}

/// Execute on macOS/Xcode (simulator or device). These tests are intentionally
/// native: Linux Flutter tests cannot prove CoreGraphics PDF composition.
final class RunnerTests: XCTestCase {
  func testPdfRotationCropAndOverlayUseDisplayCoordinates() throws {
    // Source CropBox has a non-zero origin and is smaller than MediaBox. Its
    // top-left/top-right/bottom-left/bottom-right colors are red/green/blue/yellow.
    let expectedByRotation: [[Int]] = [
      [0, 1, 2, 3], [2, 0, 3, 1], [3, 2, 1, 0], [1, 3, 0, 2],
    ]
    let colors = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]]
    let locations = [CGPoint(x: 50, y: 90), CGPoint(x: 150, y: 90),
                     CGPoint(x: 50, y: 30), CGPoint(x: 150, y: 30)]
    for (turn, rotation) in [0, 90, 180, 270].enumerated() {
      let arguments = compositionArguments(rotation: rotation)
      let sources = try XCTUnwrap(arguments["sources"] as? [String: FlutterStandardTypedData])
      let sourceData = try XCTUnwrap(sources["original"])
      let sourceDocument = try openPdf(sourceData.data)
      let sourcePage = try XCTUnwrap(sourceDocument.page(at: 1))
      XCTAssertEqual(sourcePage.getBoxRect(.mediaBox), CGRect(x: 40, y: 60, width: 200, height: 100))
      XCTAssertEqual(sourcePage.getBoxRect(.cropBox), CGRect(x: 50, y: 70, width: 180, height: 80))
      XCTAssertEqual(Int(sourcePage.rotationAngle), rotation)
      let matrix = try NotesFilesBridge.pdfSourceTransform(box: sourcePage.getBoxRect(.cropBox),
        rotation: rotation, outputSize: CGSize(width: 200, height: 120), crop: [0.25, 0.25, 0.5, 0.5])
      let diagnostic = XCTAttachment(string: "rotation=\(rotation), matrix=\(matrix), " +
        "cropBox=\(sourcePage.getBoxRect(.cropBox)), mediaBox=\(sourcePage.getBoxRect(.mediaBox))")
      diagnostic.name = "source-geometry-rotation-\(rotation)"
      diagnostic.lifetime = .deleteOnSuccess
      add(diagnostic)
      let data = try NotesFilesBridge.composePdf(arguments)
      attachPdfOnFailure(data, name: "center-crop-rotation-\(rotation)")
      let document = try openPdf(data)
      XCTAssertEqual(document.numberOfPages, 1)
      let page = try XCTUnwrap(document.page(at: 1))
      XCTAssertEqual(page.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 200, height: 120))
      for (quadrant, location) in locations.enumerated() {
        let actual = try sample(page, at: location)
        let expected = colors[expectedByRotation[turn][quadrant]]
        for channel in 0..<3 {
          XCTAssertEqual(actual[channel], Double(expected[channel]), accuracy: 6,
                         "rotation=\(rotation), quadrant=\(quadrant), channel=\(channel)")
        }
      }
      // Overlay coordinates must stay fixed while only the source rotates.
      let overlayPixel = try sample(page, at: CGPoint(x: 20, y: 20))
      XCTAssertTrue(overlayPixel.allSatisfy { $0 < 8 }, "overlay moved at rotation \(rotation)")
    }
  }

  func testPdfAsymmetricEdgeCropsUseRotatedDisplayCoordinates() throws {
    // Entire crops are within one displayed quadrant. A centered crop, a
    // crop applied before /Rotate, or a top/bottom inversion gives a different
    // color. Both source and overlay still go through the real PDF pipeline.
    let crops: [[Double]] = [[0.05, 0.10, 0.30, 0.35], [0.60, 0.65, 0.35, 0.30]]
    let expectedByRotation = [[0, 3], [2, 1], [3, 0], [1, 2]]
    let colors = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]]
    for (turn, rotation) in [0, 90, 180, 270].enumerated() {
      for (cropIndex, crop) in crops.enumerated() {
        let data = try NotesFilesBridge.composePdf(compositionArguments(rotation: rotation, crop: crop))
        attachPdfOnFailure(data, name: "edge-crop-\(cropIndex)-rotation-\(rotation)")
        let document = try openPdf(data)
        let page = try XCTUnwrap(document.page(at: 1))
        let expected = colors[expectedByRotation[turn][cropIndex]]
        for location in [CGPoint(x: 50, y: 90), CGPoint(x: 150, y: 90),
                         CGPoint(x: 50, y: 30), CGPoint(x: 150, y: 30)] {
          let actual = try sample(page, at: location)
          for channel in 0..<3 {
            XCTAssertEqual(actual[channel], Double(expected[channel]), accuracy: 6,
              "rotation=\(rotation), crop=\(cropIndex), point=\(location), channel=\(channel)")
          }
        }
        let overlayPixel = try sample(page, at: CGPoint(x: 20, y: 20))
        XCTAssertTrue(overlayPixel.allSatisfy { $0 < 8 }, "overlay moved at rotation \(rotation)")
      }
    }
  }

  func testPdfSourceTransformMapsRawCornersIntoDisplayCrop() throws {
    let box = CGRect(x: 50, y: 70, width: 180, height: 80)
    let rawCorners = [CGPoint(x: 50, y: 150), CGPoint(x: 230, y: 150),
                      CGPoint(x: 50, y: 70), CGPoint(x: 230, y: 70)]
    // 240/.6 = 400 and 150/.5 = 300. The full oriented page starts at
    // (-.1*400, -(1-.2-.5)*300), independent of the source page origin.
    let displayCorners = [CGPoint(x: -40, y: 210), CGPoint(x: 360, y: 210),
                          CGPoint(x: -40, y: -90), CGPoint(x: 360, y: -90)]
    let cornerOrder = [[0, 1, 2, 3], [1, 3, 0, 2], [3, 2, 1, 0], [2, 0, 3, 1]]
    for (rotation, turn) in [(0, 0), (90, 1), (180, 2), (270, 3), (-90, 3), (450, 1)] {
      let transform = try NotesFilesBridge.pdfSourceTransform(box: box, rotation: rotation,
        outputSize: CGSize(width: 240, height: 150), crop: [0.1, 0.2, 0.6, 0.5])
      for (index, raw) in rawCorners.enumerated() {
        let actual = raw.applying(transform)
        let expected = displayCorners[cornerOrder[turn][index]]
        XCTAssertEqual(actual.x, expected.x, accuracy: 1e-9, "rotation=\(rotation), corner=\(index)")
        XCTAssertEqual(actual.y, expected.y, accuracy: 1e-9, "rotation=\(rotation), corner=\(index)")
      }
    }
  }

  func testPdfSourceTransformRejectsInvalidCoordinates() throws {
    let size = CGSize(width: 240, height: 150)
    let box = CGRect(x: 50, y: 70, width: 180, height: 80)
    XCTAssertThrowsError(try NotesFilesBridge.pdfSourceTransform(box: .null, rotation: 0,
      outputSize: size, crop: [0, 0, 1, 1]))
    XCTAssertThrowsError(try NotesFilesBridge.pdfSourceTransform(box: box, rotation: 45,
      outputSize: size, crop: [0, 0, 1, 1]))
    XCTAssertThrowsError(try NotesFilesBridge.pdfSourceTransform(box: box, rotation: 0,
      outputSize: .zero, crop: [0, 0, 1, 1]))
    let invalidCrops: [[CGFloat]] = [[], [0, 0, 0, 1], [0, 0, .nan, 1], [0.8, 0, 0.5, 1]]
    for crop in invalidCrops {
      XCTAssertThrowsError(try NotesFilesBridge.pdfSourceTransform(box: box, rotation: 0,
        outputSize: size, crop: crop))
    }
  }

  func testPdfCompositionRejectsInvalidGeometryBeforeDrawing() throws {
    var arguments = compositionArguments()
    let cases: [[String: Any]] = [
      ["width": NSNumber(value: Double.nan)],
      ["height": -1],
      ["sourcePage": 0.5],
      ["sourcePage": 1],
      ["sourcePage": NSNumber(value: Double.infinity)],
      ["crop": [0.0, 0.0, 1e-10, 1.0]],
      ["crop": [0.8, 0.0, 0.5, 1.0]],
    ]
    for overrides in cases {
      // Reset so each assertion isolates one invalid input.
      var page = try XCTUnwrap((compositionArguments()["pages"] as? [[String: Any]])?.first)
      page.merge(overrides) { _, replacement in replacement }
      arguments["pages"] = [page]
      XCTAssertThrowsError(try NotesFilesBridge.composePdf(arguments), "accepted \(overrides)")
    }
  }

  func testPdfCompositionRejectsMismatchedOverlayPageCount() throws {
    var arguments = compositionArguments()
    let page = try XCTUnwrap((arguments["pages"] as? [[String: Any]])?.first)
    arguments["pages"] = [page, page]
    XCTAssertThrowsError(try NotesFilesBridge.composePdf(arguments))
  }

  private func compositionArguments(rotation: Int = 0,
                                    crop: [Double] = [0.25, 0.25, 0.5, 0.5]) -> [String: Any] {
    let source = makePdf(
      mediaBox: "40 60 240 160", cropBox: "50 70 230 150", rotation: rotation,
      content: "1 0 0 rg 50 110 90 40 re f\n0 1 0 rg 140 110 90 40 re f\n" +
               "0 0 1 rg 50 70 90 40 re f\n1 1 0 rg 140 70 90 40 re f\n")
    let overlay = makePdf(mediaBox: "0 0 200 120", content: "0 0 0 rg 15 15 10 10 re f\n")
    return [
      "overlay": FlutterStandardTypedData(bytes: overlay),
      "sources": ["original": FlutterStandardTypedData(bytes: source)],
      "pages": [["width": 200.0, "height": 120.0, "sourceId": "original",
                 "sourcePage": 0, "backgroundColor": NSNumber(value: UInt32.max),
                 "crop": crop] as [String: Any]],
    ]
  }

  private func attachPdfOnFailure(_ data: Data, name: String) {
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
    attachment.name = name
    attachment.lifetime = .deleteOnSuccess
    add(attachment)
  }

  /// Tiny independent PDF fixture with explicit /Rotate and page boxes. A
  /// generated Quartz PDF would otherwise hide these edge cases in the CTM.
  private func makePdf(mediaBox: String, cropBox: String? = nil,
                       rotation: Int = 0, content: String) -> Data {
    let crop = cropBox.map { "/CropBox [\($0)]" } ?? ""
    let objects = [
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [\(mediaBox)] \(crop) " +
        "/Rotate \(rotation) /Resources << >> /Contents 4 0 R >>",
      "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream",
    ]
    var result = "%PDF-1.4\n"
    var offsets: [Int] = []
    for (index, object) in objects.enumerated() {
      offsets.append(result.utf8.count)
      result += "\(index + 1) 0 obj\n\(object)\nendobj\n"
    }
    let start = result.utf8.count
    result += "xref\n0 5\n0000000000 65535 f \n"
    for offset in offsets {
      let digits = String(offset)
      result += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
    }
    result += "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
    return Data(result.utf8)
  }

  private func openPdf(_ data: Data) throws -> CGPDFDocument {
    let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
    return try XCTUnwrap(CGPDFDocument(provider))
  }

  private func sample(_ page: CGPDFPage, at point: CGPoint) throws -> [Double] {
    // A one-pixel translated context avoids assumptions about bitmap row order.
    var rgba = [UInt8](repeating: 255, count: 4)
    try rgba.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(CGContext(
        data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setShouldAntialias(false)
      context.translateBy(x: -point.x, y: -point.y)
      context.drawPDFPage(page)
    }
    return rgba.prefix(3).map { Double($0) }
  }
}

// UIKit alert contract tests. These require Xcode; Dart channel mocks do not
// prove UIKit presentation or native compilation.
extension RunnerTests {
  @MainActor
  func testNativeTextAlertValidationAndCompletionOnce() {
    var values: [Any?] = []
    let request = NotesNativeAlert(kind: "text", title: "重命名", body: "", action: "确定",
      cancel: "取消", value: "  ", hint: "名称") { values.append($0) }
    XCTAssertEqual(request.alert.preferredStyle, .alert)
    XCTAssertEqual(request.alert.actions.map { $0.title ?? "" }, ["取消", "确定"])
    XCTAssertEqual(request.alert.actions.first?.style, .cancel)
    XCTAssertEqual(request.alert.textFields?.first?.placeholder, "名称")
    XCTAssertFalse(request.acceptAction.isEnabled)
    request.accept()
    XCTAssertEqual(values.count, 0)
    request.alert.textFields?.first?.text = " 新名称 \n"
    request.textChanged()
    XCTAssertTrue(request.acceptAction.isEnabled)
    request.accept()
    request.finish(nil)
    XCTAssertEqual(values.count, 1)
    XCTAssertEqual(values[0] as? String, "新名称")
  }

  @MainActor
  func testNativeTextAlertPresentationEditingAndReturn() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.first)
    let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene)
    let presenter = UIViewController()
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    presenter.loadViewIfNeeded()
    defer {
      presenter.presentedViewController?.dismiss(animated: false)
      window.isHidden = true
      previousKeyWindow?.makeKeyAndVisible()
    }
    let done = expectation(description: "Native text alert dismissed and completed")
    var values: [String] = []
    let request = NotesNativeAlert(kind: "text", title: "新建文件夹", body: "",
      action: "确定", cancel: "取消", value: "", hint: "文件夹名称") { value in
        if let name = value as? String { values.append(name) }
        done.fulfill()
      }
    // Use the production presentation entry point: assigning the alert's
    // internal presentationController.delegate aborts on supported iPads.
    request.present(from: presenter, animated: false)
    request.alert.view.layoutIfNeeded()
    XCTAssertNotNil(request.alert.presentingViewController)
    let field = try XCTUnwrap(request.alert.textFields?.first)
    XCTAssertTrue(field.becomeFirstResponder())
    XCTAssertFalse(request.acceptAction.isEnabled)
    field.text = "  课堂资料  "
    field.sendActions(for: .editingChanged)
    XCTAssertTrue(request.acceptAction.isEnabled)
    XCTAssertTrue(request.textFieldShouldReturn(field))
    waitForExpectations(timeout: 3)
    XCTAssertEqual(values, ["课堂资料"])
    XCTAssertNil(request.alert.presentingViewController)
  }

  @MainActor
  func testNativeConfirmCancellationNeverAccepts() {
    var called = false
    var result: Any? = true
    let request = NotesNativeAlert(kind: "confirm", title: "确认", body: "正文", action: "继续",
      cancel: "取消", value: "", hint: "") { value in called = true; result = value }
    XCTAssertNil(request.alert.textFields)
    XCTAssertEqual(request.alert.message, "正文")
    request.finish(nil)
    request.accept()
    XCTAssertTrue(called)
    XCTAssertNil(result)
  }

  @MainActor
  func testNativeConfirmUsesExplicitDestructiveStyle() {
    for destructive in [false, true] {
      let request = NotesNativeAlert(kind: "confirm", title: "确认", body: "正文",
        action: "删除", cancel: "取消", value: "", hint: "", destructive: destructive) { _ in }
      XCTAssertEqual(request.acceptAction.style, destructive ? .destructive : .default)
      XCTAssertEqual(request.alert.actions.first?.style, .cancel)
    }
  }
}

extension RunnerTests {
  @MainActor
  func testNativeAlertCancellationPreventsLateAccept() {
    var values: [Any?] = []
    let request = NotesNativeAlert(kind: "confirm", title: "", body: "", action: "OK", cancel: "Cancel", value: "", hint: "") { values.append($0) }
    request.cancel()
    request.accept()
    request.finish(true)
    XCTAssertEqual(values.count, 1)
    XCTAssertNil(values[0])
  }
}

extension RunnerTests {
  @MainActor
  private func dropImage() -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    return UIGraphicsImageRenderer(size: CGSize(width: 32, height: 18), format: format).image { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
    }
  }

  @MainActor
  func testNativeDropAcceptsObjectOnlyImageAtFullPixelSize() throws {
    let image = dropImage()
    let provider = ObjectOnlyDropProvider(image: image)
    XCTAssertTrue(NotesDropContent.canLoad(provider))
    let done = expectation(description: "UIKit image provider decoded")
    NotesDropContent.load(provider) { result in
      defer { done.fulfill() }
      do {
        guard case .image(let data) = try result.get() else {
          XCTFail("Expected image payload"); return
        }
        let decoded = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(decoded.cgImage?.width, 64)
        XCTAssertEqual(decoded.cgImage?.height, 36)
        XCTAssertEqual(decoded.imageOrientation, .up)
      } catch { XCTFail("\(error)") }
    }
    waitForExpectations(timeout: 3)
  }

  @MainActor
  func testNativeDropAcceptsDataOnlyImagesWithoutReencoding() throws {
    let image = dropImage()
    for (kind, bytes) in [(UTType.png.identifier, try XCTUnwrap(image.pngData())),
                          (UTType.jpeg.identifier, try XCTUnwrap(image.jpegData(compressionQuality: 0.9)))] {
      let provider = DataOnlyDropProvider(type: kind, bytes: bytes)
      XCTAssertTrue(NotesDropContent.canLoad(provider))
      let done = expectation(description: "In-memory \(kind) decoded")
      NotesDropContent.load(provider) { result in
        defer { done.fulfill() }
        do {
          guard case .image(let received) = try result.get() else {
            XCTFail("Expected encoded image"); return
          }
          XCTAssertEqual(received, bytes)
        } catch { XCTFail("\(error)") }
      }
      waitForExpectations(timeout: 3)
    }
  }

  @MainActor
  func testNativeDropReadsFileProviderWithoutChangingBytes() throws {
    let bytes = try XCTUnwrap(dropImage().pngData())
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let provider = NSItemProvider()
    provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
      fileOptions: [], visibility: .all) { finish in
        finish(url, false, nil)
        return nil
      }
    let done = expectation(description: "File image decoded")
    NotesDropContent.load(provider) { result in
      defer { done.fulfill() }
      do {
        guard case .image(let received) = try result.get() else {
          XCTFail("Expected file bytes"); return
        }
        XCTAssertEqual(received, bytes)
      } catch { XCTFail("\(error)") }
    }
    waitForExpectations(timeout: 3)
  }

  func testNativeDropTextAndUnsupportedProviders() {
    let unsupported = NSItemProvider()
    XCTAssertFalse(NotesDropContent.canLoad(unsupported))
    NotesDropContent.load(unsupported) { result in
      if case .success = result { XCTFail("Unsupported provider accepted") }
    }
    for text in ["课堂文字", " ", String(repeating: "字", count: 100001)] {
      let provider = DataOnlyDropProvider(type: UTType.utf8PlainText.identifier, bytes: Data(text.utf8))
      XCTAssertTrue(NotesDropContent.canLoad(provider))
      NotesDropContent.load(provider) { result in
        if text == "课堂文字" {
          guard case .success(.text(let actual)) = result else {
            XCTFail("Expected text"); return
          }
          XCTAssertEqual(actual, text)
        } else if case .success = result { XCTFail("Invalid text accepted") }
      }
    }
  }

  @MainActor
  func testLibraryDropAcceptsNoteAndPDFFileProvidersOnlyOnLibraryRoute() throws {
    let bytes = Data("original file contents".utf8)
    for (type, ext) in [(NotesDropContent.noteType, "dlnote"), (UTType.pdf.identifier, "pdf")] {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
      try bytes.write(to: url)
      defer { try? FileManager.default.removeItem(at: url) }
      let provider = NSItemProvider()
      provider.suggestedName = "课程"
      provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { complete in
        complete(url, false, nil)
        return nil
      }
      XCTAssertFalse(NotesDropContent.canLoad(provider))
      XCTAssertTrue(NotesDropContent.canLoad(provider, documents: true))
      let done = expectation(description: "Document file loaded")
      NotesDropContent.load(provider, documents: true) { result in
        defer { done.fulfill() }
        guard case .success(.document(let name, let received)) = result else {
          XCTFail("Expected document file"); return
        }
        XCTAssertEqual(name, "课程." + ext)
        XCTAssertEqual(received, bytes)
      }
      waitForExpectations(timeout: 3)
    }
  }

  func testLibraryDocumentBudgetIsReservedBeforeRead() {
    let batch = NotesDropBatch(count: 2)
    XCTAssertTrue(batch.reserveDocumentBytes(NotesDropContent.maxDocumentBytes - 1))
    XCTAssertFalse(batch.reserveDocumentBytes(2))
    XCTAssertTrue(batch.reserveDocumentBytes(1))
  }

  func testGenericFileURLDropReturnsProgressAndOriginalDocumentBytes() throws {
    let bytes = Data("original PDF provider bytes".utf8)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let provider = FileURLOnlyDropProvider()
    XCTAssertTrue(NotesDropContent.canLoad(provider, pdf: true))
    var received: Data?
    let operation = try XCTUnwrap(NotesDropContent.load(provider, pdf: true) { result in
      guard case .success(.document(let name, let data)) = result else {
        XCTFail("Expected generic file URL document"); return
      }
      XCTAssertEqual(name, url.lastPathComponent)
      received = data
    })
    XCTAssertEqual(operation.completedUnitCount, 0)
    provider.complete(url as NSURL)
    XCTAssertEqual(received, bytes)
    XCTAssertEqual(operation.completedUnitCount, 1)
  }

  func testCancelledGenericFileURLDropDoesNotReadOrComplete() throws {
    let provider = FileURLOnlyDropProvider()
    var reserved = false, completed = false
    let operation = try XCTUnwrap(NotesDropContent.load(provider, documents: true,
      reserveDocumentBytes: { _ in reserved = true; return true }) { _ in completed = true })
    operation.cancel()
    provider.complete(URL(fileURLWithPath: "/missing-cancelled-drop.pdf") as NSURL)
    XCTAssertTrue(operation.isCancelled)
    XCTAssertFalse(reserved)
    XCTAssertFalse(completed)
  }

  func testGenericFileURLDropRejectsRemoteURLAndCompletesProgress() throws {
    let provider = FileURLOnlyDropProvider()
    var failed = false
    let operation = try XCTUnwrap(NotesDropContent.load(provider, documents: true) { result in
      if case .failure = result { failed = true }
    })
    provider.complete(try XCTUnwrap(URL(string: "https://example.invalid/note.pdf")) as NSURL)
    XCTAssertTrue(failed)
    XCTAssertEqual(operation.completedUnitCount, 1)
  }

  func testNativeDropRejectsOversizeAndEmptyData() {
    for bytes in [Data(), Data(repeating: 0, count: NotesDropContent.maxImageBytes + 1)] {
      let provider = DataOnlyDropProvider(type: UTType.png.identifier, bytes: bytes)
      NotesDropContent.load(provider) { result in
        if case .success = result { XCTFail("Invalid image size accepted") }
      }
    }
  }

  @MainActor
  func testNativeDropRejectsPixelBudgetBeforeRendering() {
    XCTAssertThrowsError(try NotesDropContent.pngBytes(UIImage()))
    let oversized = UIImage(ciImage: CIImage(color: .red).cropped(to:
      CGRect(x: 0, y: 0, width: 6001, height: 4000)))
    XCTAssertThrowsError(try NotesDropContent.pngBytes(oversized))
  }

  @MainActor
  func testNativeDropCancellationBeforeQueuedEncodingDoesNotComplete() {
    let provider = ObjectOnlyDropProvider(image: dropImage())
    let result = expectation(description: "Cancelled image must not complete")
    result.isInverted = true
    let operation = NotesDropContent.load(provider) { _ in result.fulfill() }
    operation?.cancel()
    waitForExpectations(timeout: 0.1)
  }

  func testNativeDropBatchWaitsForAcceptanceAndPreservesProviderOrder() {
    let batch = NotesDropBatch(count: 2)
    XCTAssertNil(batch.receive(.success(.text("second")), at: 1))
    XCTAssertNil(batch.receive(.success(.text("first")), at: 0))
    guard case .success(let contents)? = batch.accept(true) else {
      XCTFail("Accepted complete batch did not finish"); return
    }
    let texts = contents.compactMap { content -> String? in
      if case .text(let text) = content { return text }; return nil
    }
    XCTAssertEqual(texts, ["first", "second"])
    XCTAssertNil(batch.accept(true))
    XCTAssertNil(batch.receive(.success(.text("late")), at: 0))
  }

  func testNativeDropBatchAcceptsBeforeLoadAndIgnoresDuplicateCallbacks() {
    let batch = NotesDropBatch(count: 2)
    XCTAssertNil(batch.accept(true))
    XCTAssertNil(batch.receive(.success(.text("one")), at: 0))
    XCTAssertNil(batch.receive(.success(.text("duplicate")), at: 0))
    guard case .success(let contents)? = batch.receive(.success(.text("two")), at: 1) else {
      XCTFail("Batch should wait for both distinct items"); return
    }
    XCTAssertEqual(contents.count, 2)
  }

  func testNativeDropBatchRejectsFailureWithoutPartialSuccess() {
    let batch = NotesDropBatch(count: 2)
    XCTAssertNil(batch.receive(.success(.text("valid")), at: 0))
    let error = NSError(domain: "ProviderFixture", code: 7)
    XCTAssertNil(batch.receive(.failure(error), at: 1))
    guard case .failure(let actual)? = batch.accept(true) else {
      XCTFail("Provider failure must reject entire batch"); return
    }
    XCTAssertEqual((actual as NSError).code, 7)
    XCTAssertNil(batch.receive(.success(.text("late")), at: 1))
  }

  func testNativeDropBatchRejectedOrInvalidatedNeverPublishesLateResults() {
    let rejected = NotesDropBatch(count: 1)
    guard case .rejected? = rejected.accept(false) else {
      XCTFail("Dart rejection must terminate batch"); return
    }
    XCTAssertNil(rejected.receive(.success(.text("late")), at: 0))
    let cancelled = NotesDropBatch(count: 1)
    cancelled.cancel()
    XCTAssertNil(cancelled.accept(true))
    XCTAssertNil(cancelled.receive(.success(.text("late")), at: 0))
  }

  func testNativeDropBatchAllows32MiBAndRejectsAnythingBeyondIt() {
    let data = Data(repeating: 0, count: 16 * 1024 * 1024)
    let exact = NotesDropBatch(count: 2)
    XCTAssertNil(exact.accept(true))
    XCTAssertNil(exact.receive(.success(.image(data)), at: 0))
    guard case .success? = exact.receive(.success(.image(data)), at: 1) else {
      XCTFail("32 MiB should remain valid"); return
    }
    let over = NotesDropBatch(count: 3)
    XCTAssertNil(over.accept(true))
    XCTAssertNil(over.receive(.success(.image(data)), at: 0))
    XCTAssertNil(over.receive(.success(.image(data)), at: 1))
    guard case .failure? = over.receive(.success(.image(Data([1]))), at: 2) else {
      XCTFail("32 MiB plus one byte must fail"); return
    }
  }
}

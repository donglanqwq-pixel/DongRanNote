import CoreText
import Foundation
import Flutter

/// Ask Core Text for the selected face, including fonts in Apple's shared
/// collections that have no file URL accessible to the app.
final class NotesPdfFontsBridge: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/pdf_fonts", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NotesPdfFontsBridge(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "chineseTables" else {
      result(FlutterMethodNotImplemented)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let tables = autoreleasepool { Self.chineseTables() }
      DispatchQueue.main.async { result(tables) }
    }
  }

  private static func chineseTables() -> [String: FlutterStandardTypedData]? {
    let tags = [
      "head", "hhea", "hmtx", "maxp", "cmap", "name", "OS/2", "post",
      "glyf", "loca", "cvt ", "prep", "fpgm", "gasp", "CFF ", "CFF2",
      "VORG", "vhea", "vmtx", "fvar", "avar", "STAT", "HVAR", "VVAR", "gvar"
    ]
    for name in ["SongtiSC-Regular", "PingFangSC-Regular", "STHeitiSC-Light"] {
      let font = CTFontCreateWithNameAndOptions(
        name as CFString, 12, nil, [.preventAutoDownload])
      // An unavailable face can resolve to an unrelated Latin font.
      var character: UniChar = 0x4e2d
      var glyph: CGGlyph = 0
      guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1), glyph != 0 else {
        continue
      }
      var tables: [String: FlutterStandardTypedData] = [:]
      for tag in tags {
        let key = tag.utf8.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        if let table = CTFontCopyTable(font, key, []) {
          tables[tag] = FlutterStandardTypedData(bytes: table as Data)
        }
      }
      guard tags.prefix(6).allSatisfy({ tables[$0] != nil }) else { continue }
      if tables["CFF "] != nil || tables["CFF2"] != nil ||
          (tables["glyf"] != nil && tables["loca"] != nil) {
        return tables
      }
    }
    return nil
  }
}

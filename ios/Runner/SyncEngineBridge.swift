import Darwin
import Flutter
import Foundation

/// One scope for the original Dart actor, using only the public SDK C ABI.
/// Resolve the same statically linked entry points used by Dart FFI.
final class NotesSyncEngineBridge: NSObject, FlutterPlugin {
  private typealias Create = @convention(c) (UnsafeMutablePointer<UInt64>?) -> Int32
  private typealias Close = @convention(c) (UInt64) -> Int32
  private static let queue = DispatchQueue(label: "app.lightweightnotes.sync-engine")
  // An engine lost before its drain acknowledgement must not be replaced by
  // another owner in this process. Process restart releases OS/native resources.
  private static var abandonedOwner: UInt64?
  private var owner: UInt64 = 0
  private var detached = false
  // Only the platform/main thread accesses this flag.
  private var attached = true

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/sync_engine", binaryMessenger: registrar.messenger())
    let instance = NotesSyncEngineBridge()
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "acquire" || call.method == "releaseDrained" else {
      result(FlutterMethodNotImplemented)
      return
    }
    Self.queue.async {
      let response: Any?
      if self.detached {
        response = FlutterError(code: "engine_closed", message: "发送宿主已关闭", details: nil)
      } else if call.method == "acquire" {
        response = self.acquire()
      } else {
        let scope = (call.arguments as? [String: Any])?["scope"] as? NSNumber
        response = self.release(scope?.uint64Value)
      }
      DispatchQueue.main.async {
        if self.attached { result(response) }
      }
    }
  }

  private func acquire() -> Any {
    guard Self.abandonedOwner == nil else {
      return FlutterError(code: "recovery_required", message: "请重新启动应用恢复发送服务", details: nil)
    }
    guard owner == 0 else {
      return FlutterError(code: "busy", message: "本 engine 已有发送执行者", details: nil)
    }
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "gs_engine_owner_create") else {
      return FlutterError(code: "sdk_unavailable", message: "此版本未链接 Apple 发送核心", details: nil)
    }
    let create = unsafeBitCast(symbol, to: Create.self)
    var value: UInt64 = 0
    let status = create(&value)
    guard status == 0, value > 0, value <= UInt64(Int64.max) else {
      return FlutterError(code: "scope_open_failed", message: "无法打开发送资源作用域", details: status)
    }
    owner = value
    return NSNumber(value: value)
  }

  private func release(_ value: UInt64?) -> Any? {
    guard let value = value, value != 0, owner == value else {
      return FlutterError(code: "invalid_scope", message: "发送资源作用域不匹配", details: nil)
    }
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "gs_engine_owner_close") else {
      return FlutterError(code: "sdk_unavailable", message: "发送核心无法释放资源作用域", details: nil)
    }
    let close = unsafeBitCast(symbol, to: Close.self)
    let status = close(value)
    guard status == 0 else {
      return FlutterError(code: "scope_close_failed", message: "发送工作尚未排空", details: status)
    }
    owner = 0
    return nil
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    attached = false
    Self.queue.async {
      self.detached = true
      if self.owner != 0 {
        // Do not manufacture a drain acknowledgement or close borrowed keys.
        Self.abandonedOwner = self.owner
      }
    }
  }
}

import Flutter
import UIKit

/// Owns only OS execution assertions. SDK objects remain on the original Dart
/// actor, including when the app changes state or an assertion expires.
// Flutter's default platform channel calls this delegate on the main thread.
// Its Objective-C protocol does not declare that isolation.
@MainActor final class NotesTransferExecutionBridge: NSObject, @preconcurrency FlutterPlugin {
  private static var execution: GlobalSendTransferExecution?
  private static var setupFailed = false
  private static var leases: [String: GlobalSendTransferExecution.Lease] = [:]
  private static weak var current: NotesTransferExecutionBridge?
  private static var checkpoint: [String] = []
  private var channel: FlutterMethodChannel?

  static func prepareAtLaunch() {
    guard execution == nil, !setupFailed else { return }
    guard let bundle = Bundle.main.bundleIdentifier else { setupFailed = true; return }
    do {
      execution = try GlobalSendTransferExecution(
        identifierPrefix: bundle + ".sdk.transfer",
        checkpointRequired: { ids in
          checkpoint = ids
          current?.channel?.invokeMethod("checkpointRequired", arguments: ids)
        },
        resumeAvailable: { ids in
          checkpoint = []
          current?.channel?.invokeMethod("resumeAvailable", arguments: ids)
        },
        protectionUnavailable: {
          // UIKit protection remains active. No synthetic progress or retry.
        })
    } catch { setupFailed = true }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/transfer_execution", binaryMessenger: registrar.messenger())
    let instance = NotesTransferExecutionBridge()
    instance.channel = channel
    current = instance
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let execution = Self.execution else {
      result(FlutterError(code: "execution_unavailable", message: "后台执行保护尚未初始化", details: nil))
      return
    }
    if call.method == "attach" {
      result(Self.checkpoint)
      return
    }
    guard let args = call.arguments as? [String: Any],
          let identifier = args["identifier"] as? String, !identifier.isEmpty,
          identifier.utf8.count <= 512 else {
      result(FlutterError(code: "invalid_transfer", message: "发送任务标识无效", details: nil))
      return
    }
    switch call.method {
    case "begin":
      if Self.leases[identifier] != nil { result(nil); return }
      guard let bytes = args["totalBytes"] as? Int64, bytes >= 0 else {
        result(FlutterError(code: "invalid_progress", message: "发送长度无效", details: nil)); return
      }
      do {
        Self.leases[identifier] = try execution.beginUserInitiatedTransfer(
          identifier: identifier, title: "冬冉Note", subtitle: "正在发送", totalBytes: bytes)
        result(nil)
      } catch {
        result(FlutterError(code: "transfer_not_started", message: "请回到前台后重试发送", details: nil))
      }
    case "progress":
      guard let lease = Self.leases[identifier],
            let completed = args["completedBytes"] as? Int64,
            let total = args["totalBytes"] as? Int64,
            completed >= 0, total >= completed else {
        result(FlutterError(code: "invalid_progress", message: "发送进度无效", details: nil)); return
      }
      execution.progress(lease, completedBytes: completed, totalBytes: total)
      result(nil)
    case "finish":
      guard let success = args["success"] as? Bool, args["drained"] as? Bool == true else {
        result(FlutterError(code: "not_drained", message: "发送工作尚未排空", details: nil)); return
      }
      if let lease = Self.leases.removeValue(forKey: identifier) {
        execution.finish(lease, success: success)
      }
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    channel = nil
    if Self.current === self { Self.current = nil }
    // Detach is not a terminal receipt or proof that native I/O drained.
    // Keep assertions and the original engine-owner isolation intact.
  }
}

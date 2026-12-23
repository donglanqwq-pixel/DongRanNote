import Flutter
import UIKit

/// Presents UIKit alerts from this engine's visible view controller only.
/// A second request fails closed rather than replacing an in-flight decision.
final class NotesDialogsBridge: NSObject, FlutterPlugin {
  private weak var registrar: FlutterPluginRegistrar?
  private var activeRequest: NotesNativeAlert?

  private init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "lightweight_notes/dialogs", binaryMessenger: registrar.messenger())
    let instance = NotesDialogsBridge(registrar: registrar)
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "show" else { result(FlutterMethodNotImplemented); return }
    guard let arguments = call.arguments as? [String: Any],
      let title = arguments["title"] as? String,
      let cancel = arguments["cancel"] as? String else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid dialog request", details: nil))
      return
    }
    guard activeRequest == nil else {
      result(FlutterError(code: "busy", message: "A native dialog is already open", details: nil))
      return
    }
    guard let presenter = registrar?.viewController,
      presenter.isViewLoaded, presenter.view.window != nil else {
      result(FlutterError(code: "unavailable", message: "No visible native presenter", details: nil))
      return
    }
    guard presenter.presentedViewController == nil,
      !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      result(FlutterError(code: "busy", message: "Native presentation is busy", details: nil))
      return
    }
    guard let kind = arguments["kind"] as? String, ["confirm", "text"].contains(kind),
      let action = arguments["action"] as? String else {
      result(FlutterError(code: "invalid_arguments", message: "Invalid dialog request", details: nil))
      return
    }
    let complete: (Any?) -> Void = { [weak self] value in
      self?.activeRequest = nil
      result(value)
    }
    let request = NotesNativeAlert(kind: kind, title: title,
      body: arguments["body"] as? String ?? "", action: action, cancel: cancel,
      value: arguments["value"] as? String ?? "", hint: arguments["hint"] as? String ?? "",
      destructive: arguments["destructive"] as? Bool == true,
      completion: complete)
    request.alert.overrideUserInterfaceStyle = arguments["dark"] as? Bool == true ? .dark : .light
    activeRequest = request
    request.present(from: presenter, animated: true)
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    let request = activeRequest
    request?.alert.dismiss(animated: false)
    request?.finish(nil)
  }
}

final class NotesNativeAlert: NSObject, UITextFieldDelegate {
  let alert: UIAlertController
  private(set) var acceptAction: UIAlertAction!
  private var completion: ((Any?) -> Void)?
  private let kind: String
  private var decisionStarted = false

  init(kind: String, title: String, body: String, action: String, cancel: String,
       value: String, hint: String, destructive: Bool = false,
       completion: @escaping (Any?) -> Void) {
    self.kind = kind
    self.completion = completion
    alert = UIAlertController(title: title, message: body.isEmpty ? nil : body, preferredStyle: .alert)
    super.init()
    if kind == "text" {
      alert.addTextField { [weak self] field in
        field.text = value
        field.placeholder = hint
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.addTarget(self, action: #selector(NotesNativeAlert.textChanged), for: .editingChanged)
      }
    }
    alert.addAction(UIAlertAction(title: cancel, style: .cancel) { [weak self] _ in self?.cancel() })
    acceptAction = UIAlertAction(title: action, style: destructive ? .destructive : .default) {
      [weak self] _ in self?.accept()
    }
    alert.addAction(acceptAction)
    textChanged()
  }

  func present(from presenter: UIViewController, animated: Bool) {
    // UIAlertController owns its internal adaptive presentation delegate.
    // Replacing it raises a UIKit assertion; alerts complete through actions.
    presenter.present(alert, animated: animated)
  }

  @objc func textChanged() {
    acceptAction?.isEnabled = kind != "text" || !trimmedText.isEmpty
  }

  private var trimmedText: String {
    (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func accept() {
    guard !decisionStarted else { return }
    if kind == "text" {
      guard !trimmedText.isEmpty else { return }
      completeAfterDismissal(trimmedText)
    } else { completeAfterDismissal(true) }
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard !trimmedText.isEmpty else { return false }
    // Return has the same validation and result as tapping the accept action.
    accept()
    return true
  }

  func cancel() {
    guard !decisionStarted else { return }
    completeAfterDismissal(nil)
  }

  private func completeAfterDismissal(_ value: Any?) {
    decisionStarted = true
    guard alert.presentingViewController != nil else { finish(value); return }
    // Keep the bridge occupied until UIKit has actually left the screen.
    alert.dismiss(animated: true) { [weak self] in self?.finish(value) }
  }

  func finish(_ value: Any?) {
    decisionStarted = true
    guard let callback = completion else { return }
    completion = nil
    callback(value)
  }
}

import BackgroundTasks
import Foundation
import UIKit

@MainActor private final class SDKUIKitTransferAssertion: SDKTransferAssertion {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(expired: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "SDK file transfer") { [weak self] in
            Task { @MainActor in
                self?.complete(success: false)
                expired()
            }
        }
    }

    var valid: Bool { identifier != .invalid }
    func progress(completed: Int64, total: Int64) {}

    func complete(success: Bool) {
        guard identifier != .invalid else { return }
        let previous = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(previous)
    }
}

@available(iOS 26.0, *)
@MainActor private final class SDKContinuedTransferAssertion: SDKTransferAssertion {
    private var task: BGContinuedProcessingTask?

    init(_ task: BGContinuedProcessingTask) { self.task = task }

    func progress(completed: Int64, total: Int64) {
        task?.progress.totalUnitCount = max(total, 1)
        task?.progress.completedUnitCount = min(completed, total)
    }

    func complete(success: Bool) {
        guard let task else { return }
        self.task = nil
        task.expirationHandler = nil
        if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
        task.setTaskCompleted(success: success)
    }
}

@MainActor private final class SDKAppleTransferExecutionPlatform: NSObject, SDKTransferExecutionPlatform {
    enum ConfigurationError: Error {
        case identifierMustUseHostBundle
        case registrationDeclined
        case requestAlreadyPending
    }

    private struct Pending {
        let identifier: String
        let launched: @MainActor (any SDKTransferAssertion) -> Void
        let expired: @MainActor () -> Void
    }

    private let prefix: String
    private var registered = false
    private var pending: Pending?
    weak var coordinator: GlobalSendTransferExecution?

    init(identifierPrefix: String) throws {
        guard let bundle = Bundle.main.bundleIdentifier,
              identifierPrefix.hasPrefix(bundle + "."), !identifierPrefix.contains("*") else {
            throw ConfigurationError.identifierMustUseHostBundle
        }
        prefix = identifierPrefix
        super.init()
        if #available(iOS 26.0, *) {
            // One launch-time wildcard registration; unique concrete request
            // IDs let us reject a late launch from an already-finished round.
            registered = BGTaskScheduler.shared.register(
                forTaskWithIdentifier: prefix + ".*", using: .main
            ) { [weak self] task in
                MainActor.assumeIsolated {
                    guard let self else { task.setTaskCompleted(success: false); return }
                    self.receive(task)
                }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    var isForeground: Bool { UIApplication.shared.applicationState == .active }

    func finiteAssertion(expired: @escaping @MainActor () -> Void) -> (any SDKTransferAssertion)? {
        let assertion = SDKUIKitTransferAssertion(expired: expired)
        return assertion.valid ? assertion : nil
    }

    func continuedAssertion(
        title: String, subtitle: String,
        launched: @escaping @MainActor (any SDKTransferAssertion) -> Void,
        expired: @escaping @MainActor () -> Void
    ) throws -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        guard registered else { throw ConfigurationError.registrationDeclined }
        guard pending == nil else { throw ConfigurationError.requestAlreadyPending }
        let identifier = prefix + "." + UUID().uuidString
        pending = Pending(identifier: identifier, launched: launched, expired: expired)
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        request.strategy = .fail // Never wait behind a system queue before sending.
        do { try BGTaskScheduler.shared.submit(request) }
        catch { pending = nil; throw error }
        return true
    }

    func cancelPendingContinuedAssertion() {
        guard let pending else { return }
        self.pending = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pending.identifier)
    }

    @available(iOS 26.0, *)
    private func receive(_ task: BGTask) {
        guard let continued = task as? BGContinuedProcessingTask,
              let pending, task.identifier == pending.identifier else {
            task.setTaskCompleted(success: false)
            return
        }
        self.pending = nil
        let assertion = SDKContinuedTransferAssertion(continued)
        task.expirationHandler = { [weak assertion] in
            Task { @MainActor in
                assertion?.complete(success: false)
                pending.expired()
            }
        }
        pending.launched(assertion)
    }

    @objc private func enteredBackground() { coordinator?.applicationDidEnterBackground() }
    @objc private func becameActive() { coordinator?.applicationDidBecomeActive() }
}

extension GlobalSendTransferExecution {
    /// Construct and retain ONCE before app launch returns. Configure
    /// BGTaskSchedulerPermittedIdentifiers with `<identifierPrefix>.*` and the
    /// processing background mode. This is the SDK HOST's bundle, not GS's.
    ///
    /// checkpointRequired: ask the original worker to stop at a durable
    /// checkpoint if the system expires execution. Do not clear its outbox,
    /// close an in-flight owner or cancel OS-owned background downloads.
    /// resumeAvailable: re-admit those original pending IDs on that worker.
    public convenience init(
        identifierPrefix: String,
        checkpointRequired: @escaping @MainActor ([String]) -> Void,
        resumeAvailable: @escaping @MainActor ([String]) -> Void,
        protectionUnavailable: @escaping @MainActor () -> Void
    ) throws {
        let platform = try SDKAppleTransferExecutionPlatform(identifierPrefix: identifierPrefix)
        self.init(platform: platform, checkpointRequired: checkpointRequired,
                  resumeAvailable: resumeAvailable, protectionUnavailable: protectionUnavailable)
        platform.coordinator = self
    }
}

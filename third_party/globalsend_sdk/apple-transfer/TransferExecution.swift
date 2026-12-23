import Foundation

// Platform assertions protect the existing worker; they never open a new SDK
// owner, run a second dispatcher or interpret a transport receipt.
@MainActor protocol SDKTransferAssertion: AnyObject {
    func progress(completed: Int64, total: Int64)
    func complete(success: Bool)
}

@MainActor protocol SDKTransferExecutionPlatform: AnyObject {
    var isForeground: Bool { get }
    func finiteAssertion(expired: @escaping @MainActor () -> Void) -> (any SDKTransferAssertion)?
    func continuedAssertion(
        title: String, subtitle: String,
        launched: @escaping @MainActor (any SDKTransferAssertion) -> Void,
        expired: @escaping @MainActor () -> Void
    ) throws -> Bool
    func cancelPendingContinuedAssertion()
}

/// Execution protection for user-started work on the host's original SDK worker.
/// Keep this coordinator and the original owner alive until every lease drains.
/// All methods and callbacks run on the main actor; actual SDK I/O stays on its
/// existing serial worker. No GlobalSend process or IPC connection is involved.
@MainActor public final class GlobalSendTransferExecution {
    public struct Lease: Hashable, Sendable {
        fileprivate let token: UUID
    }

    public enum StartError: Error {
        case requiresForegroundUserAction
        case duplicateTransfer
        case invalidIdentifier
    }

    private struct Transfer {
        let identifier: String
        var completed: Int64 = 0
        var total: Int64
    }

    private let platform: any SDKTransferExecutionPlatform
    private let checkpointRequired: @MainActor ([String]) -> Void
    private let resumeAvailable: @MainActor ([String]) -> Void
    private let protectionUnavailable: @MainActor () -> Void
    private var transfers: [Lease: Transfer] = [:]
    private var finite: (any SDKTransferAssertion)?
    private var continued: (any SDKTransferAssertion)?
    private var generation: UUID?
    private var finiteGeneration: UUID?
    private var yielded = false
    private var hadFailure = false
    private var completedBeforeRemoval: Int64 = 0

    init(
        platform: any SDKTransferExecutionPlatform,
        checkpointRequired: @escaping @MainActor ([String]) -> Void,
        resumeAvailable: @escaping @MainActor ([String]) -> Void,
        protectionUnavailable: @escaping @MainActor () -> Void
    ) {
        self.platform = platform
        self.checkpointRequired = checkpointRequired
        self.resumeAvailable = resumeAvailable
        self.protectionUnavailable = protectionUnavailable
    }

    /// Call synchronously from the foreground user action, BEFORE submitting
    /// work to the original dispatcher. Multiple files may share one lease.
    /// The identifier is the durable original task ID, not a new retry ID.
    public func beginUserInitiatedTransfer(
        identifier: String, title: String, subtitle: String,
        totalBytes: Int64 = 0
    ) throws -> Lease {
        guard platform.isForeground else { throw StartError.requiresForegroundUserAction }
        guard !identifier.isEmpty, totalBytes >= 0 else { throw StartError.invalidIdentifier }
        guard !transfers.values.contains(where: { $0.identifier == identifier }) else {
            throw StartError.duplicateTransfer
        }
        let lease = Lease(token: UUID())
        transfers[lease] = Transfer(identifier: identifier, total: totalBytes)
        // UIKit protects the interval before continued-processing admission.
        ensureFiniteAssertion()
        if generation == nil, continued == nil {
            let current = UUID()
            generation = current
            do {
                let supported = try platform.continuedAssertion(
                    title: title, subtitle: subtitle,
                    launched: { [weak self] assertion in
                        guard let self, self.generation == current,
                              !self.transfers.isEmpty, !self.yielded else {
                            assertion.complete(success: false)
                            return
                        }
                        self.continued = assertion
                        self.endFiniteAssertion()
                        self.reportProgress()
                    },
                    expired: { [weak self] in
                        guard let self, self.generation == current else { return }
                        self.expireExecution()
                    }
                )
                if !supported { generation = nil }
            } catch {
                generation = nil
                // Finite protection remains valid. Do not pause or resubmit
                // the file just because continued processing was declined.
                protectionUnavailable()
            }
        }
        reportProgress()
        return lease
    }

    /// Use verified transport progress. A lease remains active until the
    /// original task reaches its durable terminal result, including receipts.
    public func progress(_ lease: Lease, completedBytes: Int64, totalBytes: Int64) {
        guard var transfer = transfers[lease], completedBytes >= 0,
              totalBytes >= completedBytes else { return }
        transfer.completed = max(transfer.completed, completedBytes)
        transfer.total = max(transfer.total, totalBytes)
        transfers[lease] = transfer
        reportProgress()
    }

    /// After the original worker has drained. `success` describes that task's
    /// durable outcome; losing an OS assertion alone is not a file failure.
    public func finish(_ lease: Lease, success: Bool) {
        guard let transfer = transfers.removeValue(forKey: lease) else { return }
        completedBeforeRemoval = adding(completedBeforeRemoval, transfer.completed)
        hadFailure = hadFailure || !success
        guard transfers.isEmpty else { reportProgress(); return }
        generation = nil // Late launch/expiry cannot affect a later round.
        platform.cancelPendingContinuedAssertion()
        continued?.complete(success: !hadFailure)
        continued = nil
        endFiniteAssertion()
        yielded = false
        hadFailure = false
        completedBeforeRemoval = 0
    }

    /// Feed application, not individual-scene, state. Merely entering the
    /// background does NOT cancel the worker, listeners or accepted tasks.
    public func applicationDidEnterBackground() {
        guard !transfers.isEmpty, !yielded, continued == nil else { return }
        // A finite assertion may have expired just as the app became active.
        // Protect this NEW transition instead of pausing an active sender.
        ensureFiniteAssertion()
        if finite == nil { requestCheckpoint() }
    }

    public func applicationDidBecomeActive() {
        guard !transfers.isEmpty else { return }
        ensureFiniteAssertion()
        guard yielded else { return }
        yielded = false
        // The host resumes the original pending IDs on the same executor.
        // No new continued request is submitted without a fresh user action.
        resumeAvailable(identifiers)
    }

    public var activeTransferIdentifiers: [String] { identifiers }

    private var identifiers: [String] { transfers.values.map(\.identifier).sorted() }

    private func ensureFiniteAssertion() {
        guard finite == nil, continued == nil else { return }
        let current = UUID()
        finiteGeneration = current
        finite = platform.finiteAssertion { [weak self] in
            guard let self, self.finiteGeneration == current else { return }
            self.endFiniteAssertion()
            if self.continued == nil, !self.platform.isForeground { self.expireExecution() }
        }
        if finite == nil { finiteGeneration = nil }
    }

    private func endFiniteAssertion() {
        finiteGeneration = nil
        let assertion = finite
        finite = nil
        assertion?.complete(success: true)
    }

    private func expireExecution() {
        generation = nil
        platform.cancelPendingContinuedAssertion()
        continued?.complete(success: false)
        continued = nil
        endFiniteAssertion()
        requestCheckpoint()
    }

    private func requestCheckpoint() {
        guard !transfers.isEmpty, !yielded else { return }
        yielded = true
        // Signal only: the host stops admitting bounded native work, retains
        // original queue/offsets and leaves OS-owned URLSession tasks running.
        checkpointRequired(identifiers)
    }

    private func reportProgress() {
        var completed = completedBeforeRemoval
        var total = completedBeforeRemoval
        for transfer in transfers.values {
            completed = adding(completed, transfer.completed)
            total = adding(total, max(transfer.total, 1))
        }
        continued?.progress(completed: completed, total: max(total, 1))
    }

    private func adding(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }
}

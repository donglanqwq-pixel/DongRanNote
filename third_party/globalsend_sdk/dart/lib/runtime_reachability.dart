part of 'globalsend_runtime.dart';

/// Route of the observed exchange, not a prediction of the next route.
enum RuntimeSyncRoute { unknown, direct, relay }

enum RuntimeReachabilitySource {
  unknown,
  directReply,
  attachmentUnreachable,
  relayReply,
  directAttemptFailed,
}

/// Never infer an installation or a space from a device-level observation.
bool _sameSyncTarget(
  NativeDispatchEvidence row,
  RuntimeDispatchScope scope,
  String batchId,
  NativeDispatchTarget target,
) =>
    scope.instanceId.isNotEmpty &&
    scope.groupId.isNotEmpty &&
    batchId.isNotEmpty &&
    target.deviceId.isNotEmpty &&
    target.applicationId.isNotEmpty &&
    target.installationId.isNotEmpty &&
    target.spaceId.isNotEmpty &&
    row.instanceId == scope.instanceId &&
    row.groupId == scope.groupId &&
    row.batchId == batchId &&
    row.service == 'syncBatch' &&
    !row.deviceDefault &&
    row.target.deviceId == target.deviceId &&
    row.target.applicationId == target.applicationId &&
    row.target.installationId == target.installationId &&
    row.target.spaceId == target.spaceId;

/// Short-lived, one-way evidence for one batch and exact sync installation.
/// This does not assert device-wide online/offline state. Route/source retain
/// their exchange meaning; independent center facts do not change the route.
/// Read again after [validFor]; these durations describe this read only.
final class RuntimeTargetReachability {
  const RuntimeTargetReachability.unknown()
    : route = RuntimeSyncRoute.unknown,
      source = RuntimeReachabilitySource.unknown,
      age = null,
      validFor = null,
      directExhaustedValidFor = null,
      servicePausedValidFor = null,
      relayAvailableValidFor = null;

  const RuntimeTargetReachability._({
    required this.route,
    required this.source,
    required this.age,
    required this.validFor,
    this.directExhaustedValidFor,
    this.servicePausedValidFor,
    this.relayAvailableValidFor,
  });

  final RuntimeSyncRoute route;
  final RuntimeReachabilitySource source;
  final Duration? age;

  /// Time until the earliest visible fact changes. Reread then: a shorter
  /// fact expiring does not invalidate another fact's independent lifetime.
  final Duration? validFor;

  /// This batch's direct candidates were exhausted, not device-wide offline.
  bool get directExhausted => directExhaustedValidFor != null;

  /// The exact target sync service has a current authenticated center pause
  /// declaration. A direct reply and a newer pause can coexist.
  bool get servicePaused => servicePausedValidFor != null;

  /// Current direct exhaustion plus a positive, unexpired center preflight
  /// for this still-queued, unapproved batch. No relay has been authorized.
  bool get relayAvailable => relayAvailableValidFor != null;

  final Duration? directExhaustedValidFor;
  final Duration? servicePausedValidFor;
  final Duration? relayAvailableValidFor;

  /// A verified control reply; attachment reverse connectivity may still fail.
  bool get recentDirectReply =>
      source == RuntimeReachabilitySource.directReply ||
      source == RuntimeReachabilitySource.attachmentUnreachable;

  /// A received/applied relay result, not merely center admission or upload.
  bool get confirmedRelayReply =>
      source == RuntimeReachabilitySource.relayReply;

  factory RuntimeTargetReachability.evaluate({
    required RuntimeDispatchScope scope,
    required String batchId,
    required NativeDispatchTarget target,
    required NativeDispatchEvidence? evidence,
  }) {
    const unknown = RuntimeTargetReachability.unknown();
    if (evidence == null ||
        !_sameSyncTarget(evidence, scope, batchId, target) ||
        evidence.cancelled ||
        evidence.cancellationPending ||
        evidence.runtime?.waitingAuthorization == true ||
        evidence.runtime?.waitingRecovery == true) {
      return unknown;
    }
    final last = evidence.lastAttempt;
    if (last == null ||
        last.ageMs < 0 ||
        (last.operation != NativeDispatchOperation.receive &&
            last.operation != NativeDispatchOperation.apply)) {
      return unknown;
    }

    const lifetimeMs = 30000;
    final recent = last.ageMs < lifetimeMs;
    final exhaustedFor = evidence.syncDirectExhausted && recent
        ? Duration(milliseconds: lifetimeMs - last.ageMs)
        : null;
    Duration? remaining(int? milliseconds, int maximum) =>
        milliseconds != null && milliseconds > 0 && milliseconds <= maximum
        ? Duration(milliseconds: milliseconds)
        : null;
    final pausedFor = remaining(evidence.syncPausedForMs, 90000);
    final preflightFor = remaining(evidence.syncRelayEligibleForMs, 15000);
    final live = evidence.runtime;
    final relayFor =
        exhaustedFor != null &&
            preflightFor != null &&
            pausedFor == null &&
            evidence.stage == NativeBatchStage.queued &&
            !evidence.relayClaimed &&
            !evidence.relayRegistered &&
            !evidence.handoffBlocksSource &&
            live != null &&
            !live.paused &&
            live.activeOperation == null &&
            live.waitingRelayApproval &&
            !live.relayApproved
        ? (preflightFor < exhaustedFor ? preflightFor : exhaustedFor)
        : null;

    RuntimeTargetReachability combined(RuntimeTargetReachability exchange) {
      final deadlines = [
        exchange.validFor,
        exhaustedFor,
        pausedFor,
        relayFor,
      ].whereType<Duration>();
      Duration? first;
      for (final duration in deadlines) {
        if (first == null || duration < first) first = duration;
      }
      return RuntimeTargetReachability._(
        route: exchange.route,
        source: exchange.source,
        age: exchange.age,
        validFor: first,
        directExhaustedValidFor: exhaustedFor,
        servicePausedValidFor: pausedFor,
        relayAvailableValidFor: relayFor,
      );
    }

    if (!recent) return combined(unknown);

    RuntimeTargetReachability observed(
      RuntimeSyncRoute route,
      RuntimeReachabilitySource source,
    ) => combined(
      RuntimeTargetReachability._(
        route: route,
        source: source,
        age: Duration(milliseconds: last.ageMs),
        validFor: Duration(milliseconds: lifetimeMs - last.ageMs),
      ),
    );

    final ok = last.transportStatus == NativeCallStatus.ok.index;
    final received =
        last.peerStatus == NativeBatchNetworkStatus.received.index + 1;
    final applied =
        last.peerStatus == NativeBatchNetworkStatus.applied.index + 1;
    if (last.relayAttempted) {
      // The native pump can try direct and then relay. Its final statuses
      // belong to the latter, so they cannot establish direct connectivity.
      if (ok && (received || applied)) {
        return observed(
          RuntimeSyncRoute.relay,
          RuntimeReachabilitySource.relayReply,
        );
      }
      return combined(unknown);
    }
    if (!last.directAttempted) return combined(unknown);
    final unavailable =
        last.peerStatus == NativeBatchNetworkStatus.unavailable.index + 1;
    if (last.attachmentUnreachable) {
      // Native code sets this only after an authenticated receiver declines
      // the reverse attachment route, then maps it to NETWORK_ERROR/UNAVAILABLE.
      if (last.operation == NativeDispatchOperation.receive &&
          last.transportStatus == NativeCallStatus.networkError.index &&
          unavailable) {
        return observed(
          RuntimeSyncRoute.direct,
          RuntimeReachabilitySource.attachmentUnreachable,
        );
      }
      return combined(unknown);
    }
    if (ok &&
        (received ||
            applied ||
            last.peerStatus ==
                NativeBatchNetworkStatus.needAttachments.index + 1)) {
      return observed(
        RuntimeSyncRoute.direct,
        RuntimeReachabilitySource.directReply,
      );
    }
    if (unavailable &&
        (last.transportStatus == NativeCallStatus.networkError.index ||
            last.transportStatus == NativeCallStatus.deadlineExceeded.index)) {
      return observed(
        RuntimeSyncRoute.unknown,
        RuntimeReachabilitySource.directAttemptFailed,
      );
    }
    return combined(unknown);
  }
}

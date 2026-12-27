part of 'globalsend_native.dart';

/// Selection for outgoing sync batches only. Ordinary files are unaffected.
enum NativeSyncMode { auto, paused, current }

final class NativeDispatchTarget {
  const NativeDispatchTarget({
    required this.deviceId,
    required this.applicationId,
    required this.installationId,
    required this.spaceId,
  }) : replicaId = null;
  const NativeDispatchTarget._(
    this.deviceId,
    this.applicationId,
    this.installationId,
    this.spaceId,
    this.replicaId,
  );
  final String deviceId, applicationId, installationId, spaceId;

  /// The pinned replica from folder dispatch or device-default file selection.
  final String? replicaId;
  factory NativeDispatchTarget._json(
    Map<String, dynamic> j, {
    required bool deviceDefault,
  }) => NativeDispatchTarget._(
    j['deviceId'] as String,
    deviceDefault
        ? j['applicationId'] as String? ?? ''
        : j['applicationId'] as String,
    deviceDefault
        ? j['installationId'] as String? ?? ''
        : j['installationId'] as String,
    j['spaceId'] as String,
    j['replicaId'] as String?,
  );
}

/// Settled sync attempts, including targets that have since left the queue.
/// The cursor belongs to this open store, not to its durable journal.
typedef NativeSyncDispatchChanges = ({
  int cursor,
  bool reset,
  List<
    ({
      String instanceId,
      String groupId,
      String batchId,
      NativeDispatchTarget target,
    })
  >
  targets,
});

/// Immutable routing intent, not authorization or an address advertisement.
final class NativeDispatchPlan {
  NativeDispatchPlan({
    required this.instanceId,
    required this.groupId,
    this.service = 'syncBatch',
    required List<NativeDispatchTarget> targets,
  }) : deviceDefault = false,
       targets = List.unmodifiable(targets);
  NativeDispatchPlan._(
    this.instanceId,
    this.groupId,
    this.service,
    this.deviceDefault,
    List<NativeDispatchTarget> targets,
  ) : targets = List.unmodifiable(targets);
  final String instanceId, groupId, service;

  /// A queued file plan selected by the SDK. Until bound, the app and
  /// installation IDs are empty and the replica is null.
  final bool deviceDefault;
  final List<NativeDispatchTarget> targets;
  factory NativeDispatchPlan._json(Map<String, dynamic> j) {
    final deviceDefault = j['recipientSelection'] == 'device-default';
    return NativeDispatchPlan._(
      j['instanceId'] as String,
      j['groupId'] as String,
      j['service'] as String? ?? 'syncBatch',
      deviceDefault,
      (j['targets'] as List)
          .map(
            (v) => NativeDispatchTarget._json(
              v as Map<String, dynamic>,
              deviceDefault: deviceDefault,
            ),
          )
          .toList(),
    );
  }
}

final class NativeDispatchOptions {
  const NativeDispatchOptions({
    required this.connectTimeoutMs,
    required this.ioTimeoutMs,
    this.attachmentPort = 0,
    this.scanLimit = 256,
  });
  final int connectTimeoutMs, ioTimeoutMs, attachmentPort, scanLimit;
}

/// Actual C scheduler result; transport and peer status are distinct raw ABI values.
final class NativeDispatchReport {
  const NativeDispatchReport({
    required this.attempted,
    required this.transportStatus,
    required this.peerStatus,
    required this.directoryCacheStatus,
    required this.retryAfterMs,
    required this.waitingAuthorization,
    required this.waitingRecovery,
    required this.unplanned,
    required this.moreToScan,
  });
  final bool attempted, moreToScan;
  final int transportStatus, peerStatus, directoryCacheStatus;

  /// -1: no timer; 0: immediate work; positive: next wake interval.
  final int retryAfterMs;
  final int waitingAuthorization, waitingRecovery, unplanned;
}

enum NativeDispatchSignal { networkChanged, authorizationChanged, reconciled }

enum NativeDispatchOperation { receive, apply, cancelFile, reconcileHandoff }

/// [savedV1] means the ordinary file receiver returned exactly "saved:v1".
/// A different application proof is not a failed save or a known save.
enum NativeDispatchProof { none, application, savedV1 }

/// Presentation of one target. The evidence still carries the independent
/// durable stage, offer and in-flight operation if several facts apply.
enum NativeDispatchActivity {
  queued,
  dispatching,
  awaitingAttachments,
  awaitingApplication,
  applied,
  cancelling,
  cancelled,
  paused,
  authorization,
  recovery,
  conflict,
  relayOffer,
  relayCapacity,
  relayRegistered,
  directOnly,
  retrying,
}

/// Observations of one settled pump, not a claim about current reachability.
/// Both paths can have been tried, or neither during directory lookup.
typedef NativeDispatchAttempt = ({
  NativeDispatchOperation operation,
  int ageMs,
  int transportStatus,
  int peerStatus,
  bool directAttempted,
  bool relayAttempted,
  bool attachmentUnreachable,
});

/// Scheduler state for this target, never queue-wide counts. The due time
/// is a lower bound, not a promised wake or evidence of an actual exchange.
typedef NativeDispatchRuntime = ({
  NativeDispatchOperation? activeOperation,
  bool paused,
  bool waitingAuthorization,
  bool waitingRecovery,
  bool waitingRelayApproval,
  bool relayApproved,
  int? dueInMs,
});

/// One admitted target. For a device-default file, the app and installation
/// stay empty until binding. A missing runtime or attempt means unknown.
final class NativeDispatchEvidence {
  /// Decode a JSON observation returned by the native Java/JNI bridge.
  /// Read-only display data; authorization is always rechecked by the owner.
  factory NativeDispatchEvidence.decode(Uint8List bytes) =>
      NativeDispatchEvidence._json(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );

  NativeDispatchEvidence._json(Map<String, dynamic> j)
    : batchId = j['batchId'] as String,
      instanceId = j['instanceId'] as String,
      groupId = j['groupId'] as String,
      service = j['service'] as String,
      sequence = j['sequence'] as int,
      deviceDefault = j['deviceDefault'] as bool,
      target = NativeDispatchTarget._json(
        j,
        deviceDefault: j['deviceDefault'] as bool,
      ),
      stage = NativeBatchStage.values.byName(j['stage'] as String),
      proof = NativeDispatchProof.values.byName(j['proof'] as String),
      cancelled = j['cancelled'] as bool,
      cancellationPending = j['cancellationPending'] as bool,
      handoffBlocksSource = j['handoffBlocksSource'] as bool,
      relayClaimed = j['relayClaimed'] as bool,
      relayRegistered = j['relayRegistered'] as bool,
      syncDirectExhausted = j['syncDirectExhausted'] as bool? ?? false,
      syncPausedForMs = j['syncPausedForMs'] as int?,
      syncRelayEligibleForMs = j['syncRelayEligibleForMs'] as int?,
      runtime = j.containsKey('paused')
          ? (
              activeOperation: j['activeOperation'] == null
                  ? null
                  : NativeDispatchOperation.values.byName(
                      j['activeOperation'] as String,
                    ),
              paused: j['paused'] as bool,
              waitingAuthorization: j['waitingAuthorization'] as bool,
              waitingRecovery: j['waitingRecovery'] as bool,
              waitingRelayApproval: j['waitingRelayApproval'] as bool,
              relayApproved: j['relayApproved'] as bool,
              dueInMs: j['dueInMs'] as int?,
            )
          : null,
      lastAttempt = _attempt(j['lastAttempt'] as Map<String, dynamic>?);

  final String batchId, instanceId, groupId, service;

  /// Journal tail when this evidence was read, not the batch declaration.
  final int sequence;
  final bool deviceDefault;
  final NativeDispatchTarget target;
  final NativeBatchStage stage;
  final NativeDispatchProof proof;
  final bool cancelled, cancellationPending;
  final bool relayClaimed, relayRegistered, handoffBlocksSource;

  /// ABI 1.132, scoped to this original batch and exact sync target.
  /// Candidate exhaustion does not assert that the device is offline.
  final bool syncDirectExhausted;

  /// Remaining center evidence lifetimes at this read. Absent on old SDKs
  /// or when no current authenticated declaration/preflight is available.
  final int? syncPausedForMs, syncRelayEligibleForMs;
  final NativeDispatchRuntime? runtime;
  final NativeDispatchAttempt? lastAttempt;

  /// No device-wide or queue-wide inference. An offer may coexist with an
  /// attachment retry; only a refusal of this target's relay is a quota error.
  NativeDispatchActivity get activity {
    if (cancelled) {
      return cancellationPending
          ? NativeDispatchActivity.cancelling
          : NativeDispatchActivity.cancelled;
    }
    if (stage == NativeBatchStage.applied)
      return NativeDispatchActivity.applied;
    final last = lastAttempt;
    final live = runtime;
    if (live?.waitingAuthorization == true) {
      return NativeDispatchActivity.authorization;
    }
    if (live?.waitingRecovery == true) {
      if (last?.transportStatus == NativeCallStatus.ok.index &&
          last?.peerStatus == NativeBatchNetworkStatus.conflict.index + 1) {
        return NativeDispatchActivity.conflict;
      }
      return NativeDispatchActivity.recovery;
    }
    if (live?.paused == true) return NativeDispatchActivity.paused;
    if (stage == NativeBatchStage.received) {
      return NativeDispatchActivity.awaitingApplication;
    }
    if (relayRegistered) return NativeDispatchActivity.relayRegistered;
    if (live?.activeOperation != null)
      return NativeDispatchActivity.dispatching;
    if (last?.transportStatus == NativeCallStatus.ok.index &&
        last?.peerStatus ==
            NativeBatchNetworkStatus.needAttachments.index + 1) {
      return NativeDispatchActivity.awaitingAttachments;
    }
    if (live?.waitingRelayApproval == true) {
      if (last?.relayAttempted == true &&
          last?.transportStatus == NativeCallStatus.resourceExhausted.index) {
        return NativeDispatchActivity.relayCapacity;
      }
      return NativeDispatchActivity.relayOffer;
    }
    if (last?.transportStatus == NativeCallStatus.sizeLimit.index) {
      return NativeDispatchActivity.directOnly;
    }
    if (last != null && last.transportStatus != NativeCallStatus.ok.index) {
      return NativeDispatchActivity.retrying;
    }
    return NativeDispatchActivity.queued;
  }

  static NativeDispatchAttempt? _attempt(Map<String, dynamic>? j) => j == null
      ? null
      : (
          operation: NativeDispatchOperation.values.byName(
            j['operation'] as String,
          ),
          ageMs: j['ageMs'] as int,
          transportStatus: j['transportStatus'] as int,
          peerStatus: j['peerStatus'] as int,
          directAttempted: j['directAttempted'] as bool,
          relayAttempted: j['relayAttempted'] as bool,
          attachmentUnreachable: j['attachmentUnreachable'] as bool,
        );
}

typedef _SyncRelayDetailsC = Int32 Function(
  Pointer<Void>,
  Uint64,
  _IdentityView,
  _IdentityView,
);

/// Same-process worker record only. Keep original resources alive until worker
/// settlement; callbacks belong to the calling worker and are not transferred.
typedef NativeDispatchWork = ({int centerId, int storeId});

final class _DispatchTarget extends Struct {
  external _IdentityView deviceId;
  external _IdentityView applicationId;
  external _IdentityView installationId;
  external _IdentityView spaceId;
}

final class _DispatchPlan extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView instanceId;
  external _IdentityView groupId;
  external Pointer<_DispatchTarget> targets;
  @UintPtr()
  external int targetCount;
}

final class _DispatchOptions extends Struct {
  @UintPtr()
  external int structSize;
  @Uint32()
  external int connectTimeoutMs;
  @Uint32()
  external int ioTimeoutMs;
  @Int32()
  external int attachmentPort;
  @Int32()
  external int scanLimit;
}

final class _DispatchReport extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int attempted;
  @Int32()
  external int transportStatus;
  @Int32()
  external int peerStatus;
  @Int32()
  external int directoryCacheStatus;
  @Int64()
  external int retryAfterMs;
  @Uint64()
  external int waitingAuthorization;
  @Uint64()
  external int waitingRecovery;
  @Uint64()
  external int unplanned;
  @Int32()
  external int moreToScan;
}

typedef _DispatchPumpC = Int32 Function(
  Uint64,
  Uint64,
  Pointer<_DispatchOptions>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _DispatchPumpDart = int Function(
  int,
  int,
  Pointer<_DispatchOptions>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _FileDispatchWindowsC = Int32 Function(
  Uint64,
  Uint64,
  _IdentityView,
  Pointer<_DispatchOptions>,
  Int32,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);
typedef _FileDispatchWindowsDart = int Function(
  int,
  int,
  _IdentityView,
  Pointer<_DispatchOptions>,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<_DispatchReport>,
);

bool _supportsDispatch(DynamicLibrary library) {
  final v = library.lookupFunction<Uint32 Function(), int Function()>(
    'gs_sdk_abi_version',
  )();
  final f = library.lookupFunction<Uint64 Function(), int Function()>(
    'gs_sdk_features',
  )();
  return v >> 16 == 1 && (v & 65535) >= 31 && (f & 2147483648) != 0;
}

void _requireDispatch(DynamicLibrary library) {
  if (!_supportsDispatch(library)) throw const GlobalSendNativeException(4);
}

bool _supportsRestrictedRelayPreflight(DynamicLibrary library) =>
    _supportsDispatch(library) &&
    library.providesSymbol('gs_batch_dispatch_restricted_relay_preflight');

extension GlobalSendBatchDispatch on GlobalSendNative {
  bool get supportsBatchDispatch => _supportsDispatch(_library);
  bool get supportsDispatchEvidence =>
      supportsBatchDispatch &&
      _library.providesSymbol('gs_batch_dispatch_evidence');
  bool get supportsSyncDispatchChanges =>
      supportsBatchDispatch &&
      _library.providesSymbol('gs_batch_sync_dispatch_changes');
  bool get supportsNearbyDispatch =>
      supportsDiscoveryTarget &&
      supportsBatchDispatch &&
      _library.providesSymbol('gs_batch_dispatch_signal_nearby');
  bool get supportsDirectoryRefresh =>
      supportsBatchDispatch &&
      _library.providesSymbol('gs_batch_dispatch_signal_directory');
  bool get supportsWindowsFileDispatch =>
      supportsBatchDispatch &&
      supportsWindowsDirectoryBatch &&
      _library.providesSymbol('gs_batch_dispatch_pump_file_windows');
  bool get supportsRestrictedRelayPreflight =>
      _supportsRestrictedRelayPreflight(_library);
  bool get supportsWindowsRestrictedRelay =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x0001002d &&
      (featureBits & 274877906944) != 0 &&
      _library.providesSymbol(
        'gs_batch_dispatch_pump_windows_restricted_relay',
      ) &&
      _library.providesSymbol('gs_center_poll_relay_files_windows');

  /// ABI 1.128. Dispatch only this admitted ordinary file request, alongside
  /// an in-flight sync worker on the same store. Keep both owners alive until
  /// both workers return. A competing file worker reports BUSY; sync selection
  /// and approval are unchanged. No fallback to the general pump is used.
  NativeDispatchReport pumpFileDispatchWindowsWork(
    NativeDispatchWork work, {
    required String requestId,
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    bool restrictedRelay = false,
  }) {
    if (!supportsWindowsFileDispatch ||
        (restrictedRelay && !supportsWindowsRestrictedRelay)) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    if (requestId.isEmpty) throw ArgumentError.value(requestId, 'requestId');
    final call = _library
        .lookupFunction<_FileDispatchWindowsC, _FileDispatchWindowsDart>(
          'gs_batch_dispatch_pump_file_windows',
        );
    return using((arena) {
      final request = _linkString(requestId, 128, arena);
      return _pumpDispatch(
        _library,
        work,
        options,
        knownRevoked,
        restrictedRelay: false,
        pumpOverride: (store, center, options, context, revoked, report) =>
            call(
              store,
              center,
              request,
              options,
              restrictedRelay ? 1 : 0,
              context,
              revoked,
              report,
            ),
      );
    });
  }

  /// One bounded C scheduler step on a host-owned background executor.
  /// Native pins protect borrowed handles; no Dart queue or retry loop is used.
  NativeDispatchReport pumpDispatchWindowsWork(
    NativeDispatchWork work, {
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    bool restrictedRelay = false,
    bool reuseSyncConnection = false,
  }) {
    _requireDispatch(_library);
    _unsigned(work.centerId, 'centerId');
    _unsigned(work.storeId, 'storeId');
    if (restrictedRelay && !supportsWindowsRestrictedRelay) {
      throw const GlobalSendNativeException(4);
    }
    if (reuseSyncConnection && !restrictedRelay) {
      throw ArgumentError('Sync reuse needs the consent-aware dispatcher');
    }
    const next = 'gs_batch_dispatch_pump_windows_sync_next';
    return _pumpDispatch(
      _library,
      work,
      options,
      knownRevoked,
      restrictedRelay: restrictedRelay,
      pumpOverride: reuseSyncConnection && _library.providesSymbol(next)
          ? _library.lookupFunction<_DispatchPumpC, _DispatchPumpDart>(next)
          : null,
    );
  }
}

enum NativeRestrictedRelayPreflight {
  eligible,
  fileTooLarge,
  cancelled,
  noPendingBody,
}

extension NativeBatchDispatch on NativeBatchStore {
  /// Checks original logical lengths for a pending, exact installation. This
  /// does not request relay admission or change the direct transfer plan.
  NativeRestrictedRelayPreflight restrictedRelayPreflight(
    String batchId,
    String targetInstallationId,
  ) {
    _requireLive();
    if (!_supportsRestrictedRelayPreflight(_api.library)) {
      throw const GlobalSendNativeException(4);
    }
    final lookup = _api.library
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView),
          int Function(int, _IdentityView, _IdentityView)
        >('gs_batch_dispatch_restricted_relay_preflight');
    final status = using(
      (a) => lookup(
        _handle,
        _batchText(batchId, a),
        _batchText(targetInstallationId, a),
      ),
    );
    final call = GlobalSendNativeException(status);
    return switch (call.callStatus) {
      NativeCallStatus.ok => NativeRestrictedRelayPreflight.eligible,
      NativeCallStatus.sizeLimit => NativeRestrictedRelayPreflight.fileTooLarge,
      NativeCallStatus.cancelled => NativeRestrictedRelayPreflight.cancelled,
      NativeCallStatus.noContent =>
        NativeRestrictedRelayPreflight.noPendingBody,
      _ => throw call,
    };
  }

  void submitDispatched({
    required String batchId,
    required Uint8List payload,
    required List<String> targets,
    List<NativeBatchAttachment> attachments = const [],
    List<NativeArchivedRevision> revisions = const [],
    required NativeDispatchPlan plan,
    required int expectedSequence,
  }) {
    _requireLive();
    _requireDispatch(_api.library);
    if (plan.service != 'syncBatch') {
      throw const GlobalSendNativeException(1);
    }
    _unsigned(expectedSequence, 'expectedSequence');
    final submit = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_BatchRequest>,
            Pointer<_SyncRevision>,
            UintPtr,
            Pointer<_DispatchPlan>,
            Int64,
          ),
          int Function(
            int,
            Pointer<_BatchRequest>,
            Pointer<_SyncRevision>,
            int,
            Pointer<_DispatchPlan>,
            int,
          )
        >('gs_batch_submit_dispatched');
    using((a) {
      final p = a<_DispatchPlan>();
      p.ref.structSize = sizeOf<_DispatchPlan>();
      p.ref.instanceId = _batchText(plan.instanceId, a);
      p.ref.groupId = _batchText(plan.groupId, a);
      p.ref.targetCount = plan.targets.length;
      if (plan.targets.isNotEmpty) {
        p.ref.targets = a<_DispatchTarget>(plan.targets.length);
        for (var i = 0; i < plan.targets.length; i++) {
          final source = plan.targets[i], dest = p.ref.targets[i];
          dest.deviceId = _batchText(source.deviceId, a);
          dest.applicationId = _batchText(source.applicationId, a);
          dest.installationId = _batchText(source.installationId, a);
          dest.spaceId = _batchText(source.spaceId, a);
        }
      }
      _textCheck(
        submit(
          _handle,
          _encodeBatchRequest(a, batchId, payload, targets, attachments),
          revisions.isEmpty ? nullptr : _encodeRevisions(revisions, a),
          revisions.length,
          p,
          expectedSequence,
        ),
      );
    });
  }

  NativeDispatchPlan? dispatchPlan(String batchId) {
    _requireLive();
    _requireDispatch(_api.library);
    final lookup = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >('gs_batch_dispatch_plan');
    return using((a) {
      final j = _readMetadata(
        (sink) => lookup(_handle, _batchText(batchId, a), nullptr, sink),
        allowAbsent: true,
      );
      return j == null ? null : NativeDispatchPlan._json(j);
    });
  }

  /// ABI 1.129. Read only; null for an absent target or legacy unplanned
  /// batch. To approve, match the displayed [waitingSyncRelayDetails] instead
  /// of inferring permission from the status or a previous failed attempt.
  NativeDispatchEvidence? dispatchEvidence(
    String batchId,
    String targetDeviceId,
  ) {
    _requireLive();
    const name = 'gs_batch_dispatch_evidence';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final lookup = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >(name);
    return using((a) {
      final j = _readMetadata(
        (sink) => lookup(
          _handle,
          _batchText(batchId, a),
          _batchText(targetDeviceId, a),
          nullptr,
          sink,
        ),
        allowAbsent: true,
      );
      return j == null ? null : NativeDispatchEvidence._json(j);
    });
  }

  /// ABI 1.131. A bounded snapshot, not a pop: callers keep their own cursor.
  /// Discard cached observations on reset before processing retained targets.
  NativeSyncDispatchChanges syncDispatchChanges({int after = 0}) {
    _requireLive();
    if (after < 0) throw RangeError.value(after, 'after');
    const name = 'gs_batch_sync_dispatch_changes';
    final library = _api.library;
    if (!library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final read = library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >(name);
    final page = _readMetadata((sink) => read(_handle, after, nullptr, sink))!;
    final rows = (page['targets'] as List).cast<Map<String, dynamic>>();
    return (
      cursor: page['cursor'] as int,
      reset: page['reset'] as bool,
      targets: List.unmodifiable(
        rows.map(
          (row) => (
            instanceId: row['instanceId'] as String,
            groupId: row['groupId'] as String,
            batchId: row['batchId'] as String,
            target: NativeDispatchTarget._json(row, deviceDefault: false),
          ),
        ),
      ),
    );
  }

  NativeDispatchWork createDispatchWork({required NativeCenterClient center}) {
    _requireLive();
    center._requireLive();
    _requireDispatch(_api.library);
    if (center._api.core._library != _api.library)
      throw ArgumentError('Center and store must share the native SDK');
    return (centerId: center._handle, storeId: _handle);
  }

  NativeDispatchReport pumpDispatchWindows({
    required NativeCenterClient center,
    required NativeDispatchOptions options,
    required NativeKnownRevoked knownRevoked,
    bool restrictedRelay = false,
  }) {
    final work = createDispatchWork(center: center);
    if (restrictedRelay && !center._api.core.supportsWindowsRestrictedRelay) {
      throw const GlobalSendNativeException(4);
    }
    _networkActive = true;
    center._sendingListedLink = true;
    try {
      return _pumpDispatch(
        _api.library,
        work,
        options,
        knownRevoked,
        restrictedRelay: restrictedRelay,
      );
    } finally {
      center._sendingListedLink = false;
      _networkActive = false;
    }
  }

  /// ABI 1.120. Current selects the journal tail at the time of this call.
  /// Neither changing mode nor waking the dispatcher authorizes relay.
  void setSyncMode(NativeSyncMode mode) {
    _requireLive();
    const name = 'gs_batch_set_sync_mode';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library
        .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
          name,
        );
    _textCheck(call(_handle, mode.index));
  }

  /// ABI 1.119. An opaque, store-local token for the oldest unreachable
  /// sync batch and destination. Never persist or auto-approve this token.
  int? get waitingSyncRelay => _syncRelay(0);

  /// ABI 1.124. The oldest pending offer in this store, or null if none.
  /// Reading does not authorize relay. Show the target from this snapshot
  /// and pass only its original token to [approveSyncRelay] on user action.
  ({int token, String batchId, String targetDeviceId})?
  get waitingSyncRelayDetails {
    _requireLive();
    const name = 'gs_batch_sync_relay_details';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_SyncRelayDetailsC>>,
          ),
          int Function(
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_SyncRelayDetailsC>>,
          )
        >(name);
    late ({int token, String batchId, String targetDeviceId}) result;
    final sink = NativeCallable<_SyncRelayDetailsC>.isolateLocal((
      Pointer<Void> _,
      int token,
      _IdentityView batch,
      _IdentityView target,
    ) {
      result = (
        token: token,
        batchId: _copyLinkId(batch),
        targetDeviceId: _copyLinkId(target),
      );
      return NativeCallStatus.ok.index;
    }, exceptionalReturn: 3);
    try {
      final status = call(_handle, nullptr, sink.nativeFunction);
      if (status == 13) return null;
      _textCheck(status);
      return result;
    } finally {
      sink.close();
    }
  }

  /// Call only for the token shown when the user pressed Sync. A stale
  /// token reports [NativeCallStatus.noContent] instead of approving a
  /// different batch.
  void approveSyncRelay(int token) {
    if (token <= 0) throw ArgumentError.value(token, 'token');
    _syncRelay(token);
  }

  int? _syncRelay(int approve) {
    _requireLive();
    const name = 'gs_batch_sync_relay';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library
        .lookupFunction<
          Int32 Function(Uint64, Uint64, Pointer<Uint64>),
          int Function(int, int, Pointer<Uint64>)
        >(name);
    return using((arena) {
      final token = arena<Uint64>();
      final status = call(_handle, approve, token);
      if (approve == 0 && status == NativeCallStatus.noContent.index)
        return null;
      _textCheck(status);
      return token.value == 0 ? null : token.value;
    });
  }

  void signalDispatch(NativeDispatchSignal signal) {
    _requireLive();
    _requireDispatch(_api.library);
    final call = _api.library
        .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
          'gs_batch_dispatch_signal',
        );
    _textCheck(call(_handle, signal.index + 1));
  }

  /// ABI 1.134. Hint after a successful same-network directory refresh.
  /// Does not reset observations or change any policy. May be called during
  /// either pump. True means the existing scheduler has matching work.
  bool signalDirectoryRefreshed({
    required String instanceId,
    required String groupId,
  }) {
    _requireLive();
    _requireDispatch(_api.library);
    const name = 'gs_batch_dispatch_signal_directory';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library.lookupFunction<
      Int32 Function(Uint64, _IdentityView, _IdentityView),
      int Function(int, _IdentityView, _IdentityView)
    >(name);
    return using((arena) {
      final status = call(
        _handle,
        _identityBytes(_identityEncoded(instanceId, 128), arena),
        _identityBytes(_identityEncoded(groupId, 128), arena),
      );
      if (status == NativeCallStatus.noContent.index) return false;
      _textCheck(status);
      return true;
    });
  }

  /// ABI 1.133. Only accelerate an eligible, already pending dispatch for
  /// this accepted announcement. Does not reset reachability evidence.
  /// While pumping use RuntimeDispatcher.signalNearby instead.
  bool signalNearby(NativeDiscoveryTarget target) {
    _requireLive();
    _requireDispatch(_api.library);
    const name = 'gs_batch_dispatch_signal_nearby';
    if (!_api.library.providesSymbol(name)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_DiscoveryTarget>),
          int Function(int, Pointer<_DiscoveryTarget>)
        >(name);
    return using((arena) {
      _IdentityView encode(String value) =>
          _identityBytes(_identityEncoded(value, 128), arena);
      final row = arena<_DiscoveryTarget>();
      row.ref
        ..instanceId = encode(target.instanceId)
        ..groupId = encode(target.groupId)
        ..deviceId = encode(target.deviceId)
        ..applicationId = encode(target.applicationId)
        ..installationId = encode(target.installationId)
        ..service = encode(target.service);
      final status = call(_handle, row);
      if (status == NativeCallStatus.noContent.index) return false;
      _textCheck(status);
      return true;
    });
  }

  /// Opt in to bounded, fully authenticated retries of pending denials.
  /// No timer remains once the queue drains. Requires SDK ABI 1.114.
  void setAuthorizationRevalidation(bool enabled) {
    _requireLive();
    _requireDispatch(_api.library);
    const symbol = 'gs_batch_dispatch_set_authorization_revalidation';
    if (!_api.library.providesSymbol(symbol)) {
      throw const GlobalSendNativeException(4);
    }
    final call = _api.library
        .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
          symbol,
        );
    _textCheck(call(_handle, enabled ? 1 : 0));
  }
}

NativeDispatchReport _pumpDispatch(
  DynamicLibrary library,
  NativeDispatchWork work,
  NativeDispatchOptions options,
  NativeKnownRevoked knownRevoked, {
  required bool restrictedRelay,
  _DispatchPumpDart? pumpOverride,
}) {
  for (final timeout in [options.connectTimeoutMs, options.ioTimeoutMs]) {
    RangeError.checkValueInInterval(timeout, 1, 0xffffffff, 'timeoutMs');
  }
  RangeError.checkValueInInterval(
    options.attachmentPort,
    0,
    65535,
    'attachmentPort',
  );
  RangeError.checkValueInInterval(options.scanLimit, 1, 256, 'scanLimit');
  const fileControls = 'gs_batch_dispatch_pump_windows_file_controls';
  final pump =
      pumpOverride ??
      library.lookupFunction<_DispatchPumpC, _DispatchPumpDart>(
        restrictedRelay
            ? 'gs_batch_dispatch_pump_windows_restricted_relay'
            : library.providesSymbol(fileControls)
            ? fileControls
            : 'gs_batch_dispatch_pump_windows',
      );
  return _withBatchRevocation(
    knownRevoked,
    (revoked, rethrowFailure) => using((a) {
      final o = a<_DispatchOptions>();
      o.ref.structSize = sizeOf<_DispatchOptions>();
      o.ref.connectTimeoutMs = options.connectTimeoutMs;
      o.ref.ioTimeoutMs = options.ioTimeoutMs;
      o.ref.attachmentPort = options.attachmentPort;
      o.ref.scanLimit = options.scanLimit;
      final out = a<_DispatchReport>();
      out.ref.structSize = sizeOf<_DispatchReport>();
      final status = pump(
        work.storeId,
        work.centerId,
        o,
        nullptr,
        revoked,
        out,
      );
      rethrowFailure();
      _textCheck(status);
      final r = out.ref;
      if ((r.attempted != 0 && r.attempted != 1) ||
          (r.moreToScan != 0 && r.moreToScan != 1) ||
          r.retryAfterMs < -1)
        throw StateError('Invalid native dispatch report');
      return NativeDispatchReport(
        attempted: r.attempted == 1,
        transportStatus: r.transportStatus,
        peerStatus: r.peerStatus,
        directoryCacheStatus: r.directoryCacheStatus,
        retryAfterMs: r.retryAfterMs,
        waitingAuthorization: r.waitingAuthorization,
        waitingRecovery: r.waitingRecovery,
        unplanned: r.unplanned,
        moreToScan: r.moreToScan == 1,
      );
    }),
  );
}

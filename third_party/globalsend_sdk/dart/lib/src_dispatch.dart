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
  /// token cannot grant a different batch permission to use the relay.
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
      if (status == 13) return null;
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

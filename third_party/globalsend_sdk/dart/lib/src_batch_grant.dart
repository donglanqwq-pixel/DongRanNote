part of 'globalsend_native.dart';

typedef NativeBatchGrantVersion = ({int generation, int revision});
typedef NativeBatchGrantState = ({
  NativeBatchGrantVersion version,
  int expiresAtMs,
  bool revoked,
});

extension NativeBatchGrantLifetime on NativeBatchGrantState {
  /// File or sync write approval: zero expiry with a real version is permanent.
  /// An absent all-zero state is never an approval.
  bool get isPermanent => version.generation > 0 && expiresAtMs == 0;
  bool isActiveAt(int nowMs) =>
      version.generation > 0 &&
      !revoked &&
      (isPermanent || expiresAtMs > nowMs);
}

typedef NativeBatchWriteGrant = ({
  NativeLinkEndpoint sender,
  NativeBatchGrantState state,
});
typedef NativeBatchWriteGrantPage = ({
  List<NativeBatchWriteGrant> grants,
  NativeLinkEndpoint? nextAfter,
});

typedef _BatchGrantSinkC = Int32 Function(
  Pointer<Void>,
  Pointer<_LinkEndpoint>,
  Pointer<_BatchGrantState>,
);
typedef _BatchGrantPageC = Int32 Function(
  Uint64,
  _IdentityView,
  Uint64,
  Pointer<_LinkEndpoint>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchGrantSinkC>>,
  Pointer<Uint32>,
);
typedef _BatchGrantPageDart = int Function(
  int,
  _IdentityView,
  int,
  Pointer<_LinkEndpoint>,
  Pointer<Void>,
  Pointer<NativeFunction<_KnownRevokedC>>,
  Pointer<Void>,
  Pointer<NativeFunction<_BatchGrantSinkC>>,
  Pointer<Uint32>,
);

final class _BatchGrantVersion extends Struct {
  @Int64()
  external int generation;
  @Int64()
  external int revision;
}

final class _BatchGrantState extends Struct {
  external _BatchGrantVersion version;
  @Int64()
  external int expiresAtMs;
  @Int32()
  external int revoked;
}

extension GlobalSendBatchWriteGrants on GlobalSendNative {
  /// Authorization management uses the host's existing center and space store.
  /// Windows also supports the original ABI on older receiver DLLs.
  bool get supportsBatchWriteGrants =>
      supportsWindowsBatchReceiver || _supportsPortableBatchWriteGrants;

  bool get supportsBatchWriteGrantPages =>
      abiVersion >= 0x0001003d &&
      supportsBatchWriteGrants &&
      _library.providesSymbol('gs_center_list_batch_write_grants');

  bool get _supportsPortableBatchWriteGrants =>
      abiVersion >= 0x00010025 &&
      supportsCenterDirectory &&
      supportsProviderBatch &&
      (supportsWindowsBatchReceiver ||
          // Android batch receiver or Apple directory batch: both expose
          // the same generic local grant ABI, without a Windows listener.
          (featureBits & ((1 << 27) | (1 << 53))) != 0) &&
      _library.providesSymbol('gs_center_approve_listed_batch_write') &&
      _library.providesSymbol('gs_center_get_batch_write_grant') &&
      _library.providesSymbol('gs_center_revoke_batch_write_grant');
}

extension NativeDirectoryBatchWriteApproval on NativeDirectoryPage {
  /// Local provider management only. Invoke only after explicit user approval
  /// for this installation and space, using a fresh verified syncBatch page.
  /// For first approval pass (generation: 0, revision: 0). Approval creates a
  /// new generation and grants no read/monitor rights or automatic renewal.
  NativeBatchGrantState approveListedBatchWrite({
    required String installationId,
    required NativeBatchStore store,
    required int expiresAtMs,
    required NativeBatchGrantVersion expectedVersion,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    store._requireLive();
    final core = _center._api.core;
    if (!core.supportsBatchWriteGrants) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final approve = core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            _IdentityView,
            Uint64,
            Int64,
            _BatchGrantVersion,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchGrantState>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            int,
            int,
            _BatchGrantVersion,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchGrantState>,
          )
        >(
          core._supportsPortableBatchWriteGrants
              ? 'gs_center_approve_listed_batch_write'
              : 'gs_center_approve_listed_batch_write_windows',
        );
    return _withWindowsBatchHost(_center, store, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final output = arena<_BatchGrantState>();
      final status = approve(
        _center._handle,
        _handle,
        _linkString(installationId, _identityMaxIdBytes, arena),
        store._handle,
        expiresAtMs,
        _batchGrantVersion(expectedVersion, arena),
        nullptr,
        revoked,
        output,
      );
      rethrowTrust();
      _textCheck(status);
      return _batchGrantState(output.ref);
    });
  }
}

extension NativeCenterBatchWriteGrants on NativeCenterClient {
  /// Management lookup, including expired or revoked records. Returns null
  /// for the ABI's absent (zero) state. This is not a peer access check.
  NativeBatchGrantState? getBatchWriteGrant({
    required String groupId,
    required NativeBatchStore store,
    required NativeLinkEndpoint subject,
    required NativeKnownRevoked knownRevoked,
  }) => _manageBatchWriteGrant(groupId, store, subject, knownRevoked, null);

  /// Revokes the exact recorded endpoint. A stale version throws conflict.
  /// Only a current local membership is needed; the peer may be offline.
  NativeBatchGrantState revokeBatchWriteGrant({
    required String groupId,
    required NativeBatchStore store,
    required NativeLinkEndpoint subject,
    required NativeBatchGrantVersion expectedVersion,
    required NativeKnownRevoked knownRevoked,
  }) => _manageBatchWriteGrant(
    groupId,
    store,
    subject,
    knownRevoked,
    expectedVersion,
  )!;

  /// List exact subjects in this space's local grant store. No peer or
  /// center session is required, but the local signed member must be valid.
  NativeBatchWriteGrantPage listBatchWriteGrants({
    required NativeBatchStore store,
    required String groupId,
    required NativeKnownRevoked knownRevoked,
    NativeLinkEndpoint? after,
  }) {
    if (!_api.core.supportsBatchWriteGrantPages) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    return _listWriteGrants(
      'gs_center_list_batch_write_grants',
      store: store,
      groupId: groupId,
      knownRevoked: knownRevoked,
      after: after,
    );
  }

  NativeBatchWriteGrantPage _listWriteGrants(
    String symbol, {
    required NativeBatchStore store,
    required String groupId,
    required NativeKnownRevoked knownRevoked,
    NativeLinkEndpoint? after,
  }) {
    _requireLive();
    store._requireLive();
    final core = _api.core;
    return _withWindowsBatchHost(this, store, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final read = core._library
          .lookupFunction<_BatchGrantPageC, _BatchGrantPageDart>(symbol);
      final rows = <NativeBatchWriteGrant>[];
      Object? error;
      StackTrace? trace;
      final sink = NativeCallable<_BatchGrantSinkC>.isolateLocal((
        Pointer<Void> _,
        Pointer<_LinkEndpoint> sender,
        Pointer<_BatchGrantState> state,
      ) {
        try {
          final peer = sender.ref;
          rows.add((
            sender: NativeLinkEndpoint(
              deviceId: _copyLinkId(peer.deviceId),
              applicationId: _copyLinkId(peer.applicationId),
              installationId: _copyLinkId(peer.installationId),
            ),
            state: _batchGrantState(state.ref),
          ));
          return 0;
        } catch (failure, stack) {
          error = failure;
          trace = stack;
          return 1;
        }
      }, exceptionalReturn: 1);
      try {
        final hasMore = arena<Uint32>();
        final status = read(
          _handle,
          _linkString(groupId, _identityMaxIdBytes, arena),
          store._handle,
          after == null ? nullptr : _linkEndpoint(after, arena),
          nullptr,
          revoked,
          nullptr,
          sink.nativeFunction,
          hasMore,
        );
        rethrowTrust();
        if (error != null) Error.throwWithStackTrace(error!, trace!);
        _textCheck(status);
        return (
          grants: List.unmodifiable(rows),
          nextAfter: hasMore.value == 1 ? rows.last.sender : null,
        );
      } finally {
        sink.close();
      }
    });
  }

  NativeBatchGrantState? _manageBatchWriteGrant(
    String groupId,
    NativeBatchStore store,
    NativeLinkEndpoint subject,
    NativeKnownRevoked knownRevoked,
    NativeBatchGrantVersion? expectedVersion,
  ) {
    _requireLive();
    store._requireLive();
    final core = _api.core;
    if (!core.supportsBatchWriteGrants) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    return _withWindowsBatchHost(this, store, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final group = _linkString(groupId, _identityMaxIdBytes, arena);
      final endpoint = arena<_LinkEndpoint>();
      endpoint.ref
        ..deviceId = _linkString(subject.deviceId, _identityMaxIdBytes, arena)
        ..applicationId = _linkString(
          subject.applicationId,
          _identityMaxIdBytes,
          arena,
        )
        ..installationId = _linkString(
          subject.installationId,
          _identityMaxIdBytes,
          arena,
        );
      final output = arena<_BatchGrantState>();
      final int status;
      if (expectedVersion == null) {
        final get = core._library
            .lookupFunction<
              Int32 Function(
                Uint64,
                _IdentityView,
                Uint64,
                Pointer<_LinkEndpoint>,
                Pointer<Void>,
                Pointer<NativeFunction<_KnownRevokedC>>,
                Pointer<_BatchGrantState>,
              ),
              int Function(
                int,
                _IdentityView,
                int,
                Pointer<_LinkEndpoint>,
                Pointer<Void>,
                Pointer<NativeFunction<_KnownRevokedC>>,
                Pointer<_BatchGrantState>,
              )
            >(
              core._supportsPortableBatchWriteGrants
                  ? 'gs_center_get_batch_write_grant'
                  : 'gs_center_get_batch_write_grant_windows',
            );
        status = get(
          _handle,
          group,
          store._handle,
          endpoint,
          nullptr,
          revoked,
          output,
        );
      } else {
        final revoke = core._library
            .lookupFunction<
              Int32 Function(
                Uint64,
                _IdentityView,
                Uint64,
                Pointer<_LinkEndpoint>,
                _BatchGrantVersion,
                Pointer<Void>,
                Pointer<NativeFunction<_KnownRevokedC>>,
                Pointer<_BatchGrantState>,
              ),
              int Function(
                int,
                _IdentityView,
                int,
                Pointer<_LinkEndpoint>,
                _BatchGrantVersion,
                Pointer<Void>,
                Pointer<NativeFunction<_KnownRevokedC>>,
                Pointer<_BatchGrantState>,
              )
            >(
              core._supportsPortableBatchWriteGrants
                  ? 'gs_center_revoke_batch_write_grant'
                  : 'gs_center_revoke_batch_write_grant_windows',
            );
        status = revoke(
          _handle,
          group,
          store._handle,
          endpoint,
          _batchGrantVersion(expectedVersion, arena),
          nullptr,
          revoked,
          output,
        );
      }
      rethrowTrust();
      _textCheck(status);
      final state = _batchGrantState(output.ref);
      return expectedVersion == null &&
              state.version == (generation: 0, revision: 0) &&
              state.expiresAtMs == 0 &&
              !state.revoked
          ? null
          : state;
    });
  }
}

extension NativeCenterWindowsBatchWriteGrants on NativeCenterClient {
  NativeBatchGrantState? getWindowsBatchWriteGrant({
    required String groupId,
    required NativeBatchStore store,
    required NativeLinkEndpoint subject,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireWindowsGrantSupport();
    return getBatchWriteGrant(
      groupId: groupId,
      store: store,
      subject: subject,
      knownRevoked: knownRevoked,
    );
  }

  NativeBatchGrantState revokeWindowsBatchWriteGrant({
    required String groupId,
    required NativeBatchStore store,
    required NativeLinkEndpoint subject,
    required NativeBatchGrantVersion expectedVersion,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireWindowsGrantSupport();
    return revokeBatchWriteGrant(
      groupId: groupId,
      store: store,
      subject: subject,
      expectedVersion: expectedVersion,
      knownRevoked: knownRevoked,
    );
  }

  void _requireWindowsGrantSupport() {
    _requireLive();
    if (!_api.core.supportsWindowsBatchReceiver) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
  }
}

_BatchGrantVersion _batchGrantVersion(
  NativeBatchGrantVersion value,
  Arena arena,
) => arena<_BatchGrantVersion>().ref
  ..generation = value.generation
  ..revision = value.revision;

NativeBatchGrantState _batchGrantState(_BatchGrantState value) {
  if (value.revoked != 0 && value.revoked != 1) {
    throw StateError('Invalid native batch write grant state');
  }
  return (
    version: (
      generation: value.version.generation,
      revision: value.version.revision,
    ),
    expiresAtMs: value.expiresAtMs,
    revoked: value.revoked == 1,
  );
}

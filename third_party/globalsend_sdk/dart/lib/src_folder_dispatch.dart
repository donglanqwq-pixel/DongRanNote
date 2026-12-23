part of 'globalsend_native.dart';

/// One approved folder destination in the host's directory.
final class NativeFolderDispatchTarget {
  const NativeFolderDispatchTarget({
    required this.instanceId,
    required this.groupId,
    required this.deviceId,
    required this.installationId,
    required this.applicationId,
    required this.spaceId,
    required this.replicaId,
    this.metadataMoves = false,
    this.fileTimestamps = false,
    this.directoryVersions = false,
  });
  final String instanceId,
      groupId,
      deviceId,
      installationId,
      applicationId,
      spaceId,
      replicaId;
  final bool metadataMoves;

  /// Enable only for the verified destination installation with GST4 support.
  final bool fileTimestamps;
  final bool directoryVersions;
}

enum NativeFolderDispatchIssueKind {
  uncertainSource,
  sourceUnavailable,
  attachmentLimit,
  noLocalRevision,
  awaitingReceipt,
  cancelled,
}

typedef NativeFolderDispatchIssue = ({
  String path,
  NativeFolderDispatchIssueKind kind,
});
typedef NativeFolderDispatchResult = ({
  int queued,
  int alreadyApplied,
  int deferred,
  bool sourceChanged,
  List<NativeFolderDispatchIssue> issues,
});

final class _FolderDispatchTarget extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView instanceId;
  external _IdentityView groupId;
  external _IdentityView deviceId;
  external _IdentityView installationId;
  external _IdentityView applicationId;
  external _IdentityView spaceId;
  external _IdentityView replicaId;
  @Int32()
  external int metadataMoves;
}

final class _FolderDispatchTargetV2 extends Struct {
  external _FolderDispatchTarget base;
  @Int32()
  external int fileTimestamps;
}

final class _FolderDispatchTargetV3 extends Struct {
  external _FolderDispatchTargetV2 base;
  @Int32()
  external int directoryVersions;
}

final class _FolderDispatchResult extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int queued;
  @Uint64()
  external int alreadyApplied;
  @Uint64()
  external int deferred;
  @Int32()
  external int sourceChanged;
}

final class _FolderStoreBinding extends Struct {
  @UintPtr()
  external int structSize;
  @UintPtr()
  external int rootIdentityLength;
  @Array(128)
  external Array<Uint8> rootIdentity;
}

typedef _FolderDispatchIssueC = Void Function(
  Pointer<Void>,
  _IdentityView,
  Int32,
);
bool _supportsFolderDispatch(DynamicLibrary library) =>
    (library.lookupFunction<Uint64 Function(), int Function()>(
          'gs_sdk_features',
        )() &
        (1 << 48)) !=
    0;

extension GlobalSendWindowsFolderDispatch on GlobalSendNative {
  bool get supportsWindowsFolderDispatch => _supportsFolderDispatch(_library);

  bool get supportsWindowsFolderReceive =>
      abiVersion >= 0x0001003a && supportsWindowsFolderDispatch;

  bool get supportsWindowsFolderStore =>
      abiVersion >= 0x0001003c &&
      supportsWindowsFolderDispatch &&
      _library.providesSymbol('gs_folder_open_store_windows');

  /// Opens the original queue under the provider's directory. Persist
  /// [expectedRootIdentity] with its approved path; omit it only for explicit
  /// first setup. Stop the workers and close the store before moving the root.
  ({NativeBatchStore store, String rootIdentity}) openWindowsFolderStore(
    NativeFolderWatchWork watch, {
    required String applicationId,
    required int maxRecordBytes,
    required int maxAttachmentBytes,
    String? expectedRootIdentity,
  }) {
    if (!supportsWindowsFolderStore) throw const GlobalSendNativeException(4);
    if (expectedRootIdentity != null && expectedRootIdentity.isEmpty)
      throw ArgumentError.value(expectedRootIdentity, 'expectedRootIdentity');
    _unsigned(maxRecordBytes, 'maxRecordBytes');
    _unsigned(maxAttachmentBytes, 'maxAttachmentBytes');
    final api = _BatchApi(_library);
    final open = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            UintPtr,
            Uint64,
            Pointer<Uint64>,
            Pointer<_FolderStoreBinding>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            int,
            int,
            Pointer<Uint64>,
            Pointer<_FolderStoreBinding>,
          )
        >('gs_folder_open_store_windows');
    return using((arena) {
      final handle = arena<Uint64>();
      final binding = arena<_FolderStoreBinding>();
      binding.ref.structSize = sizeOf<_FolderStoreBinding>();
      _textCheck(
        open(
          watch._handle,
          _batchText(applicationId, arena),
          _batchText(expectedRootIdentity ?? '', arena),
          maxRecordBytes,
          maxAttachmentBytes,
          handle,
          binding,
        ),
      );
      final store = NativeBatchStore._(
        api,
        handle.value,
        supportsProviderApply,
        watch._spaceId,
      );
      final value = binding.ref;
      if (value.rootIdentityLength == 0 || value.rootIdentityLength > 128) {
        store.close();
        throw GlobalSendNativeException(
          NativeCallStatus.recoveryRequired.index,
        );
      }
      return (
        store: store,
        rootIdentity: String.fromCharCodes([
          for (var i = 0; i < value.rootIdentityLength; i++)
            value.rootIdentity[i],
        ]),
      );
    });
  }

  /// Pass to the batch listener's lookupApplication, bound to the same watch
  /// as applyReceivedWindowsFolder. No inbox access or new business write.
  NativeBatchBusinessReceipt? lookupWindowsFolderApplication(
    NativeFolderWatchWork watch,
    NativeBatchApplicationKey requested,
  ) {
    if (!supportsWindowsFolderReceive) throw const GlobalSendNativeException(4);
    final lookup = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_BatchApplicationKey>,
            Pointer<Void>,
            Pointer<NativeFunction<_BatchApplicationSinkC>>,
          ),
          int Function(
            int,
            Pointer<_BatchApplicationKey>,
            Pointer<Void>,
            Pointer<NativeFunction<_BatchApplicationSinkC>>,
          )
        >('gs_folder_lookup_application_windows');
    NativeBatchBusinessReceipt? result;
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_BatchApplicationSinkC>.isolateLocal((
      Pointer<Void> _,
      Pointer<_BatchApplicationKey> actual,
      _IdentityView receipt,
    ) {
      errors.capture(() {
        final epoch = _copyLinkId(actual.ref.businessEpoch);
        result = NativeBatchBusinessReceipt(
          key: NativeBatchApplicationKey(
            applicationId: requested.applicationId,
            spaceId: requested.spaceId,
            replicaId: requested.replicaId,
            businessEpoch: epoch,
            sourceReplicaId: requested.sourceReplicaId,
            batchId: requested.batchId,
            contentDigest: requested.contentDigest,
          ),
          receipt: Uint8List.fromList(receipt.data.asTypedList(receipt.length)),
        );
      });
      return NativeCallStatus.ok.index;
    }, exceptionalReturn: 20); // GS_RECOVERY_REQUIRED
    try {
      final status = using(
        (arena) => lookup(
          watch._handle,
          _batchApplicationKeyView(requested, arena),
          nullptr,
          callback.nativeFunction,
        ),
      );
      errors.rethrowIfFailed();
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      if (result == null)
        throw GlobalSendNativeException(
          NativeCallStatus.recoveryRequired.index,
        );
      return result;
    } finally {
      callback.close();
    }
  }
}

extension NativeCenterWindowsFolderReceive on NativeCenterClient {
  /// Runs after the listener returns, on the provider's single apply worker.
  /// Keep authorization facts current and recover using the original pair of IDs.
  void applyReceivedWindowsFolder({
    required NativeBatchStore store,
    required NativeFolderWatchWork watch,
    required String groupId,
    required String sourceReplicaId,
    required String batchId,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    store._requireLive();
    _applyFolderBatch(
      _api.core,
      store.createDispatchWork(center: this),
      watch,
      groupId,
      sourceReplicaId,
      batchId,
      knownRevoked,
      this,
      store,
    );
  }
}

extension GlobalSendWindowsFolderWorker on GlobalSendNative {
  /// Run on the original provider worker using same-process borrowed handles.
  /// The owner keeps the watch, center and store live until the worker drains.
  void applyReceivedWindowsFolderWork(
    NativeDispatchWork work, {
    required NativeFolderWatchWork watch,
    required String groupId,
    required String sourceReplicaId,
    required String batchId,
    required NativeKnownRevoked knownRevoked,
  }) => _applyFolderBatch(
    this,
    work,
    watch,
    groupId,
    sourceReplicaId,
    batchId,
    knownRevoked,
    null,
    null,
  );

  /// Whether this call first committed the batch in the local catalog.
  /// Older libraries still apply the batch but cannot distinguish replays.
  bool? applyReceivedWindowsFolderWorkObserved(
    NativeDispatchWork work, {
    required NativeFolderWatchWork watch,
    required String groupId,
    required String sourceReplicaId,
    required String batchId,
    required NativeKnownRevoked knownRevoked,
  }) {
    if (abiVersion < 0x0001007a) {
      applyReceivedWindowsFolderWork(
        work,
        watch: watch,
        groupId: groupId,
        sourceReplicaId: sourceReplicaId,
        batchId: batchId,
        knownRevoked: knownRevoked,
      );
      return null;
    }
    if (!supportsWindowsFolderReceive) {
      throw const GlobalSendNativeException(4);
    }
    final apply = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Int32>,
          ),
          int Function(
            int,
            int,
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<Int32>,
          )
        >('gs_folder_apply_received_windows_observed');
    return _withWindowsBatchHost(null, null, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final first = arena<Int32>();
      final status = apply(
        watch._handle,
        work.storeId,
        work.centerId,
        _linkString(groupId, _identityMaxIdBytes, arena),
        _batchText(sourceReplicaId, arena),
        _batchText(batchId, arena),
        nullptr,
        revoked,
        first,
      );
      rethrowTrust();
      _textCheck(status);
      return first.value != 0;
    });
  }
}

void _applyFolderBatch(
  GlobalSendNative core,
  NativeDispatchWork work,
  NativeFolderWatchWork watch,
  String groupId,
  String sourceReplicaId,
  String batchId,
  NativeKnownRevoked knownRevoked,
  NativeCenterClient? ownerCenter,
  NativeBatchStore? ownerStore,
) {
  if (!core.supportsWindowsFolderReceive)
    throw const GlobalSendNativeException(4);
  final apply = core._library
      .lookupFunction<
        Int32 Function(
          Uint64,
          Uint64,
          Uint64,
          _IdentityView,
          _IdentityView,
          _IdentityView,
          Pointer<Void>,
          Pointer<NativeFunction<_KnownRevokedC>>,
        ),
        int Function(
          int,
          int,
          int,
          _IdentityView,
          _IdentityView,
          _IdentityView,
          Pointer<Void>,
          Pointer<NativeFunction<_KnownRevokedC>>,
        )
      >('gs_folder_apply_received_windows');
  _withWindowsBatchHost(ownerCenter, ownerStore, knownRevoked, (
    arena,
    revoked,
    rethrowTrust,
  ) {
    final status = apply(
      watch._handle,
      work.storeId,
      work.centerId,
      _linkString(groupId, _identityMaxIdBytes, arena),
      _batchText(sourceReplicaId, arena),
      _batchText(batchId, arena),
      nullptr,
      revoked,
    );
    rethrowTrust();
    _textCheck(status);
  });
}

extension NativeBatchWindowsFolderDispatch on NativeBatchStore {
  /// Scans and admits work to this original store. Returns no new receipt.
  /// Run on the provider worker; wake its existing dispatcher after staging.
  NativeFolderDispatchResult stageWindowsFolderDispatch(
    NativeFolderWatchWork watch,
    NativeFolderDispatchTarget target,
  ) {
    _requireLive();
    return _stageWindowsFolder(_api.library, _handle, watch, target);
  }
}

extension GlobalSendWindowsFolderDispatchWorker on GlobalSendNative {
  /// Scans using the existing provider store from another isolate. The owner
  /// must keep the folder watch and store open until the call is finished.
  NativeFolderDispatchResult stageWindowsFolderDispatchWork(
    NativeDispatchWork work,
    NativeFolderWatchWork watch,
    NativeFolderDispatchTarget target,
  ) => _stageWindowsFolder(_library, work.storeId, watch, target);
}

NativeFolderDispatchResult _stageWindowsFolder(
  DynamicLibrary library,
  int storeId,
  NativeFolderWatchWork watch,
  NativeFolderDispatchTarget target,
) {
  if (!_supportsFolderDispatch(library))
    throw const GlobalSendNativeException(4);
  if (target.fileTimestamps || target.directoryVersions) {
    final abi = library.lookupFunction<Uint32 Function(), int Function()>(
      'gs_sdk_abi_version',
    )();
    if (abi < 0x0001006a) throw const GlobalSendNativeException(4);
    if (target.directoryVersions && abi < 0x00010073)
      throw const GlobalSendNativeException(4);
  }
  final stage = library
      .lookupFunction<
        Int32 Function(
          Uint64,
          Uint64,
          Pointer<_FolderDispatchTarget>,
          Pointer<Void>,
          Pointer<NativeFunction<_FolderDispatchIssueC>>,
          Pointer<_FolderDispatchResult>,
        ),
        int Function(
          int,
          int,
          Pointer<_FolderDispatchTarget>,
          Pointer<Void>,
          Pointer<NativeFunction<_FolderDispatchIssueC>>,
          Pointer<_FolderDispatchResult>,
        )
      >('gs_folder_stage_dispatch_windows');
  return using((arena) {
    final Pointer<_FolderDispatchTarget> destination;
    final int requestSize;
    if (target.directoryVersions) {
      final namespaced = arena<_FolderDispatchTargetV3>();
      namespaced.ref.base.fileTimestamps = target.fileTimestamps ? 1 : 0;
      namespaced.ref.directoryVersions = 1;
      destination = namespaced.cast<_FolderDispatchTarget>();
      requestSize = sizeOf<_FolderDispatchTargetV3>();
    } else if (target.fileTimestamps) {
      final timed = arena<_FolderDispatchTargetV2>();
      timed.ref.fileTimestamps = 1;
      destination = timed.cast<_FolderDispatchTarget>();
      requestSize = sizeOf<_FolderDispatchTargetV2>();
    } else {
      destination = arena<_FolderDispatchTarget>();
      requestSize = sizeOf<_FolderDispatchTarget>();
    }
    destination.ref
      ..structSize = requestSize
      ..instanceId = _batchText(target.instanceId, arena)
      ..groupId = _batchText(target.groupId, arena)
      ..deviceId = _batchText(target.deviceId, arena)
      ..installationId = _batchText(target.installationId, arena)
      ..applicationId = _batchText(target.applicationId, arena)
      ..spaceId = _batchText(target.spaceId, arena)
      ..replicaId = _batchText(target.replicaId, arena)
      ..metadataMoves = target.metadataMoves ? 1 : 0;
    final result = arena<_FolderDispatchResult>();
    result.ref.structSize = sizeOf<_FolderDispatchResult>();
    final issues = <NativeFolderDispatchIssue>[];
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_FolderDispatchIssueC>.isolateLocal(
      (Pointer<Void> _, _IdentityView path, int kind) => errors.capture(
        () => issues.add((
          path: _folderString(path),
          kind: NativeFolderDispatchIssueKind.values[kind - 1],
        )),
      ),
    );
    try {
      _textCheck(
        stage(
          watch._handle,
          storeId,
          destination,
          nullptr,
          callback.nativeFunction,
          result,
        ),
      );
      errors.rethrowIfFailed();
      final value = result.ref;
      return (
        queued: value.queued,
        alreadyApplied: value.alreadyApplied,
        deferred: value.deferred,
        sourceChanged: value.sourceChanged != 0,
        issues: List.unmodifiable(issues),
      );
    } finally {
      callback.close();
    }
  });
}

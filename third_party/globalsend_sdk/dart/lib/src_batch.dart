part of 'globalsend_native.dart';

/// Stable local provider context. Reuse the scope and budgets when reopening.
final class NativeBatchOptions {
  const NativeBatchOptions({
    required this.databasePath,
    required this.privateAttachmentRoot,
    required this.applicationId,
    required this.spaceId,
    required this.replicaId,
    required this.maxRecordBytes,
    required this.maxAttachmentBytes,
  });
  final String databasePath, privateAttachmentRoot;
  final String applicationId, spaceId, replicaId;
  final int maxRecordBytes, maxAttachmentBytes;
}

/// The original file stays owned by the host. Keep it stable during submit.
final class NativeBatchAttachment {
  const NativeBatchAttachment({
    required this.attachmentId,
    required this.absolutePath,
    required this.byteLength,
  });
  final String attachmentId, absolutePath;
  final int byteLength;
}

enum NativeBatchStage { queued, received, applied }

typedef NativeBatchProgress = ({NativeBatchStage stage, bool cancelled});

/// Current-process attachment source observations, not peer receipt evidence.
typedef NativeOutboundBytes = ({
  int totalBytes,
  int sentUniqueBytes,
  int sentWireBytes,
});

final class _BatchOutboundBytes extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int totalBytes;
  @Uint64()
  external int sentUniqueBytes;
  @Uint64()
  external int sentWireBytes;
}

final class _FolderManifestBinding extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView instanceId;
  external _IdentityView groupId;
  external _IdentityView localInstallationId;
  external _IdentityView peerDeviceId;
  external _IdentityView peerInstallationId;
  external _IdentityView peerReplicaId;
  external _IdentityView scanId;
}

final class _BatchOptions extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView databasePath;
  external _IdentityView privateAttachmentRoot;
  external _IdentityView applicationId;
  external _IdentityView spaceId;
  external _IdentityView replicaId;
  @UintPtr()
  external int maxRecordBytes;
  @Uint64()
  external int maxAttachmentBytes;
}

final class _BatchAttachment extends Struct {
  external _IdentityView attachmentId;
  external _IdentityView absolutePath;
  @Uint64()
  external int byteLength;
}

final class _BatchRequest extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView batchId;
  external _IdentityView payload;
  external Pointer<_IdentityView> targets;
  @UintPtr()
  external int targetCount;
  external Pointer<_BatchAttachment> attachments;
  @UintPtr()
  external int attachmentCount;
}

final class _BatchProgress extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int stage;
  @Int32()
  external int cancelled;
}

final class _BatchApi {
  _BatchApi(DynamicLibrary library)
    : library = library,
      open = library
          .lookupFunction<
            Int32 Function(Pointer<_BatchOptions>, Pointer<Uint64>),
            int Function(Pointer<_BatchOptions>, Pointer<Uint64>)
          >('gs_batch_open'),
      close = library.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_batch_close',
      ),
      submit = library
          .lookupFunction<
            Int32 Function(Uint64, Pointer<_BatchRequest>),
            int Function(int, Pointer<_BatchRequest>)
          >('gs_batch_submit'),
      reconcile = library
          .lookupFunction<
            Int32 Function(Uint64, _IdentityView),
            int Function(int, _IdentityView)
          >('gs_batch_reconcile'),
      progress = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              Pointer<_BatchProgress>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              Pointer<_BatchProgress>,
            )
          >('gs_batch_get_progress'),
      receipt = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              Pointer<Uint8>,
              UintPtr,
              Pointer<UintPtr>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              Pointer<Uint8>,
              int,
              Pointer<UintPtr>,
            )
          >('gs_batch_application_receipt'),
      cancel = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              Pointer<_IdentityView>,
              UintPtr,
            ),
            int Function(int, _IdentityView, Pointer<_IdentityView>, int)
          >('gs_batch_cancel');
  final DynamicLibrary library;
  final int Function(Pointer<_BatchOptions>, Pointer<Uint64>) open;
  final int Function(int) close;
  final int Function(int, Pointer<_BatchRequest>) submit;
  final int Function(int, _IdentityView) reconcile;
  final int Function(int, _IdentityView, _IdentityView, Pointer<_BatchProgress>)
  progress;
  final int Function(
    int,
    _IdentityView,
    _IdentityView,
    Pointer<Uint8>,
    int,
    Pointer<UintPtr>,
  )
  receipt;
  final int Function(int, _IdentityView, Pointer<_IdentityView>, int) cancel;
}

extension GlobalSendBatchOperations on GlobalSendNative {
  bool get supportsProviderBatch =>
      abiVersion >= 0x00010011 && (featureBits & 262144) != 0;

  bool get supportsEngineOwners =>
      abiVersion >> 16 == 1 &&
      abiVersion >= 0x00010027 &&
      (featureBits & 68719476736) != 0;

  void _requireEngineOwner(int scope) {
    if (!supportsEngineOwners) throw const GlobalSendNativeException(4);
    _unsigned(scope, 'engineOwnerScope');
    if (scope == 0) throw const GlobalSendNativeException(1);
  }

  /// Synchronous provider storage, not a network permission or remote receipt.
  /// Use one host-owned background isolate and serialize repository lifecycle.
  NativeBatchStore openBatchStore(
    NativeBatchOptions options, {
    int? engineOwnerScope,
  }) {
    if (!supportsProviderBatch) {
      throw const GlobalSendNativeException(4);
    }
    if (engineOwnerScope != null) _requireEngineOwner(engineOwnerScope);
    final api = _BatchApi(_library);
    return using((arena) {
      final native = arena<_BatchOptions>();
      final value = native.ref;
      value.structSize = sizeOf<_BatchOptions>();
      value.databasePath = _batchText(options.databasePath, arena);
      value.privateAttachmentRoot = _batchText(
        options.privateAttachmentRoot,
        arena,
      );
      value.applicationId = _batchText(options.applicationId, arena);
      value.spaceId = _batchText(options.spaceId, arena);
      value.replicaId = _batchText(options.replicaId, arena);
      _unsigned(options.maxRecordBytes, 'maxRecordBytes');
      _unsigned(options.maxAttachmentBytes, 'maxAttachmentBytes');
      value.maxRecordBytes = options.maxRecordBytes;
      value.maxAttachmentBytes = options.maxAttachmentBytes;
      final output = arena<Uint64>();
      if (engineOwnerScope == null) {
        _textCheck(api.open(native, output));
      } else {
        final open = _library
            .lookupFunction<
              Int32 Function(Uint64, Pointer<_BatchOptions>, Pointer<Uint64>),
              int Function(int, Pointer<_BatchOptions>, Pointer<Uint64>)
            >('gs_engine_owner_open_batch');
        _textCheck(open(engineOwnerScope, native, output));
      }
      return NativeBatchStore._(
        api,
        output.value,
        supportsProviderApply,
        options.spaceId,
        (
          applicationId: options.applicationId,
          replicaId: options.replicaId,
          spaceId: options.spaceId,
        ),
      );
    });
  }
}

/// Local durable outbox. Inputs are copied by C++; no queue logic lives in Dart.
final class NativeBatchStore {
  NativeBatchStore._(
    this._api,
    this._handle,
    this._supportsApply,
    this._spaceId, [
    this.owner,
  ]);

  /// Publicly opened provider store. Borrowed workers and folder stores
  /// cannot be reused as independent object sync spaces.
  final ({String applicationId, String replicaId, String spaceId})? owner;
  final _BatchApi _api;
  final bool _supportsApply;
  final String _spaceId;
  final int _handle;
  bool _closed = false;
  bool _networkActive = false;
  bool get isClosed => _closed;

  void _requireLive() {
    if (_closed) throw StateError('Batch store is closed');
    if (_networkActive) throw StateError('Batch network operation is active');
  }

  late final bool supportsFolderManifest = _hasFolderManifest();

  /// Borrow only for the matching object session, while this store is alive.
  int get objectStoreHandle {
    _requireLive();
    return _handle;
  }

  bool _hasFolderManifest() {
    final version = _api.library
        .lookupFunction<Uint32 Function(), int Function()>(
          'gs_sdk_abi_version',
        );
    if (version() < 0x00010087) return false;
    final features = _api.library
        .lookupFunction<Uint64 Function(), int Function()>('gs_sdk_features')();
    return (features & 1) != 0 &&
        (features & (1048576 | 67108864 | (1 << 53))) != 0;
  }

  /// Opens one temporary peer round in this store's authenticated folder binding.
  /// Supply a fresh scan ID to initiate, or null to adopt the first authorized
  /// incoming page's ID. Borrowed bound-folder stores use this same entry.
  int beginFolderManifest({
    required String instanceId,
    required String groupId,
    required String localInstallationId,
    required String peerDeviceId,
    required String peerInstallationId,
    required String peerReplicaId,
    String? scanId,
  }) => _beginExchange(
    'gs_folder_manifest_begin',
    instanceId,
    groupId,
    localInstallationId,
    peerDeviceId,
    peerInstallationId,
    peerReplicaId,
    scanId,
  );

  /// Open on a dedicated object space after the peer's write grant is active.
  int beginObjectExchange({
    required String instanceId,
    required String groupId,
    required String localInstallationId,
    required String peerDeviceId,
    required String peerInstallationId,
    required String peerReplicaId,
  }) => _beginExchange(
    'gs_object_exchange_begin',
    instanceId,
    groupId,
    localInstallationId,
    peerDeviceId,
    peerInstallationId,
    peerReplicaId,
    null,
  );

  Uint8List? takeObjectFrame(int round) => takeFolderManifest(round);
  void endObjectExchange(int round) => endFolderManifest(round);

  int _beginExchange(
    String symbol,
    String instanceId,
    String groupId,
    String localInstallationId,
    String peerDeviceId,
    String peerInstallationId,
    String peerReplicaId,
    String? scanId,
  ) {
    _requireLive();
    if (!supportsFolderManifest || !_api.library.providesSymbol(symbol)) {
      throw const GlobalSendNativeException(4);
    }
    final begin = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_FolderManifestBinding>,
            Pointer<Uint64>,
          ),
          int Function(int, Pointer<_FolderManifestBinding>, Pointer<Uint64>)
        >(symbol);
    return using((arena) {
      final binding = arena<_FolderManifestBinding>();
      final value = binding.ref;
      value.structSize = sizeOf<_FolderManifestBinding>();
      value.instanceId = _linkString(instanceId, 128, arena);
      value.groupId = _linkString(groupId, 128, arena);
      value.localInstallationId = _linkString(localInstallationId, 128, arena);
      value.peerDeviceId = _linkString(peerDeviceId, 128, arena);
      value.peerInstallationId = _linkString(peerInstallationId, 128, arena);
      value.peerReplicaId = _linkString(peerReplicaId, 128, arena);
      value.scanId = scanId == null
          ? _batchText('', arena)
          : _linkString(scanId, 128, arena);
      final output = arena<Uint64>();
      _textCheck(begin(_handle, binding, output));
      return output.value;
    });
  }

  /// Consumes one in-memory peer page. Null means no page, never an empty tree.
  /// Receiving a page neither writes files nor confirms a common baseline.
  Uint8List? takeFolderManifest(int round) {
    _requireLive();
    if (!supportsFolderManifest) throw const GlobalSendNativeException(4);
    _unsigned(round, 'round');
    if (round == 0) throw const GlobalSendNativeException(1);
    final take = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_folder_manifest_take');
    return using((arena) {
      final required = arena<UintPtr>();
      final status = take(_handle, round, nullptr, 0, required);
      if (status == NativeCallStatus.noContent.index) return null;
      if (status != NativeCallStatus.bufferTooSmall.index) {
        _textCheck(status);
        return Uint8List(0);
      }
      final capacity = required.value;
      final buffer = arena<Uint8>(capacity);
      final copied = take(_handle, round, buffer, capacity, required);
      if (copied == NativeCallStatus.noContent.index) return null;
      _textCheck(copied);
      return Uint8List.fromList(buffer.asTypedList(required.value));
    });
  }

  /// Releases this temporary round on cancellation, completion or rebinding.
  void endFolderManifest(int round) {
    _requireLive();
    if (!supportsFolderManifest) throw const GlobalSendNativeException(4);
    _unsigned(round, 'round');
    if (round == 0) throw const GlobalSendNativeException(1);
    final end = _api.library
        .lookupFunction<Int32 Function(Uint64, Uint64), int Function(int, int)>(
          'gs_folder_manifest_end',
        );
    _textCheck(end(_handle, round));
  }

  /// Keep the original ID after an unknown outcome. Reconcile before retrying.
  /// Exact replay preserves queue progress; changed content throws conflict.
  void submit({
    required String batchId,
    required Uint8List payload,
    required List<String> targets,
    List<NativeBatchAttachment> attachments = const [],
  }) {
    _requireLive();
    using((arena) {
      final request = _encodeBatchRequest(
        arena,
        batchId,
        payload,
        targets,
        attachments,
      );
      _textCheck(_api.submit(_handle, request));
    });
  }

  /// True confirms admission; false confirms absence and allows original retry.
  bool reconcile(String batchId) {
    _requireLive();
    return using((arena) {
      final status = _api.reconcile(_handle, _batchText(batchId, arena));
      if (status == NativeCallStatus.noContent.index) return false;
      _textCheck(status);
      return true;
    });
  }

  NativeBatchProgress? progress(String batchId, String targetId) {
    _requireLive();
    return using((arena) {
      final result = arena<_BatchProgress>();
      result.ref.structSize = sizeOf<_BatchProgress>();
      final status = _api.progress(
        _handle,
        _batchText(batchId, arena),
        _batchText(targetId, arena),
        result,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final value = result.ref;
      if (value.stage < 1 ||
          value.stage > NativeBatchStage.values.length ||
          (value.cancelled != 0 && value.cancelled != 1)) {
        throw StateError('Invalid native batch progress');
      }
      return (
        stage: NativeBatchStage.values[value.stage - 1],
        cancelled: value.cancelled == 1,
      );
    });
  }

  bool get supportsOutboundByteProgress =>
      _api.library.providesSymbol('gs_batch_get_outbound_bytes');

  /// Safe during source serving; no journal read, mutation or center request.
  /// Null means unknown, including after process restart or metric eviction.
  /// Counts only direct attachment HTTPS body writes in this first version.
  NativeOutboundBytes? outboundByteProgress(
    String batchId,
    String targetDeviceId,
    String targetInstallationId,
  ) {
    if (_closed) throw StateError('Batch store is closed');
    if (!supportsOutboundByteProgress) throw const GlobalSendNativeException(4);
    final query = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<_BatchOutboundBytes>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<_BatchOutboundBytes>,
          )
        >('gs_batch_get_outbound_bytes');
    return using((arena) {
      final result = arena<_BatchOutboundBytes>();
      result.ref.structSize = sizeOf<_BatchOutboundBytes>();
      final status = query(
        _handle,
        _batchText(batchId, arena),
        _batchText(targetDeviceId, arena),
        _batchText(targetInstallationId, arena),
        result,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final value = result.ref;
      if (value.sentUniqueBytes > value.totalBytes ||
          value.sentWireBytes < value.sentUniqueBytes) {
        throw StateError('Invalid native outbound byte progress');
      }
      return (
        totalBytes: value.totalBytes,
        sentUniqueBytes: value.sentUniqueBytes,
        sentWireBytes: value.sentWireBytes,
      );
    });
  }

  /// Actual stored provider proof, or null while no application proof exists.
  Uint8List? applicationReceipt(String batchId, String targetId) {
    _requireLive();
    return using((arena) {
      final batch = _batchText(batchId, arena);
      final target = _batchText(targetId, arena);
      final required = arena<UintPtr>();
      final status = _api.receipt(_handle, batch, target, nullptr, 0, required);
      if (status == NativeCallStatus.noContent.index) return null;
      if (status != NativeCallStatus.bufferTooSmall.index) {
        _textCheck(status);
        return Uint8List(0);
      }
      final buffer = arena<Uint8>(required.value);
      _textCheck(
        _api.receipt(_handle, batch, target, buffer, required.value, required),
      );
      return Uint8List.fromList(buffer.asTypedList(required.value));
    });
  }

  /// Null selects all unfinished targets; an empty list selects none.
  void cancel(String batchId, {List<String>? targets}) {
    _requireLive();
    using(
      (arena) => _textCheck(
        _api.cancel(
          _handle,
          _batchText(batchId, arena),
          targets == null ? nullptr : _batchTargets(targets, arena),
          targets?.length ?? 0,
        ),
      ),
    );
  }

  /// Failed close leaves this handle live, so unknown admission can reconcile.
  void close() {
    if (_closed) return;
    _requireLive();
    _textCheck(_api.close(_handle));
    _closed = true;
  }
}

_IdentityView _batchText(String value, Arena arena) {
  GlobalSendNative._requireValidUtf16(value);
  return _identityBytes(utf8.encode(value), arena);
}

Pointer<_IdentityView> _batchTargets(List<String> targets, Arena arena) {
  // A nonnull zero-length selection means cancel none, unlike null = all.
  final output = arena<_IdentityView>(targets.isEmpty ? 1 : targets.length);
  for (var i = 0; i < targets.length; i++) {
    output[i] = _batchText(targets[i], arena);
  }
  return output;
}

Pointer<_BatchRequest> _encodeBatchRequest(
  Arena arena,
  String batchId,
  Uint8List payload,
  List<String> targets,
  List<NativeBatchAttachment> attachments,
) {
  final request = arena<_BatchRequest>();
  final value = request.ref;
  value.structSize = sizeOf<_BatchRequest>();
  value.batchId = _batchText(batchId, arena);
  value.payload = _identityBytes(payload, arena);
  value.targets = _batchTargets(targets, arena);
  value.targetCount = targets.length;
  value.attachmentCount = attachments.length;
  if (attachments.isNotEmpty) {
    value.attachments = arena<_BatchAttachment>(attachments.length);
    for (var i = 0; i < attachments.length; i++) {
      final source = attachments[i];
      _unsigned(source.byteLength, 'byteLength');
      final destination = value.attachments[i];
      destination.attachmentId = _batchText(source.attachmentId, arena);
      destination.absolutePath = _batchText(source.absolutePath, arena);
      destination.byteLength = source.byteLength;
    }
  }
  return request;
}

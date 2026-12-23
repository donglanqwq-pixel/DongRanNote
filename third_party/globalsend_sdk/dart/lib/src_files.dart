part of 'globalsend_native.dart';

const nativeFileInboxSpace = 'globalsend.files';
const nativeFileTransferService = 'fileTransfer';

typedef NativeFileRecipientPage = ({
  List<NativeLinkEndpoint> recipients,
  String? nextAfter,
});

extension NativeDirectoryFileRecipients on NativeDirectoryPage {
  /// Reads the verified installation identities, not a permission to write.
  /// The source can be the center directory or a verified LAN discovery page.
  NativeFileRecipientPage fileRecipients({String? deviceId}) {
    _requireLive();
    if (service != nativeFileTransferService) {
      throw const GlobalSendNativeException(1);
    }
    final page = jsonDecode(utf8.decode(copyJson())) as Map<String, dynamic>;
    if (page['service'] != nativeFileTransferService) {
      throw GlobalSendNativeException(NativeCallStatus.protocolError.index);
    }
    return (
      recipients: List.unmodifiable([
        for (final device in page['devices'] as List)
          if (deviceId == null || device['deviceId'] == deviceId)
            for (final install in device['installations'] as List)
              if ((install['capabilities'] as List).contains('receiveFiles'))
                NativeLinkEndpoint(
                  deviceId: device['deviceId'] as String,
                  applicationId: install['applicationId'] as String,
                  installationId: install['installationId'] as String,
                ),
      ]),
      nextAfter: page['nextAfter'] as String?,
    );
  }
}

/// Process-local reference to the original writable store, not a new owner.
typedef NativeFileSubmitWork = ({int storeId});

/// Host-owned source, kept stable until synchronous admission finishes.
final class NativeFileSource {
  const NativeFileSource({
    required this.fileId,
    required this.displayName,
    this.mediaType = '',
    required this.absolutePath,
    required this.byteLength,
  });
  final String fileId, displayName, mediaType, absolutePath;
  final int byteLength;
}

typedef NativeReceivedFile = ({
  String fileId,
  String displayName,
  String mediaType,
  String sha256,
  int byteLength,
});

final class _FileSource extends Struct {
  external _IdentityView fileId;
  external _IdentityView displayName;
  external _IdentityView mediaType;
  external _IdentityView absolutePath;
  @Uint64()
  external int byteLength;
}

final class _FileRequest extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView requestId;
  external Pointer<_FileSource> files;
  @UintPtr()
  external int fileCount;
}

final class _FileReceived extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView fileId;
  external _IdentityView displayName;
  external _IdentityView mediaType;
  external _IdentityView sha256;
  @Uint64()
  external int byteLength;
}

bool _supportsFiles(DynamicLibrary library) {
  final version = library.lookupFunction<Uint32 Function(), int Function()>(
    'gs_sdk_abi_version',
  )();
  final features = library.lookupFunction<Uint64 Function(), int Function()>(
    'gs_sdk_features',
  )();
  return version >> 16 == 1 &&
      (version & 65535) >= 36 &&
      (features & 34359738368) != 0;
}

void _requireFiles(DynamicLibrary library) {
  if (!_supportsFiles(library)) throw const GlobalSendNativeException(4);
}

extension GlobalSendFileOperations on GlobalSendNative {
  /// Publish only the approved devices for this file receiver. Run on a worker
  /// while the original center owner is alive; an empty audience withdraws only
  /// fileTransfer, leaving other services on the installation untouched.
  int? updateFileDirectoryForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    required String address,
    required int port,
    required List<String> audience,
  }) {
    final center = NativeCenterClient._(_CenterApi(this), work._centerId);
    if (audience.isEmpty) {
      center.withdrawDirectory(groupId, service: nativeFileTransferService);
      return null;
    }
    return center.publishDirectory(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'groupId': groupId,
            'audience': audience,
            'addresses': [
              {'ip': address, 'port': port},
            ],
            'capabilities': ['receiveFiles'],
            'service': nativeFileTransferService,
          }),
        ),
      ),
    );
  }

  bool get supportsFileTransfer => _supportsFiles(_library);
  bool get supportsDeviceFileTransfer =>
      supportsFileTransfer &&
      abiVersion >= 0x0001005c &&
      (supportsWindowsBatchReceiver ||
          (abiVersion >= 0x0001005d &&
              (featureBits & (67108864 | 9007199254740992)) != 0)) &&
      _library.providesSymbol('gs_file_submit_device');

  /// Queries a verified online file directory on the original owner's worker.
  /// Keep that owner alive until this call returns; the borrowed client is not
  /// closed and no new identity, session or persistent store is opened.
  NativeFileRecipientPage listFileRecipientsForCenterWork(
    NativeCenterRefreshWork work, {
    required String groupId,
    String? after,
    String? deviceId,
  }) {
    final center = NativeCenterClient._(_CenterApi(this), work._centerId);
    final page = center.openDirectoryPage(
      groupId,
      service: nativeFileTransferService,
      after: after,
    );
    try {
      final result = page.fileRecipients(deviceId: deviceId);
      return (
        recipients: List.unmodifiable(
          result.recipients.where(
            (peer) => !center.peerDenied(
              groupId,
              peer.deviceId,
              peer.applicationId,
              peer.installationId,
            ),
          ),
        ),
        nextAfter: result.nextAfter,
      );
    } finally {
      page.close();
    }
  }

  /// Read the admission sequence on the same worker that stages the files.
  int fileSequenceForWork(NativeFileSubmitWork work) =>
      _fileSequence(_library, work.storeId);

  /// Stage and atomically queue files on a worker using the same SDK library.
  /// Keep the original store and source files alive until the worker returns.
  void submitFilesWork(
    NativeFileSubmitWork work, {
    required String requestId,
    required List<NativeFileSource> files,
    required NativeDispatchPlan plan,
    required int expectedSequence,
  }) => _submitFiles(
    _library,
    work.storeId,
    requestId,
    files,
    plan,
    expectedSequence,
  );

  /// Stage a file request for a device without selecting a receiving app.
  /// Use the platform file-controls dispatcher to drive the same queued ID.
  void submitFilesToDeviceWork(
    NativeFileSubmitWork work, {
    required String requestId,
    required List<NativeFileSource> files,
    required String instanceId,
    required String groupId,
    required String deviceId,
    required int expectedSequence,
  }) {
    if (!supportsDeviceFileTransfer) {
      throw const GlobalSendNativeException(4);
    }
    _unsigned(work.storeId, 'storeId');
    _unsigned(expectedSequence, 'expectedSequence');
    final call = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_FileRequest>,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Int64,
          ),
          int Function(
            int,
            Pointer<_FileRequest>,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            int,
          )
        >('gs_file_submit_device');
    using((arena) {
      _textCheck(
        call(
          work.storeId,
          _fileRequest(requestId, files, arena),
          _batchText(instanceId, arena),
          _batchText(groupId, arena),
          _batchText(deviceId, arena),
          expectedSequence,
        ),
      );
    });
  }
}

int _fileSequence(DynamicLibrary library, int storeId) {
  _requireFiles(library);
  _unsigned(storeId, 'storeId');
  final call = library
      .lookupFunction<
        Int32 Function(Uint64, Pointer<Int64>),
        int Function(int, Pointer<Int64>)
      >('gs_file_sequence');
  return using((arena) {
    final output = arena<Int64>();
    _textCheck(call(storeId, output));
    return output.value;
  });
}

Pointer<_FileRequest> _fileRequest(
  String requestId,
  List<NativeFileSource> files,
  Arena arena,
) {
  final request = arena<_FileRequest>();
  request.ref.structSize = sizeOf<_FileRequest>();
  request.ref.requestId = _batchText(requestId, arena);
  request.ref.fileCount = files.length;
  if (files.isNotEmpty) {
    request.ref.files = arena<_FileSource>(files.length);
    for (var i = 0; i < files.length; i++) {
      final source = files[i], destination = request.ref.files[i];
      _unsigned(source.byteLength, 'byteLength');
      destination.fileId = _batchText(source.fileId, arena);
      destination.displayName = _batchText(source.displayName, arena);
      destination.mediaType = _batchText(source.mediaType, arena);
      destination.absolutePath = _batchText(source.absolutePath, arena);
      destination.byteLength = source.byteLength;
    }
  }
  return request;
}

void _submitFiles(
  DynamicLibrary library,
  int storeId,
  String requestId,
  List<NativeFileSource> files,
  NativeDispatchPlan plan,
  int expectedSequence,
) {
  _requireFiles(library);
  _unsigned(storeId, 'storeId');
  if (plan.service != 'fileTransfer' || plan.deviceDefault) {
    throw const GlobalSendNativeException(1);
  }
  _unsigned(expectedSequence, 'expectedSequence');
  final call = library
      .lookupFunction<
        Int32 Function(
          Uint64,
          Pointer<_FileRequest>,
          Pointer<_DispatchPlan>,
          Int64,
        ),
        int Function(int, Pointer<_FileRequest>, Pointer<_DispatchPlan>, int)
      >('gs_file_submit_dispatched');
  using((arena) {
    final request = _fileRequest(requestId, files, arena);
    final routing = arena<_DispatchPlan>();
    routing.ref.structSize = sizeOf<_DispatchPlan>();
    routing.ref.instanceId = _batchText(plan.instanceId, arena);
    routing.ref.groupId = _batchText(plan.groupId, arena);
    routing.ref.targetCount = plan.targets.length;
    if (plan.targets.isNotEmpty) {
      routing.ref.targets = arena<_DispatchTarget>(plan.targets.length);
      for (var i = 0; i < plan.targets.length; i++) {
        final source = plan.targets[i], destination = routing.ref.targets[i];
        destination.deviceId = _batchText(source.deviceId, arena);
        destination.applicationId = _batchText(source.applicationId, arena);
        destination.installationId = _batchText(source.installationId, arena);
        destination.spaceId = _batchText(source.spaceId, arena);
      }
    }
    _textCheck(call(storeId, request, routing, expectedSequence));
  });
}

extension NativeFileStoreOperations on NativeBatchStore {
  int get fileSequence {
    _requireLive();
    return _fileSequence(_api.library, _handle);
  }

  /// Keep this store open until the worker returns. Never persist this ID.
  NativeFileSubmitWork createFileSubmitWork() {
    _requireLive();
    _requireFiles(_api.library);
    return (storeId: _handle);
  }

  /// Synchronous local admission. OK means queued; use the existing
  /// progress/recovery/cancel APIs with this original request ID.
  void submitFiles({
    required String requestId,
    required List<NativeFileSource> files,
    required NativeDispatchPlan plan,
    required int expectedSequence,
  }) {
    _requireLive();
    _submitFiles(
      _api.library,
      _handle,
      requestId,
      files,
      plan,
      expectedSequence,
    );
  }

  /// Only authenticated durable inbound file requests produce an application.
  /// Record the complete key and saved result atomically before confirm.
  NativeBatchApplication? prepareFiles({
    required String sourceReplicaId,
    required String requestId,
    required String businessEpoch,
  }) {
    _requireLive();
    _requireFiles(_api.library);
    final prepare = _api.library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
            Pointer<_BatchApplicationInfo>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
            Pointer<_BatchApplicationInfo>,
          )
        >('gs_file_prepare_application');
    final api = _BatchApplicationApi(_api.library);
    return using((arena) {
      final handle = arena<Uint64>();
      final info = arena<_BatchApplicationInfo>();
      info.ref.structSize = sizeOf<_BatchApplicationInfo>();
      final status = prepare(
        _handle,
        _batchText(sourceReplicaId, arena),
        _batchText(requestId, arena),
        _batchText(businessEpoch, arena),
        handle,
        info,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      try {
        final value = info.ref, key = value.key;
        if (value.alreadyConfirmed != 0 && value.alreadyConfirmed != 1) {
          throw StateError('Invalid native application confirmation state');
        }
        return NativeBatchApplication._(
          api,
          handle.value,
          NativeBatchApplicationKey(
            applicationId: _folderString(key.applicationId),
            spaceId: _folderString(key.spaceId),
            replicaId: _folderString(key.replicaId),
            businessEpoch: _folderString(key.businessEpoch),
            sourceReplicaId: _folderString(key.sourceReplicaId),
            batchId: _folderString(key.batchId),
            contentDigest: Uint8List.fromList([
              for (var i = 0; i < 32; i++) key.contentDigest[i],
            ]),
          ),
          value.payloadBytes,
          value.attachmentCount,
          value.alreadyConfirmed == 1,
        );
      } catch (_) {
        api.release(handle.value);
        rethrow;
      }
    });
  }
}

extension NativeFileApplicationOperations on NativeBatchApplication {
  NativeReceivedFile? fileEntry(int index) {
    _requireLive();
    _requireFiles(_api.library);
    _unsigned(index, 'index');
    final entry = _api.library
        .lookupFunction<
          Int32 Function(Uint64, UintPtr, Pointer<_FileReceived>),
          int Function(int, int, Pointer<_FileReceived>)
        >('gs_file_application_entry');
    return using((arena) {
      final output = arena<_FileReceived>();
      output.ref.structSize = sizeOf<_FileReceived>();
      final status = entry(_handle, index, output);
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final value = output.ref;
      return (
        fileId: _folderString(value.fileId),
        displayName: _folderString(value.displayName),
        mediaType: _folderString(value.mediaType),
        sha256: _folderString(value.sha256),
        byteLength: value.byteLength,
      );
    });
  }

  /// Synchronous speculative copy on the worker, into a private temporary file.
  /// Publish only after success. False cancels; Dart errors rethrow after C exits.
  void copyFile(int index, {required bool Function(Uint8List) onChunk}) {
    _copyFile(_api.library, createFileCopyWork(index), onChunk);
  }

  /// Keep this application open until the worker returns. Never persist IDs.
  NativeFileCopyWork createFileCopyWork(int index) {
    _requireLive();
    _requireFiles(_api.library);
    _unsigned(index, 'index');
    return (applicationId: _handle, index: index);
  }
}

typedef NativeFileCopyWork = ({int applicationId, int index});

extension GlobalSendFileCopyOperations on GlobalSendNative {
  /// Run on a worker with the same packaged library and a live application.
  void copyFileWork(
    NativeFileCopyWork work, {
    required bool Function(Uint8List) onChunk,
  }) {
    _requireFiles(_library);
    _unsigned(work.applicationId, 'applicationId');
    _unsigned(work.index, 'index');
    _copyFile(_library, work, onChunk);
  }
}

void _copyFile(
  DynamicLibrary library,
  NativeFileCopyWork work,
  bool Function(Uint8List) onChunk,
) {
  final copy = library
      .lookupFunction<
        Int32 Function(
          Uint64,
          UintPtr,
          Pointer<Void>,
          Pointer<NativeFunction<_BatchAttachmentSink>>,
        ),
        int Function(
          int,
          int,
          Pointer<Void>,
          Pointer<NativeFunction<_BatchAttachmentSink>>,
        )
      >('gs_file_application_copy');
  Object? failure;
  StackTrace? failureStack;
  final callback = NativeCallable<_BatchAttachmentSink>.isolateLocal((
    Pointer<Void> _,
    Pointer<Uint8> bytes,
    int length,
  ) {
    try {
      return onChunk(Uint8List.fromList(bytes.asTypedList(length))) ? 0 : 15;
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
      return 3;
    }
  }, exceptionalReturn: 3);
  try {
    final status = copy(
      work.applicationId,
      work.index,
      nullptr,
      callback.nativeFunction,
    );
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
    _textCheck(status);
  } finally {
    callback.close();
  }
}

extension NativeDirectoryFileWriteApproval on NativeDirectoryPage {
  /// Invoke after explicit local approval, using a verified fileTransfer page.
  /// Existing batch-grant management APIs get/revoke this store-scoped grant.
  NativeBatchGrantState approveListedFileWrite({
    required String installationId,
    required NativeBatchStore store,
    required int expiresAtMs,
    required NativeBatchGrantVersion expectedVersion,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    store._requireLive();
    final library = _center._api.core._library;
    _requireFiles(library);
    final approve = library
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
        >('gs_center_approve_listed_file_write');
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

extension NativeCenterFileSenderApproval on NativeCenterClient {
  /// Call on the host worker only after explicit user approval of this exact
  /// roster installation. Requires an online center session, but no sender
  /// listener or directory advertisement. Does not clear cached peer denials.
  /// Get/revoke through the existing store-scoped batch grant APIs.
  NativeBatchGrantState approveFileSender({
    required String groupId,
    required NativeLinkEndpoint sender,
    required NativeBatchStore store,
    required int expiresAtMs,
    required NativeBatchGrantVersion expectedVersion,
    required NativeKnownRevoked knownRevoked,
  }) {
    _requireLive();
    store._requireLive();
    final library = _api.core._library;
    _requireFiles(library);
    const receiverFeatures = 2097152 | 134217728;
    if ((_api.core.featureBits & receiverFeatures) == 0) {
      throw const GlobalSendNativeException(4);
    }
    final approve = library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Uint64,
            Int64,
            _BatchGrantVersion,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchGrantState>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<_LinkEndpoint>,
            int,
            int,
            _BatchGrantVersion,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
            Pointer<_BatchGrantState>,
          )
        >('gs_center_approve_file_sender');
    return _withWindowsBatchHost(this, store, knownRevoked, (
      arena,
      revoked,
      rethrowTrust,
    ) {
      final endpoint = arena<_LinkEndpoint>();
      endpoint.ref
        ..deviceId = _linkString(sender.deviceId, _identityMaxIdBytes, arena)
        ..applicationId = _linkString(
          sender.applicationId,
          _identityMaxIdBytes,
          arena,
        )
        ..installationId = _linkString(
          sender.installationId,
          _identityMaxIdBytes,
          arena,
        );
      final output = arena<_BatchGrantState>();
      final status = approve(
        _handle,
        _linkString(groupId, _identityMaxIdBytes, arena),
        endpoint,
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

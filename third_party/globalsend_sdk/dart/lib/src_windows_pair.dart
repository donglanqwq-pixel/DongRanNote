part of 'globalsend_native.dart';

typedef NativeWindowsFolderPairStatus = ({
  int sent,
  int written,
  int conflicts,
  int deferred,
  int lastSentMs,
  int lastWrittenMs,
  bool more,
  bool changed,
});

/// Borrowed within the same trusted process. Keep the page, center and store
/// alive until the worker returns; this record grants no additional access.
typedef NativeWindowsFolderPairDelivery = ({
  int centerId,
  int pageId,
  int storeId,
  int round,
  String groupId,
  String installationId,
});

final class _WindowsFolderPairOptions extends Struct {
  @UintPtr()
  external int structSize;
  external _FolderManifestBinding peer;
  external _IdentityView database;
  external _IdentityView rootPath;
  external _IdentityView rootKey;
  external _IdentityView rulesJson;
  @Int32()
  external int allowSend;
  @Int32()
  external int allowReceive;
  @Int32()
  external int newBinding;
  @Int32()
  external int recycle;
  @Int32()
  external int trashDays;
  @Int32()
  external int trashMiB;
}

final class _WindowsFolderPairStatus extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int sent;
  @Uint64()
  external int written;
  @Uint64()
  external int conflicts;
  @Uint64()
  external int deferred;
  @Int64()
  external int lastSentMs;
  @Int64()
  external int lastWrittenMs;
  @Int32()
  external int more;
  @Int32()
  external int changed;
}

extension NativeWindowsFolderPairs on GlobalSendNative {
  bool get supportsWindowsFolderPair =>
      abiVersion >= 0x00010088 &&
      _library.providesSymbol('gs_folder_pair_open_windows') &&
      _library.providesSymbol('gs_folder_pair_next') &&
      _library.providesSymbol('gs_folder_pair_read_status');

  int openWindowsFolderPair({
    required NativeBatchStore store,
    required String instanceId,
    required String groupId,
    required String localInstallationId,
    required NativeFolderDispatchTarget peer,
    required String database,
    required String rootPath,
    required String rootKey,
    required String rulesJson,
    required bool allowSend,
    required bool allowReceive,
    required bool newBinding,
    bool recycle = true,
    int trashDays = 30,
    int trashMiB = 1024,
  }) {
    store._requireLive();
    RangeError.checkValueInInterval(trashDays, 1, 0x7fffffff, 'trashDays');
    RangeError.checkValueInInterval(trashMiB, 1, 0x7fffffff, 'trashMiB');
    if (!supportsWindowsFolderPair) throw const GlobalSendNativeException(4);
    final open = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_WindowsFolderPairOptions>,
            Pointer<Uint64>,
          ),
          int Function(int, Pointer<_WindowsFolderPairOptions>, Pointer<Uint64>)
        >('gs_folder_pair_open_windows');
    return using((a) {
      final options = a<_WindowsFolderPairOptions>();
      final value = options.ref;
      value.structSize = sizeOf<_WindowsFolderPairOptions>();
      value.peer.structSize = sizeOf<_FolderManifestBinding>();
      value.peer.instanceId = _linkString(instanceId, 128, a);
      value.peer.groupId = _linkString(groupId, 128, a);
      value.peer.localInstallationId = _linkString(localInstallationId, 128, a);
      value.peer.peerDeviceId = _linkString(peer.deviceId, 128, a);
      value.peer.peerInstallationId = _linkString(peer.installationId, 128, a);
      value.peer.peerReplicaId = _linkString(peer.replicaId, 128, a);
      value.peer.scanId = _batchText('', a);
      value.database = _batchText(database, a);
      value.rootPath = _batchText(rootPath, a);
      value.rootKey = _batchText(rootKey, a);
      value.rulesJson = _batchText(rulesJson, a);
      value.allowSend = allowSend ? 1 : 0;
      value.allowReceive = allowReceive ? 1 : 0;
      value.newBinding = newBinding ? 1 : 0;
      value.recycle = recycle ? 1 : -1;
      value.trashDays = trashDays;
      value.trashMiB = trashMiB;
      final round = a<Uint64>();
      _textCheck(open(store._handle, options, round));
      return round.value;
    });
  }

  /// Metadata only. A returned page is not a file application receipt.
  Uint8List? nextWindowsFolderPair(
    NativeDispatchWork work,
    int round, {
    required bool start,
    bool incremental = false,
  }) {
    final next = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int32,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_folder_pair_next');
    return using((a) {
      final required = a<UintPtr>();
      final status = next(
        work.storeId,
        round,
        start ? (incremental ? 2 : 1) : 0,
        nullptr,
        0,
        required,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      if (status != NativeCallStatus.bufferTooSmall.index) _textCheck(status);
      final buffer = a<Uint8>(required.value);
      _textCheck(
        next(work.storeId, round, 0, buffer, required.value, required),
      );
      return Uint8List.fromList(buffer.asTypedList(required.value));
    });
  }

  NativeWindowsFolderPairStatus readWindowsFolderPairStatus(
    NativeDispatchWork work,
    int round,
  ) {
    final read = _library
        .lookupFunction<
          Int32 Function(Uint64, Uint64, Pointer<_WindowsFolderPairStatus>),
          int Function(int, int, Pointer<_WindowsFolderPairStatus>)
        >('gs_folder_pair_read_status');
    return using((a) {
      final result = a<_WindowsFolderPairStatus>();
      result.ref.structSize = sizeOf<_WindowsFolderPairStatus>();
      _textCheck(read(work.storeId, round, result));
      final r = result.ref;
      return (
        sent: r.sent,
        written: r.written,
        conflicts: r.conflicts,
        deferred: r.deferred,
        lastSentMs: r.lastSentMs,
        lastWrittenMs: r.lastWrittenMs,
        more: r.more != 0,
        changed: r.changed != 0,
      );
    });
  }

  void sendWindowsFolderPairPage(
    NativeWindowsFolderPairDelivery work,
    Uint8List manifest, {
    int connectTimeoutMs = 5000,
    int ioTimeoutMs = 5000,
  }) {
    final send = _library
        .lookupFunction<_FolderManifestSendC, _FolderManifestSendDart>(
          'gs_center_send_listed_folder_manifest_windows',
        );
    _withBatchRevocation(
      (peer) => peerDeniedForCenterWork(
        centerId: work.centerId,
        groupId: work.groupId,
        peer: peer,
      ),
      (revoked, rethrowFailure) {
        using((a) {
          final status = send(
            work.centerId,
            work.pageId,
            _linkString(work.installationId, 128, a),
            work.storeId,
            work.round,
            _identityBytes(manifest, a),
            connectTimeoutMs,
            ioTimeoutMs,
            nullptr,
            revoked,
          );
          rethrowFailure();
          _textCheck(status);
        });
      },
    );
  }
}

extension NativeDirectoryFolderPairWork on NativeDirectoryPage {
  NativeWindowsFolderPairDelivery createWindowsFolderPairDelivery({
    required NativeBatchStore store,
    required int round,
    required String installationId,
  }) {
    _requireLive();
    store._requireLive();
    if (service != 'syncBatch') throw const GlobalSendNativeException(1);
    return (
      centerId: _center._handle,
      pageId: _handle,
      storeId: store._handle,
      round: round,
      groupId: groupId,
      installationId: installationId,
    );
  }
}

typedef NativeWindowsPairInventoryEntry = ({
  String objectId,
  String token,
  String path,
  int bytes,
  int recordedAtMs,
  int kind,
  bool available,
});

final class _PairInventoryEntry extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView objectId;
  external _IdentityView token;
  external _IdentityView path;
  @Uint64()
  external int bytes;
  @Int64()
  external int recordedAtMs;
  @Int32()
  external int kind;
  @Int32()
  external int available;
}

typedef _PairInventorySink = Int32 Function(
  Pointer<Void>,
  Pointer<_PairInventoryEntry>,
);

extension NativeWindowsPairRecovery on GlobalSendNative {
  List<NativeWindowsPairInventoryEntry> windowsPairInventory(
    NativeDispatchWork work,
    int round,
  ) {
    final call = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_PairInventorySink>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_PairInventorySink>>,
          )
        >('gs_folder_pair_inventory');
    final rows = <NativeWindowsPairInventoryEntry>[];
    Object? failure;
    StackTrace? trace;
    final emit = NativeCallable<_PairInventorySink>.isolateLocal((
      Pointer<Void> _,
      Pointer<_PairInventoryEntry> pointer,
    ) {
      try {
        final r = pointer.ref;
        if (r.structSize < sizeOf<_PairInventoryEntry>() ||
            (r.kind != 1 && r.kind != 2))
          throw StateError('Invalid pair inventory');
        rows.add((
          objectId: _copyLinkId(r.objectId),
          token: _copyLinkId(r.token),
          path: utf8.decode(r.path.data.asTypedList(r.path.length)),
          bytes: r.bytes,
          recordedAtMs: r.recordedAtMs,
          kind: r.kind,
          available: r.available != 0,
        ));
        return 1;
      } catch (e, s) {
        failure = e;
        trace = s;
        return 0;
      }
    }, exceptionalReturn: 0);
    try {
      final status = call(work.storeId, round, nullptr, emit.nativeFunction);
      if (failure != null) Error.throwWithStackTrace(failure!, trace!);
      _textCheck(status);
      return rows;
    } finally {
      emit.close();
    }
  }

  void readWindowsPairArchive(
    NativeDispatchWork work,
    int round, {
    required int kind,
    required String objectId,
    required String token,
    required bool Function(Uint8List) onChunk,
  }) {
    final call = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int32,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            int,
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_pair_read');
    Object? failure;
    StackTrace? trace;
    final emit = NativeCallable<_FolderHistoryChunk>.isolateLocal((
      Pointer<Void> _,
      _IdentityView bytes,
    ) {
      try {
        return onChunk(Uint8List.fromList(bytes.data.asTypedList(bytes.length)))
            ? 1
            : 0;
      } catch (e, s) {
        failure = e;
        trace = s;
        return 0;
      }
    }, exceptionalReturn: 0);
    try {
      final status = using(
        (a) => call(
          work.storeId,
          round,
          kind,
          _batchText(objectId, a),
          _batchText(token, a),
          nullptr,
          emit.nativeFunction,
        ),
      );
      if (failure != null) Error.throwWithStackTrace(failure!, trace!);
      _textCheck(status);
    } finally {
      emit.close();
    }
  }

  /// Local relative destination only; never overwrites an existing file.
  void restoreWindowsPairCopy(
    NativeDispatchWork work,
    int round, {
    required int kind,
    required String objectId,
    required String token,
    required String destination,
    required String stageToken,
  }) {
    final call = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int32,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          ),
          int Function(
            int,
            int,
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          )
        >('gs_folder_pair_restore_copy');
    using(
      (a) => _textCheck(
        call(
          work.storeId,
          round,
          kind,
          _batchText(objectId, a),
          _batchText(token, a),
          _batchText(destination, a),
          _batchText(stageToken, a),
        ),
      ),
    );
  }
}

extension NativeWindowsPairStore on GlobalSendNative {
  ({NativeBatchStore store, String rootIdentity}) openWindowsPairStore(
    NativeFolderWatchWork watch, {
    required String applicationId,
    required String privateDirectory,
    required int maxRecordBytes,
    required int maxAttachmentBytes,
    String? expectedRootIdentity,
  }) {
    if (!_library.providesSymbol('gs_folder_pair_open_store_windows'))
      throw const GlobalSendNativeException(4);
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
            _IdentityView,
            int,
            int,
            Pointer<Uint64>,
            Pointer<_FolderStoreBinding>,
          )
        >('gs_folder_pair_open_store_windows');
    return using((arena) {
      final handle = arena<Uint64>();
      final binding = arena<_FolderStoreBinding>();
      binding.ref.structSize = sizeOf<_FolderStoreBinding>();
      _textCheck(
        open(
          watch._handle,
          _batchText(applicationId, arena),
          _batchText(expectedRootIdentity ?? '', arena),
          _batchText(privateDirectory, arena),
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
}

extension NativeWindowsPairChanges on GlobalSendNative {
  String readWindowsPairChanges(
    NativeDispatchWork work,
    int round, {
    required bool scan,
  }) {
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int32,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderReviewJson>>,
          ),
          int Function(
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderReviewJson>>,
          )
        >('gs_folder_pair_read_changes');
    String? result;
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_FolderReviewJson>.isolateLocal(
      (Pointer<Void> _, _IdentityView json) => errors.capture(() {
        result = _folderString(json);
      }),
    );
    try {
      final status = read(
        work.storeId,
        round,
        scan ? 1 : 0,
        nullptr,
        callback.nativeFunction,
      );
      errors.rethrowIfFailed();
      _textCheck(status);
      if (result == null)
        throw StateError('Native pair review was not returned');
      return result!;
    } finally {
      callback.close();
    }
  }

  void approveWindowsPairChanges(
    NativeDispatchWork work,
    int round,
    int token,
  ) {
    final approve = _library
        .lookupFunction<
          Int32 Function(Uint64, Uint64, Int64),
          int Function(int, int, int)
        >('gs_folder_pair_approve_changes');
    _textCheck(approve(work.storeId, round, token));
  }
}

extension NativeWindowsPairConflict on GlobalSendNative {
  NativeFolderActiveConflict? firstWindowsPairConflict(
    NativeDispatchWork work,
    int round,
  ) {
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<NativeFunction<_ActiveFolderConflict>>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_ActiveFolderConflict>>,
          )
        >('gs_folder_pair_first_conflict');
    NativeFolderActiveConflict? result;
    final errors = _FolderCallbackErrors();
    final callback = NativeCallable<_ActiveFolderConflict>.isolateLocal(
      (Pointer<Void> _, _IdentityView path, int more) => errors.capture(() {
        result = (path: _folderString(path), hasMore: more != 0);
      }),
    );
    try {
      _textCheck(read(work.storeId, round, nullptr, callback.nativeFunction));
      errors.rethrowIfFailed();
      return result;
    } finally {
      callback.close();
    }
  }
}

extension NativeWindowsPairReview on GlobalSendNative {
  bool get supportsWindowsPairReview =>
      supportsWindowsFolderPair &&
      _library.providesSymbol('gs_folder_pair_review');
  bool get supportsWindowsPairInventory =>
      supportsWindowsFolderPair &&
      _library.providesSymbol('gs_folder_pair_inventory');
  bool get supportsWindowsPairArchiveRead =>
      supportsWindowsPairInventory &&
      _library.providesSymbol('gs_folder_pair_read');

  /// A complete local V1 packet, not authority to overwrite the current file.
  Uint8List? reviewWindowsPairArchive(
    NativeDispatchWork work,
    int round, {
    required int action,
    required String objectId,
    required String token,
  }) {
    if (!supportsWindowsPairReview) throw const GlobalSendNativeException(4);
    if (action < 2 || action > 5) throw const GlobalSendNativeException(1);
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int32,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            int,
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_pair_review');
    Uint8List? packet;
    final errors = _FolderCallbackErrors();
    final emit = NativeCallable<_FolderHistoryChunk>.isolateLocal((
      Pointer<Void> _,
      _IdentityView data,
    ) {
      var accepted = false;
      errors.capture(() {
        if (packet != null)
          throw const FormatException('Multiple pair review packets');
        packet = _folderBytes(data);
        accepted = true;
      });
      return accepted ? 1 : 0;
    }, exceptionalReturn: 0);
    try {
      final status = using(
        (a) => read(
          work.storeId,
          round,
          action,
          _folderText(objectId, a),
          _folderText(token, a),
          nullptr,
          emit.nativeFunction,
        ),
      );
      errors.rethrowIfFailed();
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      if (packet == null)
        throw const FormatException('Missing pair review packet');
      return packet;
    } finally {
      emit.close();
    }
  }
}

extension NativeWindowsPairConflictEditing on GlobalSendNative {
  Uint8List? readWindowsPairConflicts(
    NativeDispatchWork work,
    int round, {
    int after = 0,
  }) {
    if (after < 0) throw const GlobalSendNativeException(1);
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int64,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_pair_conflicts');
    Uint8List? result;
    final errors = _FolderCallbackErrors();
    final emit = NativeCallable<_FolderHistoryChunk>.isolateLocal((
      Pointer<Void> _,
      _IdentityView packet,
    ) {
      var accepted = false;
      errors.capture(() {
        if (result != null)
          throw const FormatException('Multiple pair conflict packets');
        result = _folderBytes(packet);
        accepted = true;
      });
      return accepted ? 1 : 0;
    }, exceptionalReturn: 0);
    try {
      final status = read(
        work.storeId,
        round,
        after,
        nullptr,
        emit.nativeFunction,
      );
      errors.rethrowIfFailed();
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      if (result == null)
        throw const FormatException('Missing pair conflict packet');
      return result;
    } finally {
      emit.close();
    }
  }

  /// Queues this exact reviewed choice. It is not a peer application receipt.
  void resolveWindowsPairConflict(
    NativeDispatchWork work,
    int round, {
    required String objectId,
    required String conflictId,
    required Uint8List reviewedHead,
    required Uint8List editedUtf8,
  }) {
    final resolve = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          )
        >('gs_folder_pair_resolve');
    using(
      (a) => _textCheck(
        resolve(
          work.storeId,
          round,
          _folderText(objectId, a),
          _folderText(conflictId, a),
          _identityBytes(reviewedHead, a),
          _identityBytes(editedUtf8, a),
        ),
      ),
    );
  }
}

typedef NativeWindowsPairRelayChoice = ({
  int token,
  String path,
  int bytes,
  bool approved,
});
typedef _PairRelayChoiceC = Void Function(
  Pointer<Void>,
  Int64,
  _IdentityView,
  Uint64,
  Int32,
);

extension NativeWindowsPairRelay on GlobalSendNative {
  NativeWindowsPairRelayChoice? windowsPairRelayChoice(
    NativeDispatchWork work,
    int round,
    Uint8List page,
  ) {
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_PairRelayChoiceC>>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_PairRelayChoiceC>>,
          )
        >('gs_folder_pair_relay_choice');
    NativeWindowsPairRelayChoice? result;
    final errors = _FolderCallbackErrors();
    final emit = NativeCallable<_PairRelayChoiceC>.isolateLocal(
      (
        Pointer<Void> _,
        int token,
        _IdentityView path,
        int bytes,
        int approved,
      ) => errors.capture(() {
        result = (
          token: token,
          path: _folderString(path),
          bytes: bytes,
          approved: approved != 0,
        );
      }),
    );
    try {
      final status = using(
        (a) => read(
          work.storeId,
          round,
          _identityBytes(page, a),
          nullptr,
          emit.nativeFunction,
        ),
      );
      errors.rethrowIfFailed();
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      return result;
    } finally {
      emit.close();
    }
  }

  void approveWindowsPairRelay(NativeDispatchWork work, int round, int token) {
    final approve = _library
        .lookupFunction<
          Int32 Function(Uint64, Uint64, Int64),
          int Function(int, int, int)
        >('gs_folder_pair_relay_approve');
    _textCheck(approve(work.storeId, round, token));
  }

  int sendWindowsPairRelay(
    NativeDispatchWork work,
    int round,
    int token, {
    required String groupId,
  }) {
    final send = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Int64,
            Uint64,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          ),
          int Function(
            int,
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          )
        >('gs_folder_pair_relay_send');
    return _withBatchRevocation(
      (peer) => peerDeniedForCenterWork(
        centerId: work.centerId,
        groupId: groupId,
        peer: peer,
      ),
      (revoked, rethrowFailure) {
        final status = send(
          work.storeId,
          round,
          token,
          work.centerId,
          nullptr,
          nullptr,
          revoked,
        );
        rethrowFailure();
        return status;
      },
    );
  }

  int pollWindowsPairRelay(
    NativeDispatchWork work,
    int round, {
    required String groupId,
  }) {
    final poll = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Uint64,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          ),
          int Function(
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<NativeFunction<_KnownRevokedC>>,
          )
        >('gs_folder_pair_relay_poll');
    return _withBatchRevocation(
      (peer) => peerDeniedForCenterWork(
        centerId: work.centerId,
        groupId: groupId,
        peer: peer,
      ),
      (revoked, rethrowFailure) {
        final status = poll(
          work.storeId,
          round,
          work.centerId,
          nullptr,
          nullptr,
          revoked,
        );
        rethrowFailure();
        return status;
      },
    );
  }
}

extension NativeWindowsPairRestore on GlobalSendNative {
  /// Restores only the exact full-preview head using the caller's stable ID.
  /// Success is a local edit, not a remote application acknowledgment.
  void restoreWindowsPairArchive(
    NativeDispatchWork work,
    int round, {
    required String objectId,
    required String token,
    required Uint8List reviewedHead,
    required String requestId,
  }) {
    if (reviewedHead.isEmpty) throw const GlobalSendNativeException(21);
    if (!RegExp(r'^restore-[0-9a-f]{32}$').hasMatch(requestId)) {
      throw const GlobalSendNativeException(1);
    }
    if (!_library.providesSymbol('gs_folder_pair_restore')) {
      throw const GlobalSendNativeException(4);
    }
    final restore = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          )
        >('gs_folder_pair_restore');
    using(
      (a) => _textCheck(
        restore(
          work.storeId,
          round,
          _folderText(objectId, a),
          _folderText(token, a),
          _identityBytes(reviewedHead, a),
          _folderText(requestId, a),
        ),
      ),
    );
  }
}

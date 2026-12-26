part of 'globalsend_native.dart';

/// Host-authorized Windows local-volume root and its catalog identity.
final class NativeFolderRoot {
  const NativeFolderRoot({
    required this.absoluteRoot,
    required this.spaceId,
    required this.replicaId,
  });

  final String absoluteRoot, spaceId, replicaId;
}

typedef NativeFolderScan = ({
  int observedEntries,
  int changeCount,
  int uncertainCount,
  List<String> uncertainPaths,
});

typedef NativeFolderChange = ({
  int sequence,
  String kind,
  String objectId,
  String? oldPath,
  String? newPath,
});

typedef NativeFolderChangePage = ({int next, List<NativeFolderChange> changes});

typedef NativeFolderHistoryEntry = ({
  String token,
  String relativePath,
  Uint8List version,
  int sizeBytes,
  bool retired,
});

typedef NativeFolderHistoryPage = ({
  Uint8List expectedHead,
  List<NativeFolderHistoryEntry> entries,
});
typedef NativeFolderHistoryState = ({
  NativeFolderHistoryEntry history,
  bool bodyReclaimed,
  bool cleanupPending,
});
typedef NativeFolderHistoryStatePage = ({
  Uint8List expectedHead,
  List<NativeFolderHistoryState> entries,
});

typedef NativeFolderTextChange = ({
  int beforeLine,
  int afterLine,
  int removedLines,
  int addedLines,
  String removed,
  String added,
});

final class NativeFolderTextComparison {
  const NativeFolderTextComparison({
    required this.status,
    required this.hadBom,
    required this.hasBom,
    required this.changes,
  });

  final NativeMergeStatus status;
  final bool hadBom, hasBom;
  final List<NativeFolderTextChange> changes;

  /// Decode the same complete V1 packet from Windows C or Android JNI.
  factory NativeFolderTextComparison.decode(Uint8List bytes) {
    if (bytes.length < 8 ||
        bytes[0] != 1 ||
        bytes[1] >= NativeMergeStatus.values.length ||
        bytes[2] > 1 ||
        bytes[3] > 1) {
      throw const FormatException('Invalid folder comparison header');
    }
    final status = NativeMergeStatus.values[bytes[1]];
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(4);
    if (count > 30000 ||
        count > (bytes.length - 8) ~/ 24 ||
        (count != 0 && status != NativeMergeStatus.prepared)) {
      throw const FormatException('Invalid folder comparison size');
    }
    var offset = 8;
    int number() {
      if (data.lengthInBytes - offset < 4) {
        throw const FormatException('Incomplete folder comparison');
      }
      final value = data.getUint32(offset);
      offset += 4;
      return value;
    }

    String body() {
      final length = number();
      if (length > bytes.length - offset) {
        throw const FormatException('Incomplete folder comparison body');
      }
      final view = Uint8List.sublistView(bytes, offset, offset + length);
      offset += length;
      final text = utf8.decode(view);
      // The SDK separates the file BOM. A U+FEFF at the start of a changed
      // line is part of that line, not a second encoding marker.
      return view.length >= 3 &&
              view[0] == 0xef &&
              view[1] == 0xbb &&
              view[2] == 0xbf
          ? '\uFEFF$text'
          : text;
    }

    final changes = <NativeFolderTextChange>[
      for (var i = 0; i < count; i++)
        (
          beforeLine: number(),
          afterLine: number(),
          removedLines: number(),
          addedLines: number(),
          removed: body(),
          added: body(),
        ),
    ];
    if (offset != bytes.length) {
      throw const FormatException('Unexpected folder comparison bytes');
    }
    return NativeFolderTextComparison(
      status: status,
      hadBom: bytes[2] == 1,
      hasBom: bytes[3] == 1,
      changes: List.unmodifiable(changes),
    );
  }
}

typedef NativeFolderHistoryInventoryEntry = ({
  String objectId,
  String token,
  String relativePath,
  int sizeBytes,
  bool retired,
  bool bodyReclaimed,
  bool cleanupPending,
});
typedef NativeFolderHistoryInventoryPage = ({
  int generation,
  String? nextAfter,
  List<NativeFolderHistoryInventoryEntry> entries,
});

enum NativeFolderArchiveCause { revision, merge, removal, restore }

typedef NativeFolderDatedArchive = ({
  NativeFolderHistoryInventoryEntry archive,
  int? archivedAtMs,
  NativeFolderArchiveCause cause,
});
typedef NativeFolderDatedHistoryPage = ({
  int generation,
  String? nextAfter,
  List<NativeFolderDatedArchive> entries,
});

enum NativeFolderHistoryReclamation {
  rejected,
  complete,
  pending,
  retainedByHold,
}

final class _FolderHistoryEntry extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView token;
  external _IdentityView relativePath;
  external _IdentityView version;
  @Int64()
  external int sizeBytes;
  @Int32()
  external int retired;
  @Int32()
  external int bodyReclamation;
}

final class _FolderHistoryInventoryEntry extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView objectId;
  external _IdentityView token;
  external _IdentityView relativePath;
  @Int64()
  external int sizeBytes;
  @Int32()
  external int retired;
  @Int32()
  external int bodyReclamation;
}

final class _FolderDatedHistoryEntry extends Struct {
  external _FolderHistoryInventoryEntry base;
  @Int64()
  external int archivedAtMs;
  @Int32()
  external int cause;
}

typedef _FolderHistoryInventory = Void Function(
  Pointer<Void>,
  Pointer<_FolderHistoryInventoryEntry>,
);

NativeFolderHistoryEntry _folderHistorySummary(_FolderHistoryEntry entry) => (
  token: _folderString(entry.token),
  relativePath: _folderString(entry.relativePath),
  version: _folderBytes(entry.version),
  sizeBytes: entry.sizeBytes,
  retired: entry.retired != 0,
);

typedef _FolderHead = Void Function(Pointer<Void>, _IdentityView);
typedef _FolderHistoryChunk = Int32 Function(Pointer<Void>, _IdentityView);
typedef _FolderHistory = Void Function(
  Pointer<Void>,
  Pointer<_FolderHistoryEntry>,
);

final class _FolderRoot extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView absoluteRoot;
  external _IdentityView spaceId;
  external _IdentityView replicaId;
}

final class _FolderScanResult extends Struct {
  @UintPtr()
  external int structSize;
  @Uint64()
  external int observedEntries;
  @Uint64()
  external int changeCount;
  @Uint64()
  external int uncertainCount;
}

typedef _FolderUncertain = Void Function(Pointer<Void>, _IdentityView);

NativeFolderScan _readFolderScan(
  int Function(
    Arena,
    Pointer<NativeFunction<_FolderUncertain>>,
    Pointer<_FolderScanResult>,
  )
  scan,
) => using((arena) {
  final result = arena<_FolderScanResult>();
  result.ref.structSize = sizeOf<_FolderScanResult>();
  final paths = <String>[];
  final errors = _FolderCallbackErrors();
  final callback = NativeCallable<_FolderUncertain>.isolateLocal(
    (Pointer<Void> context, _IdentityView path) =>
        errors.capture(() => paths.add(_folderString(path))),
  );
  try {
    _textCheck(scan(arena, callback.nativeFunction, result));
    errors.rethrowIfFailed();
    final value = result.ref;
    return (
      observedEntries: value.observedEntries,
      changeCount: value.changeCount,
      uncertainCount: value.uncertainCount,
      uncertainPaths: List.unmodifiable(paths),
    );
  } finally {
    callback.close();
  }
});

typedef _FolderEmit = Void Function(
  Pointer<Void>,
  Int64,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
);

extension GlobalSendFolderOperations on GlobalSendNative {
  bool get supportsWindowsFolderCatalog => (featureBits & 4096) != 0;

  /// Synchronous metadata-only observation. Call on a background isolate.
  NativeFolderScan scanWindowsFolder(NativeFolderRoot root) {
    _requireFolderCatalog();
    final scan = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderUncertain>>,
            Pointer<_FolderScanResult>,
          ),
          int Function(
            Pointer<_FolderRoot>,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderUncertain>>,
            Pointer<_FolderScanResult>,
          )
        >('gs_folder_scan_windows');
    return _readFolderScan(
      (arena, sink, result) =>
          scan(_folderOptions(root, arena), nullptr, sink, result),
    );
  }

  /// Reads a local observation page without scanning. First page uses
  /// [after] = 0; continue with its next cursor, including on an empty page.
  NativeFolderChangePage readWindowsFolderChanges(
    NativeFolderRoot root, {
    int after = 0,
    int limit = 256,
  }) {
    _requireFolderCatalog();
    if (after < 0) throw ArgumentError.value(after, 'after');
    RangeError.checkValueInInterval(limit, 1, 256, 'limit');
    final read = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            Int64,
            Uint32,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderEmit>>,
            Pointer<Int64>,
          ),
          int Function(
            Pointer<_FolderRoot>,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderEmit>>,
            Pointer<Int64>,
          )
        >('gs_folder_changes_windows');
    return using((arena) {
      final options = _folderOptions(root, arena);
      final next = arena<Int64>();
      final changes = <NativeFolderChange>[];
      final errors = _FolderCallbackErrors();
      final callback = NativeCallable<_FolderEmit>.isolateLocal(
        (
          Pointer<Void> context,
          int sequence,
          _IdentityView kind,
          _IdentityView id,
          _IdentityView oldPath,
          _IdentityView newPath,
        ) => errors.capture(
          () => changes.add((
            sequence: sequence,
            kind: _folderString(kind),
            objectId: _folderString(id),
            oldPath: oldPath.length == 0 ? null : _folderString(oldPath),
            newPath: newPath.length == 0 ? null : _folderString(newPath),
          )),
        ),
      );
      try {
        _textCheck(
          read(options, after, limit, nullptr, callback.nativeFunction, next),
        );
        errors.rethrowIfFailed();
        return (next: next.value, changes: List.unmodifiable(changes));
      } finally {
        callback.close();
      }
    });
  }

  bool get supportsWindowsFolderRemovalConfirmation =>
      abiVersion >= 0x0001000c && (featureBits & 8192) != 0;

  /// Confirms an exact removal observation in the local catalog without
  /// deleting a local file. Call on a background isolate.
  bool confirmWindowsFolderRemoval(
    NativeFolderRoot root, {
    required int removeSequence,
    required String expectedObjectId,
  }) {
    if (!supportsWindowsFolderRemovalConfirmation) {
      throw const GlobalSendNativeException(4);
    }
    final confirm = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            Int64,
            _IdentityView,
            Pointer<Int32>,
          ),
          int Function(Pointer<_FolderRoot>, int, _IdentityView, Pointer<Int32>)
        >('gs_folder_confirm_removal_windows');
    return using((arena) {
      final confirmed = arena<Int32>();
      _textCheck(
        confirm(
          _folderOptions(root, arena),
          removeSequence,
          _identityBytes(
            _identityEncoded(expectedObjectId, _identityMaxIdBytes),
            arena,
          ),
          confirmed,
        ),
      );
      return switch (confirmed.value) {
        0 => false,
        1 => true,
        _ => throw StateError('Invalid native removal confirmation result'),
      };
    });
  }

  bool get supportsWindowsFolderReplacement =>
      abiVersion >= 0x0001000e && (featureBits & 32768) != 0;

  /// Reviews an uncertain relative path without changing the catalog or
  /// holding a filesystem lock. Release any returned review in finally.
  NativeFolderReplacementReview? reviewWindowsFolderReplacement(
    NativeFolderRoot root, {
    required String relativePath,
  }) {
    if (!supportsWindowsFolderReplacement) {
      throw const GlobalSendNativeException(4);
    }
    final review = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            Pointer<_FolderReplacementInfo>,
            Pointer<Pointer<_FolderReplacement>>,
          ),
          int Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            Pointer<_FolderReplacementInfo>,
            Pointer<Pointer<_FolderReplacement>>,
          )
        >('gs_folder_review_replacement_windows');
    final confirm = _library
        .lookupFunction<
          Int32 Function(Pointer<_FolderReplacement>, Pointer<Int32>),
          int Function(Pointer<_FolderReplacement>, Pointer<Int32>)
        >('gs_folder_confirm_replacement_windows');
    final release = _library
        .lookupFunction<
          Void Function(Pointer<_FolderReplacement>),
          void Function(Pointer<_FolderReplacement>)
        >('gs_folder_replacement_release');
    return using((arena) {
      final info = arena<_FolderReplacementInfo>();
      info.ref.structSize = sizeOf<_FolderReplacementInfo>();
      final handle = arena<Pointer<_FolderReplacement>>();
      final status = review(
        _folderOptions(root, arena),
        _folderText(relativePath, arena),
        info,
        handle,
      );
      if (status == NativeCallStatus.noContent.index) return null;
      _textCheck(status);
      final pointer = handle.value;
      if (pointer == nullptr)
        throw StateError('Missing native replacement review');
      try {
        final value = info.ref;
        return NativeFolderReplacementReview._(
          pointer,
          confirm,
          release,
          _folderString(value.objectId),
          value.previousSize,
          value.currentSize,
        );
      } catch (_) {
        release(pointer);
        rethrow;
      }
    });
  }

  bool get supportsWindowsFolderHistory =>
      abiVersion >= 0x0001000d && (featureBits & 16384) != 0;
  bool get supportsWindowsFolderHistoryReclamation =>
      abiVersion >= 0x00010035 && (featureBits & (1 << 44)) != 0;
  bool get supportsCheckedWindowsFolderHistoryReclamation =>
      abiVersion >= 0x0001004b &&
      (featureBits & (1 << 57)) != 0 &&
      _library.providesSymbol(
        'gs_folder_watch_reclaim_history_checked_windows',
      );
  bool get supportsWatchedWindowsFolderHistory =>
      abiVersion >= 0x0001003e &&
      supportsWindowsFolderWatch &&
      _library.providesSymbol('gs_folder_watch_history_inventory_windows');
  bool get supportsWindowsFolderArchiveTime =>
      abiVersion >= 0x0001003f && supportsWatchedWindowsFolderHistory;
  bool get supportsWindowsFolderRecentHistory =>
      abiVersion >= 0x00010040 &&
      supportsWindowsFolderArchiveTime &&
      _library.providesSymbol('gs_folder_watch_history_recent_windows');
  bool get supportsWatchedWindowsFolderHistoryBytes =>
      abiVersion >= 0x0001006c &&
      supportsWatchedWindowsFolderHistory &&
      _library.providesSymbol('gs_folder_watch_read_history_windows');
  bool get supportsWatchedWindowsFolderComparison =>
      abiVersion >= 0x0001006d &&
      (featureBits & 2) != 0 &&
      supportsWindowsFolderDispatch &&
      supportsWatchedWindowsFolderHistory &&
      _library.providesSymbol('gs_folder_watch_compare_history_windows');

  /// ABI 1.127, available only with the native text/folder implementation.
  bool get supportsWatchedWindowsFolderReview =>
      abiVersion >= 0x0001007f &&
      supportsWatchedWindowsFolderComparison &&
      _library.providesSymbol('gs_folder_watch_review_windows') &&
      _library.providesSymbol('gs_folder_watch_resolve_text_windows');

  /// Complete read-only review packet, or null for a missing/stale selection.
  /// Kind 1 lists conflicts with empty object/token and a nonnegative cursor;
  /// kinds 2/3/4 select one conflict/archive with cursor zero.
  /// Drain this background call before releasing [watch].
  Uint8List? reviewWatchedWindowsFolder(
    NativeFolderWatchWork watch,
    int kind,
    String objectId,
    String token,
    int after,
  ) {
    if (!supportsWatchedWindowsFolderReview) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    if (kind < 1 ||
        kind > 4 ||
        after < 0 ||
        (kind != 1 && after != 0) ||
        (kind == 1 && (objectId.isNotEmpty || token.isNotEmpty)) ||
        (kind != 1 && (objectId.isEmpty || token.isEmpty))) {
      throw ArgumentError('Invalid folder review selection');
    }
    final review = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint32,
            _IdentityView,
            _IdentityView,
            Int64,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            _IdentityView,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_watch_review_windows');
    return using((arena) {
      Uint8List? packet;
      final errors = _FolderCallbackErrors();
      final emit = NativeCallable<_FolderHistoryChunk>.isolateLocal((
        Pointer<Void> context,
        _IdentityView chunk,
      ) {
        var accepted = false;
        errors.capture(() {
          if (packet != null)
            throw StateError('Multiple folder review packets');
          packet = _folderBytes(chunk);
          accepted = true;
        });
        return accepted ? 1 : 0;
      }, exceptionalReturn: 0);
      try {
        final status = review(
          watch._handle,
          kind,
          _folderText(objectId, arena),
          _folderText(token, arena),
          after,
          nullptr,
          emit.nativeFunction,
        );
        errors.rethrowIfFailed();
        if (status == NativeCallStatus.noContent.index) return null;
        _textCheck(status);
        return packet ?? (throw StateError('Missing folder review packet'));
      } finally {
        emit.close();
      }
    });
  }

  /// Commit only the reviewed conflict/head/path and raw draft. A rejected
  /// precondition returns false; never retry it against a newer draft.
  /// Reconcile uncertain outcomes using the same request and original inputs.
  bool resolveWatchedWindowsFolderText(
    NativeFolderWatchWork watch,
    String objectId,
    String conflictId,
    String requestId,
    Uint8List expectedHead,
    String path,
    Uint8List draft,
    Uint8List result,
  ) {
    if (!supportsWatchedWindowsFolderReview) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    if (expectedHead.isEmpty ||
        expectedHead.length > 256 * 1024 ||
        draft.length > 4 * 1024 * 1024 ||
        result.length > 4 * 1024 * 1024) {
      throw ArgumentError('Invalid folder text bytes');
    }
    final resolve = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Int32>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Int32>,
          )
        >('gs_folder_watch_resolve_text_windows');
    return using((arena) {
      final resolved = arena<Int32>();
      _textCheck(
        resolve(
          watch._handle,
          _folderText(objectId, arena),
          _folderText(conflictId, arena),
          _folderText(requestId, arena),
          _identityBytes(expectedHead, arena),
          _folderText(path, arena),
          _identityBytes(draft, arena),
          _identityBytes(result, arena),
          resolved,
        ),
      );
      return switch (resolved.value) {
        0 => false,
        1 => true,
        _ => throw StateError('Invalid native folder text resolution result'),
      };
    });
  }

  /// Recover only the native, already approved local restore whose stage and
  /// exact request were persisted. Remote work uses the normal receive queue.
  bool finishWatchedWindowsFolderLocalRestore(NativeFolderWatchWork watch) {
    if (!supportsWindowsFolderRecentHistory) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final finish = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_folder_watch_finish_local_restore_windows',
        );
    final status = finish(watch._handle);
    if (status == NativeCallStatus.noContent.index) return false;
    _textCheck(status);
    return true;
  }

  /// A pinned, read-only page of archive metadata. When `nextAfter` exists
  /// on a page, pass its cursor and generation to continue that snapshot.
  NativeFolderHistoryInventoryPage readWatchedWindowsFolderHistoryInventory(
    NativeFolderWatchWork watch, {
    String afterToken = '',
    int expectedGeneration = -1,
    int limit = 64,
  }) => _readWatchedFolderInventory(
    watch,
    afterToken,
    expectedGeneration,
    limit,
    (pointer, archive) => archive,
  );

  /// Archive timestamps are local publication times, not source mtime. A
  /// legacy or undated archive remains visible with a null timestamp.
  NativeFolderDatedHistoryPage readDatedWindowsFolderHistoryInventory(
    NativeFolderWatchWork watch, {
    String afterToken = '',
    int expectedGeneration = -1,
    int limit = 64,
    bool newestFirst = false,
  }) {
    if (!supportsWindowsFolderArchiveTime ||
        (newestFirst && !supportsWindowsFolderRecentHistory)) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    return _readWatchedFolderInventory(
      watch,
      afterToken,
      expectedGeneration,
      limit,
      (pointer, archive) {
        if (pointer.ref.structSize < sizeOf<_FolderDatedHistoryEntry>()) {
          throw StateError('Native folder archive has no time metadata');
        }
        final entry = pointer.cast<_FolderDatedHistoryEntry>().ref;
        return (
          archive: archive,
          archivedAtMs: entry.archivedAtMs > 0 ? entry.archivedAtMs : null,
          cause: switch (entry.cause) {
            1 => NativeFolderArchiveCause.revision,
            2 => NativeFolderArchiveCause.merge,
            3 => NativeFolderArchiveCause.removal,
            4 => NativeFolderArchiveCause.restore,
            _ => throw StateError('Unknown native folder archive cause'),
          },
        );
      },
      newestFirst: newestFirst,
    );
  }

  ({int generation, String? nextAfter, List<T> entries})
  _readWatchedFolderInventory<T>(
    NativeFolderWatchWork watch,
    String afterToken,
    int expectedGeneration,
    int limit,
    T Function(
      Pointer<_FolderHistoryInventoryEntry>,
      NativeFolderHistoryInventoryEntry,
    )
    map, {
    bool newestFirst = false,
  }) {
    _requireWatchedFolderHistory();
    RangeError.checkValueInInterval(limit, 1, 128, 'limit');
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Uint32,
            Int64,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryInventory>>,
            Pointer<Int64>,
            Pointer<Int32>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryInventory>>,
            Pointer<Int64>,
            Pointer<Int32>,
          )
        >(
          newestFirst
              ? 'gs_folder_watch_history_recent_windows'
              : 'gs_folder_watch_history_inventory_windows',
        );
    return using((arena) {
      final rows = <T>[];
      final errors = _FolderCallbackErrors();
      String? lastToken;
      final emit = NativeCallable<_FolderHistoryInventory>.isolateLocal(
        (Pointer<Void> _, Pointer<_FolderHistoryInventoryEntry> pointer) =>
            errors.capture(() {
              final entry = pointer.ref;
              if (entry.structSize < sizeOf<_FolderHistoryInventoryEntry>()) {
                throw StateError('Invalid native folder inventory entry');
              }
              final archive = (
                objectId: _folderString(entry.objectId),
                token: _folderString(entry.token),
                relativePath: _folderString(entry.relativePath),
                sizeBytes: entry.sizeBytes,
                retired: entry.retired != 0,
                bodyReclaimed: entry.bodyReclamation != 0,
                cleanupPending: entry.bodyReclamation == 2,
              );
              rows.add(map(pointer, archive));
              lastToken = archive.token;
            }),
      );
      try {
        final generation = arena<Int64>(), hasMore = arena<Int32>();
        _textCheck(
          read(
            watch._handle,
            _folderText(afterToken, arena),
            limit,
            expectedGeneration,
            nullptr,
            emit.nativeFunction,
            generation,
            hasMore,
          ),
        );
        errors.rethrowIfFailed();
        return (
          generation: generation.value,
          nextAfter: hasMore.value == 1
              ? lastToken ??
                    (throw StateError('Native folder inventory has no cursor'))
              : null,
          entries: List.unmodifiable(rows),
        );
      } finally {
        emit.close();
      }
    });
  }

  void _requireWatchedFolderHistory() {
    if (!supportsWatchedWindowsFolderHistory) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
  }

  /// Read on a background isolate. Continue using the last entry's token.
  /// A known object can have no history; an unknown object returns noContent.
  NativeFolderHistoryPage readWindowsFolderHistory(
    NativeFolderRoot root, {
    required String objectId,
    String afterToken = '',
    int limit = 256,
  }) => _readWindowsFolderHistory(
    root,
    objectId,
    afterToken,
    limit,
    _folderHistorySummary,
  );

  /// Includes whether the content was intentionally reclaimed. Old revision
  /// metadata remains visible even though its body is no longer restorable.
  NativeFolderHistoryStatePage readWindowsFolderHistoryWithState(
    NativeFolderRoot root, {
    required String objectId,
    String afterToken = '',
    int limit = 256,
  }) {
    _requireFolderReclamation();
    return _readWindowsFolderHistory(
      root,
      objectId,
      afterToken,
      limit,
      _historyState,
    );
  }

  NativeFolderHistoryStatePage readWatchedWindowsFolderHistory(
    NativeFolderWatchWork watch, {
    required String objectId,
    String afterToken = '',
    int limit = 256,
  }) {
    _requireWatchedFolderHistory();
    return _readWindowsFolderHistory(
      null,
      objectId,
      afterToken,
      limit,
      _historyState,
      watch: watch,
    );
  }

  NativeFolderHistoryState _historyState(_FolderHistoryEntry entry) => (
    history: _folderHistorySummary(entry),
    bodyReclaimed: entry.bodyReclamation != 0,
    cleanupPending: entry.bodyReclamation == 2,
  );

  ({Uint8List expectedHead, List<T> entries}) _readWindowsFolderHistory<T>(
    NativeFolderRoot? root,
    String objectId,
    String afterToken,
    int limit,
    T Function(_FolderHistoryEntry) map, {
    NativeFolderWatchWork? watch,
  }) {
    _requireFolderHistory();
    RangeError.checkValueInInterval(limit, 1, 256, 'limit');
    final read = watch == null
        ? _library.lookupFunction<
            Int32 Function(
              Pointer<_FolderRoot>,
              _IdentityView,
              _IdentityView,
              Uint32,
              Pointer<Void>,
              Pointer<NativeFunction<_FolderHead>>,
              Pointer<NativeFunction<_FolderHistory>>,
            ),
            int Function(
              Pointer<_FolderRoot>,
              _IdentityView,
              _IdentityView,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_FolderHead>>,
              Pointer<NativeFunction<_FolderHistory>>,
            )
          >('gs_folder_history_windows')
        : null;
    final readWatch = watch != null
        ? _library.lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              Uint32,
              Pointer<Void>,
              Pointer<NativeFunction<_FolderHead>>,
              Pointer<NativeFunction<_FolderHistory>>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_FolderHead>>,
              Pointer<NativeFunction<_FolderHistory>>,
            )
          >('gs_folder_watch_history_windows')
        : null;
    return using((arena) {
      final id = _folderText(objectId, arena);
      final after = _folderText(afterToken, arena);
      final entries = <T>[];
      final errors = _FolderCallbackErrors();
      Uint8List? expectedHead;
      final head = NativeCallable<_FolderHead>.isolateLocal(
        (Pointer<Void> context, _IdentityView value) => errors.capture(() {
          if (expectedHead != null) throw StateError('Duplicate folder head');
          expectedHead = _folderBytes(value);
        }),
      );
      try {
        final emit = NativeCallable<_FolderHistory>.isolateLocal(
          (Pointer<Void> context, Pointer<_FolderHistoryEntry> pointer) =>
              errors.capture(() {
                final entry = pointer.ref;
                if (entry.structSize < sizeOf<_FolderHistoryEntry>()) {
                  throw StateError('Invalid native folder history entry');
                }
                entries.add(map(entry));
              }),
        );
        try {
          _textCheck(
            read != null
                ? read(
                    _folderOptions(root!, arena),
                    id,
                    after,
                    limit,
                    nullptr,
                    head.nativeFunction,
                    emit.nativeFunction,
                  )
                : readWatch!(
                    watch!._handle,
                    id,
                    after,
                    limit,
                    nullptr,
                    head.nativeFunction,
                    emit.nativeFunction,
                  ),
          );
          errors.rethrowIfFailed();
          return (
            expectedHead:
                expectedHead ??
                (throw StateError(
                  'Native folder history did not return a head',
                )),
            entries: List.unmodifiable(entries),
          );
        } finally {
          emit.close();
        }
      } finally {
        head.close();
      }
    });
  }

  int windowsFolderHistoryGeneration(NativeFolderRoot root) {
    _requireFolderReclamation();
    final read = _library
        .lookupFunction<
          Int32 Function(Pointer<_FolderRoot>, Pointer<Int64>),
          int Function(Pointer<_FolderRoot>, Pointer<Int64>)
        >('gs_folder_history_generation_windows');
    return using((arena) {
      final result = arena<Int64>();
      _textCheck(read(_folderOptions(root, arena), result));
      return result.value;
    });
  }

  /// Apply only a token selected by the authorized provider's retention plan.
  /// To finish an uncertain cleanup, retry the same token and generation.
  NativeFolderHistoryReclamation reclaimWindowsFolderHistory(
    NativeFolderRoot root, {
    required String objectId,
    required String historyToken,
    required int expectedGeneration,
  }) {
    _requireFolderReclamation();
    _unsigned(expectedGeneration, 'expectedGeneration');
    final apply = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            _IdentityView,
            Int64,
            Pointer<Int32>,
          ),
          int Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            _IdentityView,
            int,
            Pointer<Int32>,
          )
        >('gs_folder_reclaim_history_windows');
    return using((arena) {
      final result = arena<Int32>();
      _textCheck(
        apply(
          _folderOptions(root, arena),
          _folderText(objectId, arena),
          _folderText(historyToken, arena),
          expectedGeneration,
          result,
        ),
      );
      return NativeFolderHistoryReclamation.values[result.value];
    });
  }

  /// Apply one planned archive under the original watch and bound store.
  /// A hold uses the logical ID 'folder-history:' followed by [historyToken].
  NativeFolderHistoryReclamation reclaimCheckedWindowsFolderHistory(
    NativeFolderWatchWork watch,
    NativeBatchStore store, {
    required String objectId,
    required String historyToken,
    required int expectedGeneration,
    required int expectedHoldSequence,
  }) {
    if (!supportsCheckedWindowsFolderHistoryReclamation) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    store._requireLive();
    _unsigned(expectedGeneration, 'expectedGeneration');
    _unsigned(expectedHoldSequence, 'expectedHoldSequence');
    final apply = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            _IdentityView,
            _IdentityView,
            Int64,
            Int64,
            Pointer<Int32>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            _IdentityView,
            int,
            int,
            Pointer<Int32>,
          )
        >('gs_folder_watch_reclaim_history_checked_windows');
    return using((arena) {
      final result = arena<Int32>();
      _textCheck(
        apply(
          watch._handle,
          store._handle,
          _folderText(objectId, arena),
          _folderText(historyToken, arena),
          expectedGeneration,
          expectedHoldSequence,
          result,
        ),
      );
      return NativeFolderHistoryReclamation.values[result.value];
    });
  }

  /// Run on a background isolate. To reconcile an interrupted restore, retry
  /// with the same root, object, token, request ID and reviewed head bytes.
  bool restoreWindowsFolderHistory(
    NativeFolderRoot root, {
    required String objectId,
    required String historyToken,
    required String requestId,
    required Uint8List expectedHead,
  }) => _restoreFolderHistory(
    root,
    null,
    objectId,
    historyToken,
    requestId,
    expectedHead,
  );

  /// Compare against the reviewed head and restore under the original watch.
  /// Retry uncertain outcomes with precisely the same request and head.
  bool restoreWatchedWindowsFolderHistory(
    NativeFolderWatchWork watch, {
    required String objectId,
    required String historyToken,
    required String requestId,
    required Uint8List expectedHead,
  }) {
    _requireWatchedFolderHistory();
    return _restoreFolderHistory(
      null,
      watch,
      objectId,
      historyToken,
      requestId,
      expectedHead,
    );
  }

  bool _restoreFolderHistory(
    NativeFolderRoot? root,
    NativeFolderWatchWork? watch,
    String objectId,
    String historyToken,
    String requestId,
    Uint8List expectedHead,
  ) {
    _requireFolderHistory();
    final restore = watch == null
        ? _library.lookupFunction<
            Int32 Function(
              Pointer<_FolderRoot>,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Int32>,
            ),
            int Function(
              Pointer<_FolderRoot>,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Int32>,
            )
          >('gs_folder_restore_history_windows')
        : null;
    final restoreWatch = watch != null
        ? _library.lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Int32>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              _IdentityView,
              Pointer<Int32>,
            )
          >('gs_folder_watch_restore_history_windows')
        : null;
    return using((arena) {
      final restored = arena<Int32>();
      final object = _folderText(objectId, arena);
      final token = _folderText(historyToken, arena);
      final request = _folderText(requestId, arena);
      final head = _identityBytes(expectedHead, arena);
      _textCheck(
        restore != null
            ? restore(
                _folderOptions(root!, arena),
                object,
                token,
                request,
                head,
                restored,
              )
            : restoreWatch!(
                watch!._handle,
                object,
                token,
                request,
                head,
                restored,
              ),
      );
      return switch (restored.value) {
        0 => false,
        1 => true,
        _ => throw StateError('Invalid native folder history restore result'),
      };
    });
  }

  /// Streams independent byte chunks synchronously on a background isolate.
  /// Return false from [onChunk] to cancel (native status cancelled).
  /// Publish any temporary output only after this call returns successfully.
  void readWindowsFolderHistoryBytes(
    NativeFolderRoot root, {
    required String objectId,
    required String historyToken,
    required bool Function(Uint8List bytes) onChunk,
  }) {
    _requireFolderHistory();
    final read = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            Pointer<_FolderRoot>,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_read_history_windows');
    _streamFolderHistory(
      objectId,
      historyToken,
      onChunk,
      (arena, object, token, emit) =>
          read(_folderOptions(root, arena), object, token, nullptr, emit),
    );
  }

  /// Same stream, bound to the identity of the already approved folder watch.
  void readWatchedWindowsFolderHistoryBytes(
    NativeFolderWatchWork watch, {
    required String objectId,
    required String historyToken,
    required bool Function(Uint8List bytes) onChunk,
  }) {
    if (!supportsWatchedWindowsFolderHistoryBytes) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final read = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_watch_read_history_windows');
    _streamFolderHistory(
      objectId,
      historyToken,
      onChunk,
      (_, object, token, emit) =>
          read(watch._handle, object, token, nullptr, emit),
    );
  }

  NativeFolderTextComparison compareWatchedWindowsFolderHistory(
    NativeFolderWatchWork watch, {
    required String objectId,
    required String historyToken,
  }) {
    if (!supportsWatchedWindowsFolderComparison) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final compare = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_FolderHistoryChunk>>,
          )
        >('gs_folder_watch_compare_history_windows');
    NativeFolderTextComparison? result;
    _streamFolderHistory(
      objectId,
      historyToken,
      (packet) {
        result = NativeFolderTextComparison.decode(packet);
        return true;
      },
      (_, object, token, emit) =>
          compare(watch._handle, object, token, nullptr, emit),
    );
    return result ??
        (throw const FormatException('Missing folder comparison packet'));
  }

  void _streamFolderHistory(
    String objectId,
    String historyToken,
    bool Function(Uint8List bytes) onChunk,
    int Function(
      Arena,
      _IdentityView,
      _IdentityView,
      Pointer<NativeFunction<_FolderHistoryChunk>>,
    )
    stream,
  ) {
    using((arena) {
      final object = _folderText(objectId, arena);
      final token = _folderText(historyToken, arena);
      final errors = _FolderCallbackErrors();
      final emit = NativeCallable<_FolderHistoryChunk>.isolateLocal((
        Pointer<Void> context,
        _IdentityView chunk,
      ) {
        var keepReading = false;
        errors.capture(() => keepReading = onChunk(_folderBytes(chunk)));
        return keepReading ? 1 : 0;
      }, exceptionalReturn: 0);
      try {
        final status = stream(arena, object, token, emit.nativeFunction);
        errors.rethrowIfFailed();
        _textCheck(status);
      } finally {
        emit.close();
      }
    });
  }

  void _requireFolderHistory() {
    if (!supportsWindowsFolderHistory) throw const GlobalSendNativeException(4);
  }

  void _requireFolderCatalog() {
    if (!supportsWindowsFolderCatalog) throw const GlobalSendNativeException(4);
  }

  void _requireFolderReclamation() {
    if (!supportsWindowsFolderHistoryReclamation) {
      throw const GlobalSendNativeException(4);
    }
  }
}

final class _FolderReplacement extends Opaque {}

final class _FolderReplacementInfo extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView objectId;
  @Int64()
  external int previousSize;
  @Int64()
  external int currentSize;
}

/// Owns a native review. Keep it on the calling isolate and release it when
/// the user confirms or dismisses the review.
final class NativeFolderReplacementReview {
  NativeFolderReplacementReview._(
    this._handle,
    this._confirm,
    this._release,
    this.objectId,
    this.previousSize,
    this.currentSize,
  );

  Pointer<_FolderReplacement> _handle;
  final int Function(Pointer<_FolderReplacement>, Pointer<Int32>) _confirm;
  final void Function(Pointer<_FolderReplacement>) _release;
  final String objectId;
  final int previousSize, currentSize;

  /// Commits only the reviewed pair; false means the review is stale.
  /// Call on a background isolate.
  bool confirm() {
    if (_handle == nullptr) throw StateError('Replacement review is released');
    return using((arena) {
      final confirmed = arena<Int32>();
      _textCheck(_confirm(_handle, confirmed));
      return switch (confirmed.value) {
        0 => false,
        1 => true,
        _ => throw StateError('Invalid native replacement confirmation result'),
      };
    });
  }

  void release() {
    if (_handle == nullptr) return;
    _release(_handle);
    _handle = nullptr;
  }
}

Pointer<_FolderRoot> _folderOptions(NativeFolderRoot root, Arena arena) {
  final output = arena<_FolderRoot>();
  final value = output.ref;
  value.structSize = sizeOf<_FolderRoot>();
  void write(_IdentityView view, String text) {
    GlobalSendNative._requireValidUtf16(text);
    view.data = text.toNativeUtf8(allocator: arena).cast();
    view.length = utf8.encode(text).length;
  }

  write(value.absoluteRoot, root.absoluteRoot);
  write(value.spaceId, root.spaceId);
  write(value.replicaId, root.replicaId);
  return output;
}

String _folderString(_IdentityView view) =>
    view.length == 0 ? '' : utf8.decode(view.data.asTypedList(view.length));

Uint8List _folderBytes(_IdentityView view) => view.length == 0
    ? Uint8List(0)
    : Uint8List.fromList(view.data.asTypedList(view.length));

_IdentityView _folderText(String value, Arena arena) {
  GlobalSendNative._requireValidUtf16(value);
  return _identityBytes(utf8.encode(value), arena);
}

final class _FolderCallbackErrors {
  Object? _error;
  StackTrace? _stack;

  void capture(void Function() copy) {
    if (_error != null) return;
    try {
      copy();
    } catch (error, stack) {
      _error = error;
      _stack = stack;
    }
  }

  void rethrowIfFailed() {
    if (_error case final error?) Error.throwWithStackTrace(error, _stack!);
  }
}

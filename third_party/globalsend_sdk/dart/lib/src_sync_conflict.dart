part of 'globalsend_native.dart';

enum NativeConflictState { open, resolved }

/// References only. The host owns branch bodies and performs business CAS.
final class NativeConflictMetadata {
  const NativeConflictMetadata({
    required this.conflictId,
    required this.objectId,
    required this.type,
    this.baseRevision,
    required this.localRevision,
    required this.remoteRevision,
    required this.sourceDevice,
    required this.timestampMillis,
    this.state = NativeConflictState.open,
  });
  final String conflictId,
      objectId,
      type,
      localRevision,
      remoteRevision,
      sourceDevice;
  final String? baseRevision;
  final int timestampMillis;
  final NativeConflictState state;
}

final class NativeConflictRecord {
  NativeConflictRecord._json(Map<String, dynamic> j)
    : metadata = NativeConflictMetadata(
        conflictId: j['conflictId'] as String,
        objectId: j['objectId'] as String,
        type: j['type'] as String,
        baseRevision: j['baseRevision'] as String?,
        localRevision: j['localRevision'] as String,
        remoteRevision: j['remoteRevision'] as String,
        sourceDevice: j['sourceDevice'] as String,
        timestampMillis: j['timestampMillis'] as int,
        state: NativeConflictState.values.byName(j['state'] as String),
      ),
      eventId = j['eventId'] as String,
      revision = j['revision'] as int;
  final NativeConflictMetadata metadata;
  final String eventId;
  final int revision;
}

final class NativeConflictCursor {
  const NativeConflictCursor({required this.catalogId, required this.sequence});
  factory NativeConflictCursor._json(Map<String, dynamic> j) =>
      NativeConflictCursor(
        catalogId: j['catalogId'] as String,
        sequence: j['sequence'] as int,
      );
  final String catalogId;
  final int sequence;
}

List<NativeConflictRecord> _conflictRecords(dynamic value) => List.unmodifiable(
  (value as List).map(
    (v) => NativeConflictRecord._json(v as Map<String, dynamic>),
  ),
);

final class NativeConflictSnapshot {
  NativeConflictSnapshot._json(Map<String, dynamic> j)
    : conflicts = _conflictRecords(j['conflicts']),
      cursor = NativeConflictCursor._json(j['cursor'] as Map<String, dynamic>);
  final List<NativeConflictRecord> conflicts;
  final NativeConflictCursor cursor;
}

final class NativeConflictChangePage {
  NativeConflictChangePage._json(Map<String, dynamic> j)
    : changes = _conflictRecords(j['changes']),
      cursor = NativeConflictCursor._json(j['cursor'] as Map<String, dynamic>),
      rescanRequired = j['rescanRequired'] as bool,
      hasMore = j['hasMore'] as bool;
  final List<NativeConflictRecord> changes;
  final NativeConflictCursor cursor;
  final bool rescanRequired, hasMore;
}

/// Borrowed read capability for a worker isolate in the same provider process.
/// Do not send it over IPC or persist it. The current owner controls the store.
final class NativeConflictWatchWork {
  const NativeConflictWatchWork._(this._store, this._catalog);
  final int _store;
  final String _catalog;
}

typedef _ConflictWaitC = Int32 Function(
  Uint64,
  _IdentityView,
  _IdentityView,
  Int64,
  Int32,
  Int32,
  Pointer<Void>,
  Pointer<NativeFunction<_MetadataSinkC>>,
);
typedef _ConflictWaitDart = int Function(
  int,
  _IdentityView,
  _IdentityView,
  int,
  int,
  int,
  Pointer<Void>,
  Pointer<NativeFunction<_MetadataSinkC>>,
);

final class _SyncConflict extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView conflictId;
  external _IdentityView objectId;
  external _IdentityView type;
  external _IdentityView baseRevision;
  external _IdentityView localRevision;
  external _IdentityView remoteRevision;
  external _IdentityView sourceDevice;
  @Int64()
  external int timestampMillis;
  @Int32()
  external int state;
}

extension GlobalSendSyncConflicts on GlobalSendNative {
  bool get supportsSyncConflicts =>
      supportsSyncMetadata && (abiVersion & 65535) >= 29;

  bool get supportsWindowsConflictWatch => (featureBits & (1 << 45)) != 0;

  /// Call off the UI isolate. Null is idle timeout; a missing or closed catalog
  /// throws its native status. Keep the cursor until this page is consumed.
  NativeConflictChangePage? waitWindowsSyncConflicts(
    NativeConflictWatchWork work,
    NativeConflictCursor cursor, {
    int scanLimit = 256,
    int timeoutMs = 30000,
  }) {
    if (!supportsWindowsConflictWatch) throw const GlobalSendNativeException(4);
    _metadataPaging(cursor.sequence, scanLimit);
    final wait = _library.lookupFunction<_ConflictWaitC, _ConflictWaitDart>(
      'gs_batch_conflicts_wait_windows',
    );
    return using((a) {
      try {
        final page = _readMetadata(
          (sink) => wait(
            work._store,
            _batchText(work._catalog, a),
            _batchText(cursor.catalogId, a),
            cursor.sequence,
            scanLimit,
            timeoutMs,
            nullptr,
            sink,
          ),
        );
        return NativeConflictChangePage._json(page!);
      } on GlobalSendNativeException catch (error) {
        if (error.callStatus == NativeCallStatus.deadlineExceeded) return null;
        rethrow;
      }
    });
  }
}

final class _SyncConflictApi {
  _SyncConflictApi(DynamicLibrary library)
    : open = library
          .lookupFunction<
            Int32 Function(Uint64, _IdentityView, Int32),
            int Function(int, _IdentityView, int)
          >('gs_batch_conflicts_open'),
      list = library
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
          >('gs_batch_conflicts_list'),
      changes = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              Int64,
              Int32,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_conflicts_changes'),
      put = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _IdentityView,
              Pointer<_SyncConflict>,
              Int64,
              Int64,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              _IdentityView,
              _IdentityView,
              Pointer<_SyncConflict>,
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_conflicts_put');
  final int Function(int, _IdentityView, int) open;
  final int Function(
    int,
    _IdentityView,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  list;
  final int Function(
    int,
    _IdentityView,
    _IdentityView,
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  changes;
  final int Function(
    int,
    _IdentityView,
    _IdentityView,
    Pointer<_SyncConflict>,
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  put;
}

extension NativeBatchSyncConflicts on NativeBatchStore {
  NativeConflictWatchWork createConflictWatchWork(String catalogId) {
    _requireLive();
    return NativeConflictWatchWork._(_handle, catalogId);
  }

  _SyncConflictApi _conflictApi() {
    _requireLive();
    final v = _api.library.lookupFunction<Uint32 Function(), int Function()>(
      'gs_sdk_abi_version',
    )();
    final f = _api.library.lookupFunction<Uint64 Function(), int Function()>(
      'gs_sdk_features',
    )();
    if (v >> 16 != 1 || (v & 65535) < 29 || (f & 1073741824) == 0) {
      throw const GlobalSendNativeException(4);
    }
    return _SyncConflictApi(_api.library);
  }

  /// False means missing; read-only open never creates a catalog.
  bool conflictsOpen(String catalogId, {bool createIfMissing = false}) {
    final api = _conflictApi();
    return using((a) {
      final status = api.open(
        _handle,
        _batchText(catalogId, a),
        createIfMissing ? 1 : 0,
      );
      if (status == NativeCallStatus.noContent.index) return false;
      _textCheck(status);
      return true;
    });
  }

  /// Null means the catalog is missing, distinct from an empty catalog.
  NativeConflictSnapshot? conflictsList(String catalogId) {
    final api = _conflictApi();
    return using((a) {
      final j = _readMetadata(
        (s) => api.list(_handle, _batchText(catalogId, a), nullptr, s),
        allowAbsent: true,
      );
      return j == null ? null : NativeConflictSnapshot._json(j);
    });
  }

  NativeConflictChangePage? conflictsChanges(
    String catalogId,
    NativeConflictCursor cursor, {
    int scanLimit = 256,
  }) {
    _metadataPaging(cursor.sequence, scanLimit);
    final api = _conflictApi();
    return using((a) {
      final j = _readMetadata(
        (s) => api.changes(
          _handle,
          _batchText(catalogId, a),
          _batchText(cursor.catalogId, a),
          cursor.sequence,
          scanLimit,
          nullptr,
          s,
        ),
        allowAbsent: true,
      );
      return j == null ? null : NativeConflictChangePage._json(j);
    });
  }

  NativeConflictRecord conflictsPut(
    String catalogId,
    String eventId,
    NativeConflictMetadata conflict, {
    required int expectedRevision,
    required int expectedSequence,
  }) {
    _unsigned(expectedRevision, 'expectedRevision');
    _unsigned(expectedSequence, 'expectedSequence');
    final api = _conflictApi();
    return using((a) {
      final p = a<_SyncConflict>();
      final v = p.ref;
      v.structSize = sizeOf<_SyncConflict>();
      v.conflictId = _batchText(conflict.conflictId, a);
      v.objectId = _batchText(conflict.objectId, a);
      v.type = _batchText(conflict.type, a);
      if (conflict.baseRevision != null)
        v.baseRevision = _batchText(conflict.baseRevision!, a);
      v.localRevision = _batchText(conflict.localRevision, a);
      v.remoteRevision = _batchText(conflict.remoteRevision, a);
      v.sourceDevice = _batchText(conflict.sourceDevice, a);
      v.timestampMillis = conflict.timestampMillis;
      v.state = conflict.state.index;
      return NativeConflictRecord._json(
        _readMetadata(
          (s) => api.put(
            _handle,
            _batchText(catalogId, a),
            _batchText(eventId, a),
            p,
            expectedRevision,
            expectedSequence,
            nullptr,
            s,
          ),
        )!,
      );
    });
  }
}

part of 'globalsend_native.dart';

typedef NativeContentHold = ({int revision, List<String> contentIds});
typedef NativeProtectedContent = ({String contentId, int ownerCount});
typedef NativeContentHoldsPage = ({
  int sequence,
  List<NativeProtectedContent> entries,
  bool hasMore,
});
typedef NativeHistoryBody = ({
  String contentId,
  int byteLength,
  int lastRetainedMillis,
});

enum NativeHistoryRetentionReason { expired, capacity }

typedef NativeHistoryCandidate = ({
  NativeHistoryBody body,
  NativeHistoryRetentionReason reason,
});
typedef NativeHistoryRetentionPlan = ({
  int sequence,
  int protectedBytes,
  int unprotectedBytes,
  int uncertainAgeBytes,
  int plannedBytes,
  bool protectedOverBudget,
  bool hasMore,
  List<NativeHistoryCandidate> candidates,
});

final class _SyncHistoryBody extends Struct {
  external _IdentityView contentId;
  @Uint64()
  external int byteLength;
  @Int64()
  external int lastRetainedMillis;
}

bool _supportsContentHolds(int abi, int features) =>
    abi >> 16 == 1 && (abi & 65535) >= 51 && (features & (1 << 42)) != 0;
bool _supportsHistoryRetention(int abi, int features) =>
    abi >> 16 == 1 && (abi & 65535) >= 52 && (features & (1 << 43)) != 0;

extension GlobalSendContentHolds on GlobalSendNative {
  bool get supportsContentHolds =>
      _supportsContentHolds(abiVersion, featureBits);
  bool get supportsHistoryRetention =>
      _supportsHistoryRetention(abiVersion, featureBits);
}

extension NativeBatchContentHolds on NativeBatchStore {
  DynamicLibrary _holdLibrary({bool retention = false}) {
    _requireLive();
    final library = _api.library;
    final abi = library.lookupFunction<Uint32 Function(), int Function()>(
      'gs_sdk_abi_version',
    )();
    final features = library.lookupFunction<Uint64 Function(), int Function()>(
      'gs_sdk_features',
    )();
    if (retention
        ? !_supportsHistoryRetention(abi, features)
        : !_supportsContentHolds(abi, features)) {
      throw const GlobalSendNativeException(4);
    }
    return library;
  }

  /// Calculate the normal history policy from the provider's complete
  /// inventory and the held-reference snapshot. Does not delete anything.
  NativeHistoryRetentionPlan planHistoryRetention({
    required List<NativeHistoryBody> inventory,
    required int nowMillis,
    required int expectedSequence,
    int limit = 256,
  }) {
    _unsigned(nowMillis, 'nowMillis');
    _unsigned(expectedSequence, 'expectedSequence');
    if (limit < 1 || limit > 1024 || inventory.length > 262144) {
      throw ArgumentError(
        'History inventory or candidate limit is out of range',
      );
    }
    final plan = _holdLibrary(retention: true)
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<_SyncHistoryBody>,
            UintPtr,
            Int64,
            Int64,
            Int32,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            Pointer<_SyncHistoryBody>,
            int,
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >('gs_batch_plan_history_retention');
    return using((a) {
      final bodies = inventory.isEmpty
          ? nullptr
          : a<_SyncHistoryBody>(inventory.length);
      for (var index = 0; index < inventory.length; index++) {
        final body = inventory[index];
        _unsigned(body.byteLength, 'byteLength');
        _unsigned(body.lastRetainedMillis, 'lastRetainedMillis');
        bodies[index]
          ..contentId = _batchText(body.contentId, a)
          ..byteLength = body.byteLength
          ..lastRetainedMillis = body.lastRetainedMillis;
      }
      final result = _readMetadata(
        (sink) => plan(
          _handle,
          bodies,
          inventory.length,
          nowMillis,
          expectedSequence,
          limit,
          nullptr,
          sink,
        ),
      )!;
      return (
        sequence: result['sequence'] as int,
        protectedBytes: result['protectedBytes'] as int,
        unprotectedBytes: result['unprotectedBytes'] as int,
        uncertainAgeBytes: result['uncertainAgeBytes'] as int,
        plannedBytes: result['plannedBytes'] as int,
        protectedOverBudget: result['protectedOverBudget'] as bool,
        hasMore: result['hasMore'] as bool,
        candidates: List<NativeHistoryCandidate>.unmodifiable(
          (result['candidates'] as List).map(
            (row) => (
              body: (
                contentId: row['contentId'] as String,
                byteLength: row['byteLength'] as int,
                lastRetainedMillis: row['lastRetainedMillis'] as int,
              ),
              reason: NativeHistoryRetentionReason.values.byName(
                row['reason'] as String,
              ),
            ),
          ),
        ),
      );
    });
  }

  /// An empty list releases only this owner. Keep [operationId] and the
  /// original inputs unchanged when retrying an uncertain outcome.
  int replaceContentHold({
    required String operationId,
    required String ownerId,
    required List<String> contentIds,
    required int expectedRevision,
  }) {
    _unsigned(expectedRevision, 'expectedRevision');
    final replace = _holdLibrary()
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            Pointer<_IdentityView>,
            UintPtr,
            Int64,
            Pointer<Int64>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            Pointer<_IdentityView>,
            int,
            int,
            Pointer<Int64>,
          )
        >('gs_batch_content_hold_replace');
    return using((a) {
      final result = a<Int64>();
      _textCheck(
        replace(
          _handle,
          _batchText(operationId, a),
          _batchText(ownerId, a),
          contentIds.isEmpty ? nullptr : _batchTargets(contentIds, a),
          contentIds.length,
          expectedRevision,
          result,
        ),
      );
      return result.value;
    });
  }

  NativeContentHold contentHold(String ownerId) {
    final read = _holdLibrary()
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
        >('gs_batch_content_hold_get');
    return using((a) {
      final owner = _batchText(ownerId, a);
      final result = _readMetadata(
        (sink) => read(_handle, owner, nullptr, sink),
      )!;
      return (
        revision: result['revision'] as int,
        contentIds: List<String>.unmodifiable(result['contentIds'] as List),
      );
    });
  }

  /// Read all pages at one journal sequence. A stale sequence throws CONFLICT.
  /// Coordinate host writes and read leases before using this in retention.
  NativeContentHoldsPage contentHoldsPage({
    String? afterContentId,
    required int expectedSequence,
    int limit = 256,
  }) {
    _metadataPaging(expectedSequence, limit);
    final read = _holdLibrary()
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Int64,
            Int32,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >('gs_batch_content_holds_page');
    return using((a) {
      final after = afterContentId == null
          ? a<_IdentityView>().ref
          : _batchText(afterContentId, a);
      final result = _readMetadata(
        (sink) => read(_handle, after, expectedSequence, limit, nullptr, sink),
      )!;
      return (
        sequence: result['sequence'] as int,
        entries: List<NativeProtectedContent>.unmodifiable(
          (result['entries'] as List).map(
            (row) => (
              contentId: row['contentId'] as String,
              ownerCount: row['ownerCount'] as int,
            ),
          ),
        ),
        hasMore: result['hasMore'] as bool,
      );
    });
  }
}

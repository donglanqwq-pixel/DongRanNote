part of 'globalsend_native.dart';

/// Stored references only; business bytes remain in the host repository.
final class NativeArchivedRevision {
  NativeArchivedRevision({
    required this.objectId,
    required Map<String, int> version,
    this.contentId,
    required this.deleted,
    List<Map<String, int>> parents = const [],
  }) : version = Map.unmodifiable(version),
       parents = List.unmodifiable(
         parents.map((v) => Map<String, int>.unmodifiable(v)),
       );
  final String objectId;
  final Map<String, int> version;
  final String? contentId;
  final bool deleted;
  final List<Map<String, int>> parents;
  factory NativeArchivedRevision._json(Map<String, dynamic> j) =>
      NativeArchivedRevision(
        objectId: j['objectId'] as String,
        version: _metadataVersion(j['version']),
        contentId: j['contentId'] as String?,
        deleted: j['deleted'] as bool,
        parents: (j['parents'] as List).map(_metadataVersion).toList(),
      );
}

Map<String, int> _metadataVersion(dynamic value) =>
    (value as Map<String, dynamic>).map((k, v) => MapEntry(k, v as int));

final class NativeRevisionHistoryEntry {
  const NativeRevisionHistoryEntry(this.sequence, this.revision);
  final int sequence;
  final NativeArchivedRevision revision;
}

final class NativeMetadataPage<T> {
  NativeMetadataPage(
    this.entries,
    this.nextSequence,
    this.throughSequence,
    this.hasMore,
  );
  final List<T> entries;
  final int nextSequence, throughSequence;
  final bool hasMore;
}

typedef NativeRevisionHistoryPage =
    NativeMetadataPage<NativeRevisionHistoryEntry>;

enum NativeCommonBaselineStatus { unique, none, ambiguous, incomplete }

final class NativeCommonBaselineReport {
  NativeCommonBaselineReport._json(Map<String, dynamic> j)
    : status = NativeCommonBaselineStatus.values.byName(j['status'] as String),
      commonAncestors = _metadataRevisions(j['commonAncestors']),
      maximalCommonAncestors = _metadataRevisions(j['maximalCommonAncestors']),
      missingVersions = List.unmodifiable(
        (j['missingVersions'] as List).map(_metadataVersion),
      ),
      budgetExhausted = j['budgetExhausted'] as bool,
      visitedNodes = j['visitedNodes'] as int;
  final NativeCommonBaselineStatus status;
  final List<NativeArchivedRevision> commonAncestors, maximalCommonAncestors;
  final List<Map<String, int>> missingVersions;
  final bool budgetExhausted;
  final int visitedNodes;
}

List<NativeArchivedRevision> _metadataRevisions(dynamic value) =>
    List.unmodifiable(
      (value as List).map(
        (v) => NativeArchivedRevision._json(v as Map<String, dynamic>),
      ),
    );

final class NativeRecoveryTarget {
  NativeRecoveryTarget._json(Map<String, dynamic> j)
    : deviceId = j['deviceId'] as String,
      stage = NativeBatchStage.values[(j['stage'] as int) - 1],
      cancelled = j['cancelled'] as bool;
  final String deviceId;
  final NativeBatchStage stage;
  final bool cancelled;
}

final class NativeOutboundRecoveryEntry {
  /// The same immutable metadata as recoveryOutbound on a platform worker.
  factory NativeOutboundRecoveryEntry.fromPage(Map<String, dynamic> row) =>
      NativeOutboundRecoveryEntry._json(row);

  NativeOutboundRecoveryEntry._json(Map<String, dynamic> j)
    : sequence = j['sequence'] as int,
      batchId = j['batchId'] as String,
      targets = List.unmodifiable(
        (j['targets'] as List).map(
          (v) => NativeRecoveryTarget._json(v as Map<String, dynamic>),
        ),
      ),
      payloadBytes = j['payloadBytes'] as int,
      attachmentCount = j['attachmentCount'] as int;
  final int sequence, payloadBytes, attachmentCount;
  final String batchId;
  final List<NativeRecoveryTarget> targets;
}

final class NativeInboundRecoveryEntry {
  NativeInboundRecoveryEntry._json(Map<String, dynamic> j)
    : sequence = j['sequence'] as int,
      batchId = j['batchId'] as String,
      sourceReplicaId = j['sourceReplicaId'] as String,
      payloadBytes = j['payloadBytes'] as int,
      attachmentCount = j['attachmentCount'] as int;
  final int sequence, payloadBytes, attachmentCount;
  final String batchId, sourceReplicaId;
}

final class _SyncVersion extends Struct {
  external Pointer<_ReplicaCounter> counters;
  @UintPtr()
  external int count;
}

final class _SyncRevision extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView objectId;
  external _SyncVersion version;
  external _IdentityView contentId;
  @Int32()
  external int deleted;
  external Pointer<_SyncVersion> parents;
  @UintPtr()
  external int parentCount;
}

typedef _MetadataSinkC = Int32 Function(Pointer<Void>, Pointer<Uint8>, UintPtr);
_SyncVersion _encodeVersion(Map<String, int> version, Arena arena) {
  final result = arena<_SyncVersion>();
  result.ref.counters = GlobalSendNative._members(
    version.entries.toList(),
    arena,
  );
  result.ref.count = version.length;
  return result.ref;
}

Pointer<_SyncRevision> _encodeRevisions(
  List<NativeArchivedRevision> values,
  Arena arena,
) {
  final result = arena<_SyncRevision>(values.length);
  for (var i = 0; i < values.length; i++) {
    final source = values[i], dest = result[i];
    dest.structSize = sizeOf<_SyncRevision>();
    dest.objectId = _batchText(source.objectId, arena);
    dest.version = _encodeVersion(source.version, arena);
    if (source.contentId != null)
      dest.contentId = _batchText(source.contentId!, arena);
    dest.deleted = source.deleted ? 1 : 0;
    dest.parentCount = source.parents.length;
    if (source.parents.isNotEmpty) {
      dest.parents = arena<_SyncVersion>(source.parents.length);
      for (var j = 0; j < source.parents.length; j++) {
        dest.parents[j] = _encodeVersion(source.parents[j], arena);
      }
    }
  }
  return result;
}

typedef NativeSyncDataset = ({
  String applicationId,
  String spaceId,
  String historyEpoch,
  int schemaVersion,
  int protocolVersion,
});

enum NativeSyncPlanStatus {
  ready,
  wrongScope,
  incompatibleProtocol,
  incompatibleSchema,
  snapshotRequired,
  conflicted,
  inconsistentRevision,
}

enum NativeSyncChange { snapshot, unchanged, stale, directParent, delete }

final class _SyncDataset extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView applicationId;
  external _IdentityView spaceId;
  external _IdentityView historyEpoch;
  @Uint64()
  external int schemaVersion;
  @Uint64()
  external int protocolVersion;
}

Pointer<_SyncDataset> _dataset(NativeSyncDataset data, Arena arena) {
  final out = arena<_SyncDataset>();
  _unsigned(data.schemaVersion, 'schemaVersion');
  _unsigned(data.protocolVersion, 'protocolVersion');
  out.ref
    ..structSize = sizeOf<_SyncDataset>()
    ..applicationId = _batchText(data.applicationId, arena)
    ..spaceId = _batchText(data.spaceId, arena)
    ..historyEpoch = _batchText(data.historyEpoch, arena)
    ..schemaVersion = data.schemaVersion
    ..protocolVersion = data.protocolVersion;
  return out;
}

extension GlobalSendSyncMetadata on GlobalSendNative {
  bool get supportsTransactionPlanning =>
      supportsSyncMetadata &&
      abiVersion >= 0x00010082 &&
      _library.providesSymbol('gs_sync_reconcile_transaction');

  /// Compare one source transaction to one installation's confirmed heads.
  /// A blocked transaction exposes no submittable subset.
  ({NativeSyncPlanStatus status, List<NativeSyncChange> changes})
  reconcileTransaction({
    required NativeSyncDataset source,
    required List<NativeArchivedRevision> revisions,
    required NativeSyncDataset target,
    required List<NativeArchivedRevision> confirmed,
  }) {
    if (!supportsTransactionPlanning) throw const GlobalSendNativeException(4);
    if (revisions.isEmpty ||
        revisions.length > 4096 ||
        confirmed.length > 4096) {
      throw const GlobalSendNativeException(1);
    }
    final call = _library
        .lookupFunction<
          Int32 Function(
            Pointer<_SyncDataset>,
            Pointer<_SyncRevision>,
            UintPtr,
            Pointer<_SyncDataset>,
            Pointer<_SyncRevision>,
            UintPtr,
            Pointer<Int32>,
            Pointer<Int32>,
          ),
          int Function(
            Pointer<_SyncDataset>,
            Pointer<_SyncRevision>,
            int,
            Pointer<_SyncDataset>,
            Pointer<_SyncRevision>,
            int,
            Pointer<Int32>,
            Pointer<Int32>,
          )
        >('gs_sync_reconcile_transaction');
    return using((arena) {
      final status = arena<Int32>();
      final changes = arena<Int32>(revisions.length);
      _textCheck(
        call(
          _dataset(source, arena),
          _encodeRevisions(revisions, arena),
          revisions.length,
          _dataset(target, arena),
          confirmed.isEmpty ? nullptr : _encodeRevisions(confirmed, arena),
          confirmed.length,
          status,
          changes,
        ),
      );
      return (
        status: NativeSyncPlanStatus.values[status.value],
        changes: List<NativeSyncChange>.unmodifiable([
          if (status.value == 0)
            for (var i = 0; i < revisions.length; i++)
              NativeSyncChange.values[changes[i]],
        ]),
      );
    });
  }

  bool get supportsSyncMetadata =>
      abiVersion >> 16 == 1 &&
      (abiVersion & 65535) >= 28 &&
      (featureBits & 1073741824) != 0;
}

final class _SyncMetadataApi {
  _SyncMetadataApi(DynamicLibrary library)
    : sequence = library
          .lookupFunction<
            Int32 Function(Uint64, Pointer<Int64>),
            int Function(int, Pointer<Int64>)
          >('gs_batch_metadata_sequence'),
      record = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Pointer<_SyncRevision>,
              Int64,
              Pointer<Int64>,
            ),
            int Function(int, Pointer<_SyncRevision>, int, Pointer<Int64>)
          >('gs_batch_revision_record'),
      lookup = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _SyncVersion,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              _IdentityView,
              _SyncVersion,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_revision_lookup'),
      history = library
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
          >('gs_batch_revision_history'),
      missing = library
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
          >('gs_batch_revision_missing_parents'),
      baseline = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              _IdentityView,
              _SyncVersion,
              _SyncVersion,
              UintPtr,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              _IdentityView,
              _SyncVersion,
              _SyncVersion,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_revision_common_baseline'),
      submit = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Pointer<_BatchRequest>,
              Pointer<_SyncRevision>,
              UintPtr,
              Int64,
            ),
            int Function(
              int,
              Pointer<_BatchRequest>,
              Pointer<_SyncRevision>,
              int,
              int,
            )
          >('gs_batch_submit_with_revisions'),
      outbound = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Int64,
              Int64,
              Int32,
              Int32,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              int,
              int,
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_recovery_outbound'),
      inbound = library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Int64,
              Int64,
              Int32,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            ),
            int Function(
              int,
              int,
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_MetadataSinkC>>,
            )
          >('gs_batch_recovery_inbound');
  final int Function(int, Pointer<Int64>) sequence;
  final int Function(int, Pointer<_SyncRevision>, int, Pointer<Int64>) record;
  final int Function(
    int,
    _IdentityView,
    _SyncVersion,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  lookup;
  final int Function(
    int,
    _IdentityView,
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  history;
  final int Function(
    int,
    _IdentityView,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  missing;
  final int Function(
    int,
    _IdentityView,
    _SyncVersion,
    _SyncVersion,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  baseline;
  final int Function(
    int,
    Pointer<_BatchRequest>,
    Pointer<_SyncRevision>,
    int,
    int,
  )
  submit;
  final int Function(
    int,
    int,
    int,
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  outbound;
  final int Function(
    int,
    int,
    int,
    int,
    Pointer<Void>,
    Pointer<NativeFunction<_MetadataSinkC>>,
  )
  inbound;
}

extension NativeBatchSyncMetadata on NativeBatchStore {
  _SyncMetadataApi _metadataApi() {
    _requireLive();
    final v = _api.library.lookupFunction<Uint32 Function(), int Function()>(
      'gs_sdk_abi_version',
    )();
    final f = _api.library.lookupFunction<Uint64 Function(), int Function()>(
      'gs_sdk_features',
    )();
    if (v >> 16 != 1 || (v & 65535) < 28 || (f & 1073741824) == 0)
      throw const GlobalSendNativeException(4);
    return _SyncMetadataApi(_api.library);
  }

  int get metadataSequence => using((a) {
    final api = _metadataApi(), out = a<Int64>();
    _textCheck(api.sequence(_handle, out));
    return out.value;
  });
  int revisionRecord(
    NativeArchivedRevision revision, {
    required int expectedSequence,
  }) {
    _unsigned(expectedSequence, 'expectedSequence');
    final api = _metadataApi();
    return using((a) {
      final out = a<Int64>();
      _textCheck(
        api.record(
          _handle,
          _encodeRevisions([revision], a),
          expectedSequence,
          out,
        ),
      );
      return out.value;
    });
  }

  NativeArchivedRevision? revisionLookup(
    String objectId,
    Map<String, int> version,
  ) {
    final api = _metadataApi();
    return using((a) {
      final j = _readMetadata(
        (s) => api.lookup(
          _handle,
          _batchText(objectId, a),
          _encodeVersion(version, a),
          nullptr,
          s,
        ),
        allowAbsent: true,
      );
      return j == null ? null : NativeArchivedRevision._json(j);
    });
  }

  NativeRevisionHistoryPage revisionHistory(
    String objectId, {
    int afterSequence = 0,
    int limit = 256,
  }) {
    _metadataPaging(afterSequence, limit);
    final api = _metadataApi();
    return using(
      (a) => _metadataPage(
        _readMetadata(
          (s) => api.history(
            _handle,
            _batchText(objectId, a),
            afterSequence,
            limit,
            nullptr,
            s,
          ),
        )!,
        (j) => NativeRevisionHistoryEntry(
          j['sequence'] as int,
          NativeArchivedRevision._json(j['revision'] as Map<String, dynamic>),
        ),
      ),
    );
  }

  List<Map<String, int>> revisionMissingParents(String objectId) {
    final api = _metadataApi();
    return using((a) {
      final j = _readMetadata(
        (s) => api.missing(_handle, _batchText(objectId, a), nullptr, s),
      )!;
      return List.unmodifiable((j['versions'] as List).map(_metadataVersion));
    });
  }

  NativeCommonBaselineReport revisionCommonBaseline(
    String objectId,
    Map<String, int> left,
    Map<String, int> right, {
    required int traversalBudget,
  }) {
    _unsigned(traversalBudget, 'traversalBudget');
    final api = _metadataApi();
    return using(
      (a) => NativeCommonBaselineReport._json(
        _readMetadata(
          (s) => api.baseline(
            _handle,
            _batchText(objectId, a),
            _encodeVersion(left, a),
            _encodeVersion(right, a),
            traversalBudget,
            nullptr,
            s,
          ),
        )!,
      ),
    );
  }

  void submitWithRevisions({
    required String batchId,
    required Uint8List payload,
    required List<String> targets,
    List<NativeBatchAttachment> attachments = const [],
    required List<NativeArchivedRevision> revisions,
    required int expectedSequence,
  }) {
    if (revisions.isEmpty)
      throw ArgumentError('At least one revision is required');
    _unsigned(expectedSequence, 'expectedSequence');
    final api = _metadataApi();
    using(
      (a) => _textCheck(
        api.submit(
          _handle,
          _encodeBatchRequest(a, batchId, payload, targets, attachments),
          _encodeRevisions(revisions, a),
          revisions.length,
          expectedSequence,
        ),
      ),
    );
  }

  NativeMetadataPage<NativeOutboundRecoveryEntry> recoveryOutbound({
    int afterSequence = 0,
    required int throughSequence,
    int scanLimit = 256,
    bool pendingOnly = true,
  }) {
    _metadataPaging(afterSequence, scanLimit);
    _unsigned(throughSequence, 'throughSequence');
    final api = _metadataApi();
    return _metadataPage(
      _readMetadata(
        (s) => api.outbound(
          _handle,
          afterSequence,
          throughSequence,
          scanLimit,
          pendingOnly ? 1 : 0,
          nullptr,
          s,
        ),
      )!,
      NativeOutboundRecoveryEntry._json,
    );
  }

  /// Includes confirmed declarations: reconcile against the host business epoch.
  NativeMetadataPage<NativeInboundRecoveryEntry> recoveryInbound({
    int afterSequence = 0,
    required int throughSequence,
    int scanLimit = 256,
  }) {
    _metadataPaging(afterSequence, scanLimit);
    _unsigned(throughSequence, 'throughSequence');
    final api = _metadataApi();
    return _metadataPage(
      _readMetadata(
        (s) => api.inbound(
          _handle,
          afterSequence,
          throughSequence,
          scanLimit,
          nullptr,
          s,
        ),
      )!,
      NativeInboundRecoveryEntry._json,
    );
  }
}

void _metadataPaging(int after, int limit) {
  _unsigned(after, 'afterSequence');
  if (limit < 1 || limit > 256)
    throw ArgumentError.value(limit, 'limit', 'Expected 1..256');
}

NativeMetadataPage<T> _metadataPage<T>(
  Map<String, dynamic> j,
  T Function(Map<String, dynamic>) entry,
) => NativeMetadataPage(
  List.unmodifiable(
    (j['entries'] as List).map((v) => entry(v as Map<String, dynamic>)),
  ),
  j['nextSequence'] as int,
  j['throughSequence'] as int,
  j['hasMore'] as bool,
);
Map<String, dynamic>? _readMetadata(
  int Function(Pointer<NativeFunction<_MetadataSinkC>>) call, {
  bool allowAbsent = false,
}) {
  final bytes = BytesBuilder(copy: true);
  Object? callbackError;
  StackTrace? callbackStack;
  final callback = NativeCallable<_MetadataSinkC>.isolateLocal((
    Pointer<Void> context,
    Pointer<Uint8> data,
    int length,
  ) {
    try {
      bytes.add(data.asTypedList(length));
      return 0;
    } catch (e, st) {
      callbackError = e;
      callbackStack = st;
      return 3;
    }
  }, exceptionalReturn: 3);
  int status;
  try {
    status = call(callback.nativeFunction);
  } finally {
    callback.close();
  }
  if (callbackError != null)
    Error.throwWithStackTrace(callbackError!, callbackStack!);
  if (allowAbsent && status == NativeCallStatus.noContent.index) return null;
  _textCheck(status);
  return jsonDecode(utf8.decode(bytes.takeBytes())) as Map<String, dynamic>;
}

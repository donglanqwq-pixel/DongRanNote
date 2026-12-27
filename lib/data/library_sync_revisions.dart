part of 'library_repository.dart';

/// Process-local epoch protection for a prepared synchronous SDK callback.
/// While holding this lease, use only already prepared credentials and epoch.
/// Release before applying business changes or awaiting any repository request:
/// a replacement restore may already be waiting inside the repository queue.
class NoteSyncEpochLease {
  NoteSyncEpochLease._(this.epoch, this._release);
  final String epoch;
  void Function()? _release;

  /// Synchronous and idempotent; never enters the repository queue.
  void close() {
    final release = _release;
    _release = null;
    release?.call();
  }
}

Map<String, int> _syncCanonicalVersion(Map input) {
  final result = <String, int>{};
  for (final entry in input.entries) {
    final key = entry.key, count = entry.value;
    if (key is! String ||
        key.isEmpty ||
        count is! int ||
        count < 0 ||
        count > 9007199254740991) {
      throw const FormatException('同步修订版本向量无效');
    }
    if (count != 0) result[key] = count;
  }
  final keys = result.keys.toList()..sort();
  return {for (final key in keys) key: result[key]!};
}

// A sub-megabyte snapshot may still reconstruct thousands of ink samples.
const _syncRevisionComputeMinBytes = 128 * 1024;

/// Keep admitted entries stable during scans, even when the working set
/// exceeds the budget. A hit still rereads and compares all custody bytes.
class _SyncRevisionDecodeCache {
  static const _maxBytes = 24 * 1024 * 1024;
  static const _maxEntries = 32;
  final _entries =
      <String, ({Uint8List body, NoteSyncRevision revision, int size})>{};
  int _bytes = 0;

  ({Uint8List body, NoteSyncRevision revision, int size})? operator [](
    String contentId,
  ) => _entries[contentId];

  void remove(String contentId) {
    final entry = _entries.remove(contentId);
    if (entry != null) _bytes -= entry.size;
  }

  // Prune only after a full, validated source capture. A partial scan (or
  // reading conflict history) cannot tell which other heads are still hot.
  void retainWorkingSet(Set<String> revisions) {
    for (final id in _entries.keys.toList()) {
      if (!revisions.contains(id)) remove(id);
    }
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }

  void restore(
    String contentId,
    ({Uint8List body, NoteSyncRevision revision, int size}) entry,
  ) {
    _entries[contentId] = entry;
    _bytes += entry.size;
  }

  Future<void> remember(
    String contentId,
    Uint8List body,
    NoteSyncRevision revision,
  ) async {
    if (_entries.length >= _maxEntries) return;
    // Count all retained payloads plus an allowance for map/address/version
    // objects. The snapshot message shares the projection's owned byte lists.
    var size =
        body.length +
        1024 +
        (contentId.length +
                revision.noteId.length +
                revision.message.revisionId.length) *
            2;
    final slice = Stopwatch()..start();
    for (final entry in revision.message.upserts.entries) {
      size +=
          entry.value.length +
          256 +
          (entry.key.id.length + entry.key.parentId.length) * 2;
      if (size > _maxBytes - _bytes) return;
      if (slice.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        slice.reset();
      }
    }
    for (final entry in revision.message.outgoingAttachments.entries) {
      size += entry.value.length + 128 + entry.key.length * 2;
    }
    for (final version in [
      revision.message.version,
      ...revision.message.parents,
    ]) {
      for (final key in version.keys) {
        size += 128 + key.length * 2;
      }
    }
    if (size > _maxBytes - _bytes) return;
    // Storage readers may return mutable buffers. Own the exact verified body
    // so later in-place damage cannot also change our comparison baseline.
    final ownedBody = Uint8List(body.length);
    slice.reset();
    for (var start = 0; start < body.length; start += 256 * 1024) {
      final end = (start + 256 * 1024).clamp(start, body.length);
      ownedBody.setRange(start, end, body, start);
      if (slice.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        slice.reset();
      }
    }
    _entries[contentId] = (
      body: ownedBody.asUnmodifiableView(),
      revision: revision,
      size: size,
    );
    _bytes += size;
  }
}

NoteSyncRevision _materializeSyncRevision(
  (NoteSyncMessage, Map<String, Uint8List>) input,
) {
  final (message, attachments) = input;
  return NoteSyncRevision.fromMessage(
    message,
    projection: message.kind == NoteSyncMessageKind.delete
        ? null
        : message.materialize(receivedAttachments: attachments),
  );
}

// Finish attachment-free bodies in the decoding isolate, avoiding a second
// transfer of their decoded records. Store access remains with the caller.
(NoteSyncMessage, NoteSyncRevision?) _decodeSyncRevision(Uint8List body) {
  final message = NoteSyncMessage.decode(body);
  if (message.kind == NoteSyncMessageKind.delta) {
    throw const FormatException('保管的修订必须是完整快照或删除');
  }
  if (message.upserts.keys.any(
    (address) => address.kind == NoteSyncRecordKind.asset,
  )) {
    return (message, null);
  }
  final revision = _materializeSyncRevision((message, const {}));
  return (revision.message, revision);
}

Uint8List _encodeSyncRevision(NoteSyncMessage message) => message.encode();

bool _largeSyncRevisionMessage(NoteSyncMessage message) {
  var encodedRecordBytes = 0;
  for (final bytes in message.upserts.values) {
    encodedRecordBytes += ((bytes.length + 2) ~/ 3) * 4;
    if (encodedRecordBytes >= _syncRevisionComputeMinBytes) return true;
  }
  return false;
}

extension LibrarySyncRevisions on LibraryRepository {
  Future<String> _syncRevisionVersionKey(
    String noteId,
    Map<String, int> canonicalVersion,
  ) async {
    if (noteId.isEmpty) throw const FormatException('笔记身份不能为空');
    return 'sync/revision-versions-v1/${await contentDigest(encodeJson([noteId, canonicalVersion]))}';
  }

  /// Exact provider-content lookup only; causal comparison and graph traversal
  /// remain owned by the SDK.
  Future<NoteSyncRevision?> readSyncRevisionVersion(
    String noteId,
    Map<String, int> version,
  ) {
    final canonical = _syncCanonicalVersion(version);
    return _ordered(() async {
      await _validateSyncRead();
      final bytes = await store.read(
        await _syncRevisionVersionKey(noteId, canonical),
      );
      if (bytes == null) return null;
      final json = decodeJsonMap(bytes);
      if (json.length != 4 ||
          json['schemaVersion'] is! int ||
          json['schemaVersion'] != 1 ||
          json['noteId'] != noteId ||
          json['version'] is! Map ||
          json['contentId'] is! String) {
        throw const FormatException('同步修订版本索引损坏');
      }
      final storedVersion = _syncCanonicalVersion(json['version'] as Map);
      if (!mapEquals(storedVersion, canonical) ||
          !mapEquals(json['version'] as Map, storedVersion)) {
        throw const FormatException('同步修订版本索引向量不符');
      }
      final revision = await _readSyncRevision(json['contentId'] as String);
      if (revision == null ||
          revision.noteId != noteId ||
          !mapEquals(
            _syncCanonicalVersion(revision.message.version),
            canonical,
          )) {
        throw const FormatException('同步修订版本索引正文缺失或身份不符');
      }
      return revision;
    });
  }

  // An idle receive poll takes this lease even when no peer connects.
  // Preserve its place in the writer queue and its restore barrier, but
  // don't cancel the in-progress cache build on every accept timeout.
  Future<NoteSyncEpochLease> acquireSyncEpochLease() => _serialized(() async {
    final epoch = await _checkedSyncEpoch();
    if (_syncEpochLeaseCount++ == 0) {
      _syncEpochLeasesDrained = Completer<void>();
    }
    return NoteSyncEpochLease._(epoch, () {
      if (--_syncEpochLeaseCount == 0) {
        final drained = _syncEpochLeasesDrained!;
        _syncEpochLeasesDrained = null;
        drained.complete();
      }
    });
  });

  Future<String> _syncHeadKey(String noteId) async =>
      'sync/heads-v1/${await contentDigest(Uint8List.fromList(utf8.encode(noteId)))}';

  String _syncRevisionRoot(String contentId) {
    if (!RegExp(r'^note-revision-v1:[a-f0-9]{64}$').hasMatch(contentId)) {
      throw const FormatException('同步修订内容身份无效');
    }
    return 'sync/revisions-v1/${contentId.split(':').last}';
  }

  Future<String> _syncRevisionAssetKey(String root, String assetId) async =>
      '$root/asset/${await contentDigest(Uint8List.fromList(utf8.encode(assetId)))}';

  Future<NoteSyncHead?> syncHead(String noteId) => _ordered(() async {
    await _validateRead();
    return _readSyncHead(noteId);
  });

  Future<NoteSyncHead?> _readSyncHead(String noteId) async {
    final bytes = await store.read(await _syncHeadKey(noteId));
    if (bytes == null) return null;
    final head = NoteSyncHead.fromJson(decodeJsonMap(bytes));
    if (head.noteId != noteId) throw const FormatException('同步当前修订笔记身份不符');
    return head;
  }

  Future<NoteSyncRevision?> readSyncRevision(String contentId) =>
      _ordered(() async {
        await _validateSyncRead();
        return _readSyncRevision(contentId);
      });

  /// A cold outbox can compare the original snapshot envelope without
  /// materializing the notebook or loading any of its attachments. This
  /// message is only for matching an existing task, never for a new send.
  Future<NoteSyncMessage?> readSyncSnapshotForMatch(
    String contentId,
    int remainingBytes,
  ) => _ordered(() async {
    await _validateRead();
    final body = await store.read('${_syncRevisionRoot(contentId)}/body');
    if (body == null || body.length > remainingBytes) return null;
    final message = body.length >= _syncRevisionComputeMinBytes
        ? await compute(NoteSyncMessage.decode, body)
        : NoteSyncMessage.decode(body);
    if (message.kind == NoteSyncMessageKind.delta ||
        NoteSyncRevision.contentIdFor(message.noteId, message.revisionId) !=
            contentId) {
      return null;
    }
    return message;
  });

  Future<NoteSyncRevision?> _readSyncRevision(
    String contentId, {
    Future<Uint8List?> Function(String key)? readBytes,
  }) async {
    final read = readBytes ?? store.read;
    final root = _syncRevisionRoot(contentId);
    final body = await read('$root/body');
    if (body == null) {
      _syncRevisionDecodeCache.remove(contentId);
      return null;
    }
    final attachments = <String, Uint8List>{};
    final cached = _syncRevisionDecodeCache[contentId];
    if (cached != null) {
      // Invalidate before any awaited validation, including failed reads.
      _syncRevisionDecodeCache.remove(contentId);
      if (await sameSyncBytes(body, cached.body)) {
        var sameAttachments = true;
        for (final entry
            in cached.revision.message.outgoingAttachments.entries) {
          final bytes = await read(
            await _syncRevisionAssetKey(root, entry.key),
          );
          if (bytes == null) throw const FormatException('保管的修订附件缺失');
          attachments[entry.key] = bytes;
          if (!await sameSyncBytes(bytes, entry.value)) {
            sameAttachments = false;
          }
        }
        if (sameAttachments) {
          // Retain the same owned baseline without another body copy.
          _syncRevisionDecodeCache.restore(contentId, cached);
          return cached.revision;
        }
      }
    }
    final largeBody = body.length >= _syncRevisionComputeMinBytes;
    final (message, preparedRevision) = largeBody
        ? await compute(
            _decodeSyncRevision,
            body,
            debugLabel: 'notes.sync.revision.decode',
          )
        : _decodeSyncRevision(body);
    var attachmentBytes = 0;
    for (final address in message.upserts.keys) {
      if (address.kind != NoteSyncRecordKind.asset) continue;
      final bytes =
          attachments[address.id] ??
          await read(await _syncRevisionAssetKey(root, address.id));
      if (bytes == null) throw const FormatException('保管的修订附件缺失');
      attachments[address.id] = bytes;
      attachmentBytes += bytes.length;
    }
    final NoteSyncRevision revision =
        preparedRevision ??
        (largeBody || attachmentBytes >= _syncRevisionComputeMinBytes
            ? await compute(_materializeSyncRevision, (
                message,
                attachments,
              ), debugLabel: 'notes.sync.revision.materialize')
            : _materializeSyncRevision((message, attachments)));
    if (revision.contentId != contentId) {
      throw const FormatException('保管的修订身份不符');
    }
    await _syncRevisionDecodeCache.remember(contentId, body, revision);
    return revision;
  }

  Future<void> saveSyncRevision({
    required NoteSyncRevisionUpdate update,
    required String expectedBusinessEpoch,
    required int expectedRestoreEpoch,
    required CommittedNoteSyncRead? localRead,
  }) => _enqueue(() async {
    await _validateRead();
    final epoch = await _readSyncEpoch();
    if (epoch != expectedBusinessEpoch ||
        _restoreEpoch != expectedRestoreEpoch) {
      throw const StoreConflictException(message: '资料库代次已改变，需要重新对账');
    }
    final noteId = update.revision.noteId;
    if (localRead != null
        ? !_syncReadCurrent(localRead) || localRead.notebook.id != noteId
        : _entries.containsKey(noteId)) {
      throw const StoreConflictException(message: '本地笔记已变化，需要重新准备同步修订');
    }
    await _commit(await _syncRevisionWrites(update, epoch));
  });

  Future<Map<String, Uint8List>> _syncRevisionWrites(
    NoteSyncRevisionUpdate update,
    String epoch,
  ) async {
    final revision = update.revision;
    final current = await _readSyncHead(revision.noteId);
    final expected = update.expectedHead;
    if (current?.noteId != expected?.noteId ||
        current?.businessEpoch != expected?.businessEpoch ||
        current?.contentId != expected?.contentId ||
        (expected != null && expected.noteId != revision.noteId)) {
      throw const StoreConflictException(message: '同步当前修订已变化，需要重新准备');
    }
    final root = _syncRevisionRoot(revision.contentId);
    final writes = <String, Uint8List>{};
    // Share the same bytes between damage validation and immutable comparison,
    // including absent keys. This snapshot belongs only to this queued write.
    final existingBytes = <String, Uint8List?>{};
    Future<Uint8List?> readOnce(String key) async {
      if (!existingBytes.containsKey(key)) {
        existingBytes[key] = await store.read(key);
      }
      return existingBytes[key];
    }

    final existingBody = await readOnce('$root/body');
    Future<void> immutable(String key, Uint8List bytes) async {
      final existing = await readOnce(key);
      if (existing != null && !listEquals(existing, bytes)) {
        throw const StoreConflictException(message: '不可变同步修订身份已被其他内容占用');
      }
      if (existing == null) writes[key] = bytes;
    }

    // A published body with missing/corrupt attachments is damage, not an
    // invitation to silently reconstruct the original custody record.
    if (existingBody != null) {
      await _readSyncRevision(revision.contentId, readBytes: readOnce);
    }
    final encodedBody = _largeSyncRevisionMessage(revision.message)
        ? await compute(
            _encodeSyncRevision,
            revision.message,
            debugLabel: 'notes.sync.revision.encode',
          )
        : _encodeSyncRevision(revision.message);
    await immutable('$root/body', encodedBody);
    final canonicalVersion = _syncCanonicalVersion(revision.message.version);
    await immutable(
      await _syncRevisionVersionKey(revision.noteId, canonicalVersion),
      encodeJson({
        'schemaVersion': 1,
        'noteId': revision.noteId,
        'version': canonicalVersion,
        'contentId': revision.contentId,
      }),
    );
    for (final entry
        in revision.projection?.attachments.entries ??
            <MapEntry<String, Uint8List>>[]) {
      await immutable(
        await _syncRevisionAssetKey(root, entry.key),
        entry.value,
      );
    }
    if (update.selectHead) {
      writes[await _syncHeadKey(revision.noteId)] = encodeJson(
        NoteSyncHead(
          noteId: revision.noteId,
          businessEpoch: epoch,
          contentId: revision.contentId,
        ).toJson(),
      );
    }
    return writes;
  }
}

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
      await _validateRead();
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

  Future<NoteSyncEpochLease> acquireSyncEpochLease() => _ordered(() async {
    await _validateRead();
    final epoch = await _readSyncEpoch();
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
        await _validateRead();
        return _readSyncRevision(contentId);
      });

  Future<NoteSyncRevision?> _readSyncRevision(String contentId) async {
    final root = _syncRevisionRoot(contentId);
    final body = await store.read('$root/body');
    if (body == null) return null;
    final message = NoteSyncMessage.decode(body);
    if (message.kind == NoteSyncMessageKind.delta) {
      throw const FormatException('保管的修订必须是完整快照或删除');
    }
    final attachments = <String, Uint8List>{};
    for (final address in message.upserts.keys) {
      if (address.kind != NoteSyncRecordKind.asset) continue;
      final bytes = await store.read(
        await _syncRevisionAssetKey(root, address.id),
      );
      if (bytes == null) throw const FormatException('保管的修订附件缺失');
      attachments[address.id] = bytes;
    }
    final revision = NoteSyncRevision.fromMessage(
      message,
      projection: message.kind == NoteSyncMessageKind.delete
          ? null
          : message.materialize(receivedAttachments: attachments),
    );
    if (revision.contentId != contentId) {
      throw const FormatException('保管的修订身份不符');
    }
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
    final existingBody = await store.read('$root/body');
    Future<void> immutable(String key, Uint8List bytes) async {
      final existing = await store.read(key);
      if (existing != null && !listEquals(existing, bytes)) {
        throw const StoreConflictException(message: '不可变同步修订身份已被其他内容占用');
      }
      if (existing == null) writes[key] = bytes;
    }

    // A published body with missing/corrupt attachments is damage, not an
    // invitation to silently reconstruct the original custody record.
    if (existingBody != null) await _readSyncRevision(revision.contentId);
    await immutable('$root/body', revision.message.encode());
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

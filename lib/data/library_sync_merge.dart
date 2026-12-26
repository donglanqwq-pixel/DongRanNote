part of 'library_repository.dart';

/// Durable local confirmation, atomically published with the selected body.
/// It is not an incoming batch receipt or a separate transport queue.
class NoteSyncMergeCommit {
  const NoteSyncMergeCommit({
    required this.conflictId,
    required this.objectId,
    required this.localRevision,
    required this.remoteRevision,
    required this.businessEpoch,
    required this.replicaId,
    required this.mergedContentId,
    required this.revisionContentIds,
  });
  final String conflictId, objectId, localRevision, remoteRevision;
  final String businessEpoch, replicaId, mergedContentId;
  final List<String> revisionContentIds;

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'conflictId': conflictId,
    'objectId': objectId,
    'localRevision': localRevision,
    'remoteRevision': remoteRevision,
    'businessEpoch': businessEpoch,
    'replicaId': replicaId,
    'mergedContentId': mergedContentId,
    'revisionContentIds': revisionContentIds,
  };
  factory NoteSyncMergeCommit.fromJson(Map<String, dynamic> json) {
    if (json['schemaVersion'] != 1) throw const FormatException('不支持的合并凭据');
    return NoteSyncMergeCommit(
      conflictId: json['conflictId'] as String,
      objectId: json['objectId'] as String,
      localRevision: json['localRevision'] as String,
      remoteRevision: json['remoteRevision'] as String,
      businessEpoch: json['businessEpoch'] as String,
      replicaId: json['replicaId'] as String,
      mergedContentId: json['mergedContentId'] as String,
      revisionContentIds: (json['revisionContentIds'] as List).cast<String>(),
    );
  }
}

extension LibrarySyncMerge on LibraryRepository {
  Future<String> _syncMergeKey(String conflictId) async =>
      'sync/merge-resolutions-v1/${await contentDigest(encodeJson(conflictId))}';

  Future<NoteSyncMergeCommit?> syncMergeCommit(String conflictId) =>
      _ordered(() async {
        await _validateRead();
        final bytes = await store.read(await _syncMergeKey(conflictId));
        if (bytes == null) return null;
        final result = NoteSyncMergeCommit.fromJson(decodeJsonMap(bytes));
        if (result.conflictId != conflictId) {
          throw const FormatException('合并凭据身份不符');
        }
        return result;
      });

  Future<void> commitSyncMerge({
    required NoteSyncMergeCommit result,
    required NoteSyncRevisionUpdate update,
    required NoteSyncRevision? retainedLocal,
    required CommittedNoteSyncRead localRead,
  }) => _enqueue(() async {
    await _validateRead();
    final key = await _syncMergeKey(result.conflictId);
    final original = await store.read(key);
    if (original != null) {
      if (!listEquals(original, encodeJson(result.toJson()))) {
        throw const StoreConflictException(message: '该冲突已有其他合并结果');
      }
      return;
    }
    final epoch = await _readSyncEpoch();
    if (epoch != result.businessEpoch || !_syncReadCurrent(localRead)) {
      throw const StoreConflictException(message: '本机内容或资料库代次已改变，请重新合并');
    }
    final revision = update.revision;
    final snapshot = revision.projection?.toSnapshot();
    if (snapshot == null ||
        revision.noteId != localRead.notebook.id ||
        result.objectId != 'notebook/${revision.noteId}' ||
        result.mergedContentId != revision.contentId ||
        !update.selectHead) {
      throw const FormatException('合并只接受同一本普通笔记');
    }
    // A merge may choose a different location but must never publish the
    // historical folder tree in its snapshot over the current library.
    final chosen = snapshot.notebooks.single;
    validateLibrarySyncTopology(
      notebooks: {
        chosen.id: _entries[chosen.id]!.copyWith(
          folderId: chosen.folderId,
          deletedAt: chosen.deletedAt,
        ),
      },
      folders: _folders,
    );
    for (final asset in snapshot.assets.values) {
      final old = _assets[asset.id];
      if (old != null &&
          (old.sha256 != asset.sha256 || old.size != asset.size)) {
        throw const StoreConflictException(message: '资源身份已被其他内容占用');
      }
    }
    final writes = <String, Uint8List>{key: encodeJson(result.toJson())};
    if (retainedLocal != null) {
      writes.addAll(
        await _syncRevisionWrites(
          NoteSyncRevisionUpdate(
            revision: retainedLocal,
            expectedHead: update.expectedHead,
            selectHead: false,
          ),
          epoch,
        ),
      );
    }
    writes.addAll(await _syncRevisionWrites(update, epoch));
    final pages = snapshot.notebooks.single.pages.map((p) => p.id).toSet();
    await _applySnapshot(
      LibrarySnapshot(
        notebooks: snapshot.notebooks,
        folders: _folders.values.toList(),
        settings: _settings,
        recent: _recent,
        assets: {..._assets, ...snapshot.assets},
        assetBytes: snapshot.assetBytes,
      ),
      additive: true,
      syncRecords: writes,
      syncDeletes: {
        for (final id in localRead.notebook.pages.map((p) => p.id))
          if (!pages.contains(id)) 'page/${revision.noteId}/$id',
      },
      beforePublish: () => NoteSyncEditorGuard.forRepository(
        this,
      ).beforePublish([revision.noteId]),
    );
  });
}

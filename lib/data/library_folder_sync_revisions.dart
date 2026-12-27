part of 'library_repository.dart';

Map<String, int> _folderSyncCanonicalVersion(Map input) => {
  for (final entry in ownSyncVersion(input).entries)
    if (entry.value != 0) entry.key: entry.value,
};

extension LibraryFolderSyncRevisions on LibraryRepository {
  Future<String> _folderSyncHeadKey(String folderId) async =>
      'sync/folder-heads-v1/${await contentDigest(Uint8List.fromList(utf8.encode(folderId)))}';

  String _folderSyncRevisionRoot(String contentId) {
    if (!RegExp(r'^folder-revision-v1:[a-f0-9]{64}$').hasMatch(contentId)) {
      throw const FormatException('文件夹同步修订内容身份无效');
    }
    return 'sync/folder-revisions-v1/${contentId.split(':').last}';
  }

  Future<String> _folderSyncRevisionVersionKey(
    String folderId,
    Map<String, int> version,
  ) async {
    if (folderId.isEmpty) throw const FormatException('文件夹身份不能为空');
    return 'sync/folder-revision-versions-v1/${await contentDigest(encodeJson([folderId, version]))}';
  }

  Future<NoteFolderSyncHead?> syncFolderHead(String folderId) =>
      _ordered(() async {
        await _validateRead();
        return _readSyncFolderHead(folderId);
      });

  Future<NoteFolderSyncHead?> _readSyncFolderHead(String folderId) async {
    final bytes = await store.read(await _folderSyncHeadKey(folderId));
    if (bytes == null) return null;
    final head = NoteFolderSyncHead.fromJson(decodeJsonMap(bytes));
    if (head.folderId != folderId) {
      throw const FormatException('文件夹同步当前修订身份不符');
    }
    return head;
  }

  Future<NoteFolderSyncRevision?> readSyncFolderRevision(String contentId) =>
      _ordered(() async {
        await _validateSyncRead();
        return _readSyncFolderRevision(contentId);
      });

  Future<NoteFolderSyncRevision?> _readSyncFolderRevision(
    String contentId,
  ) async {
    final root = _folderSyncRevisionRoot(contentId);
    final bytes = await store.read('$root/body');
    if (bytes == null) return null;
    final revision = NoteFolderSyncRevision.fromMessage(
      NoteFolderSyncMessage.fromJson(decodeJsonMap(bytes)),
    );
    if (revision.contentId != contentId) {
      throw const FormatException('保管的文件夹修订身份不符');
    }
    return revision;
  }

  Future<NoteFolderSyncRevision?> readSyncFolderRevisionVersion(
    String folderId,
    Map<String, int> version,
  ) {
    final canonical = _folderSyncCanonicalVersion(version);
    return _ordered(() async {
      await _validateSyncRead();
      final bytes = await store.read(
        await _folderSyncRevisionVersionKey(folderId, canonical),
      );
      if (bytes == null) return null;
      final json = decodeJsonMap(bytes);
      if (json.length != 4 ||
          json['schemaVersion'] is! int ||
          json['schemaVersion'] != 1 ||
          json['folderId'] != folderId ||
          json['version'] is! Map ||
          json['contentId'] is! String) {
        throw const FormatException('文件夹同步修订版本索引损坏');
      }
      final stored = _folderSyncCanonicalVersion(json['version'] as Map);
      if (!mapEquals(stored, canonical) ||
          !mapEquals(json['version'] as Map, stored)) {
        throw const FormatException('文件夹同步修订版本索引向量不符');
      }
      final revision = await _readSyncFolderRevision(
        json['contentId'] as String,
      );
      if (revision == null ||
          revision.folderId != folderId ||
          !mapEquals(
            _folderSyncCanonicalVersion(revision.message.version),
            canonical,
          )) {
        throw const FormatException('文件夹同步修订版本索引正文缺失或身份不符');
      }
      return revision;
    });
  }

  Future<void> saveSyncFolderRevision({
    required NoteFolderSyncRevisionUpdate update,
    required String expectedBusinessEpoch,
    required int expectedRestoreEpoch,
    required NoteFolder? expectedFolder,
  }) => _enqueue(() async {
    await _validateRead();
    final epoch = await _readSyncEpoch();
    if (epoch != expectedBusinessEpoch ||
        _restoreEpoch != expectedRestoreEpoch) {
      throw const StoreConflictException(message: '资料库代次已改变，需要重新对账');
    }
    final revision = update.revision;
    final current = _folders[revision.folderId];
    bool sameFolder(NoteFolder? a, NoteFolder? b) => a == null || b == null
        ? a == null && b == null
        : listEquals(encodeJson(a.toJson()), encodeJson(b.toJson()));
    if (!sameFolder(current, expectedFolder)) {
      throw const StoreConflictException(message: '本地文件夹已变化，需要重新准备同步修订');
    }
    if (update.selectHead && !sameFolder(current, revision.message.folder)) {
      throw const StoreConflictException(message: '文件夹当前修订必须与本地内容一致');
    }
    await _commit(await _folderSyncRevisionWrites(update, epoch));
  });

  /// Prepare immutable facts and a head CAS for the caller's single commit.
  /// Applying incoming business metadata is the atomic publisher's responsibility.
  Future<Map<String, Uint8List>> _folderSyncRevisionWrites(
    NoteFolderSyncRevisionUpdate update,
    String epoch,
  ) async {
    final revision = update.revision;
    final current = await _readSyncFolderHead(revision.folderId);
    final expected = update.expectedHead;
    if (current?.folderId != expected?.folderId ||
        current?.businessEpoch != expected?.businessEpoch ||
        current?.contentId != expected?.contentId ||
        (expected != null && expected.folderId != revision.folderId)) {
      throw const StoreConflictException(message: '文件夹同步当前修订已变化，需要重新准备');
    }
    final root = _folderSyncRevisionRoot(revision.contentId);
    final writes = <String, Uint8List>{};
    Future<void> immutable(String key, Uint8List bytes) async {
      final existing = await store.read(key);
      if (existing != null && !listEquals(existing, bytes)) {
        throw const StoreConflictException(message: '不可变文件夹修订身份已被其他内容占用');
      }
      if (existing == null) writes[key] = bytes;
    }

    final canonical = _folderSyncCanonicalVersion(revision.message.version);
    // A published index must still resolve to its original complete body.
    final indexKey = await _folderSyncRevisionVersionKey(
      revision.folderId,
      canonical,
    );
    final existingIndex = await store.read(indexKey);
    if (existingIndex != null) {
      final json = decodeJsonMap(existingIndex);
      if (json['contentId'] is! String ||
          await _readSyncFolderRevision(json['contentId'] as String) == null) {
        throw const FormatException('文件夹同步修订版本索引正文缺失');
      }
    }
    await immutable('$root/body', encodeJson(revision.message.toJson()));
    await immutable(
      indexKey,
      encodeJson({
        'schemaVersion': 1,
        'folderId': revision.folderId,
        'version': canonical,
        'contentId': revision.contentId,
      }),
    );
    if (update.selectHead) {
      writes[await _folderSyncHeadKey(revision.folderId)] = encodeJson(
        NoteFolderSyncHead(
          folderId: revision.folderId,
          businessEpoch: epoch,
          contentId: revision.contentId,
        ).toJson(),
      );
    }
    return writes;
  }
}

part of 'library_repository.dart';

/// An ephemeral view of one committed notebook, retaining its original IDs.
/// The local checkpoint detects invalidation; it is not a causal sync revision
/// or a durable SDK task. Attachments must be acquired before admission.
class CommittedNoteSyncRead {
  CommittedNoteSyncRead._({
    required this.notebook,
    required List<NoteFolder> folders,
    required Map<String, AssetRecord> assets,
    required this.catalogRevision,
    required this._syncSourceRevision,
    required this.restoreEpoch,
    required this._owner,
    required this._entry,
  }) : folders = List.unmodifiable(folders),
       assets = Map.unmodifiable(assets);

  final Notebook notebook;
  final List<NoteFolder> folders;
  final Map<String, AssetRecord> assets;
  final int catalogRevision, restoreEpoch;
  final int _syncSourceRevision;
  final LibraryRepository _owner;
  final NotebookCatalogEntry _entry;
}

/// Read-side provider preparation. The host's GlobalSend SDK owns transport,
/// causal versions, durable queues and scheduling; no network or business
/// writes occur here.
extension LibrarySyncSource on LibraryRepository {
  /// Acquires a complete in-memory snapshot under one committed checkpoint.
  /// A durable SDK outbox must take custody before reporting it accepted.
  Future<LibrarySnapshot?> readCommittedSyncSnapshot(
    String id, {
    required bool Function() shouldContinue,
  }) async {
    final read = await readCommittedSyncNote(
      id,
      shouldContinue: shouldContinue,
    );
    if (read == null) return null;
    final attachments = <String, Uint8List>{};
    for (final assetId in read.assets.keys) {
      final bytes = await readSyncAttachment(
        read,
        assetId,
        shouldContinue: shouldContinue,
      );
      if (bytes == null) return null;
      attachments[assetId] = bytes.asUnmodifiableView();
    }
    return _ordered(() async {
      if (!_syncReadCurrent(read, sourceOnly: true) || !shouldContinue()) {
        return null;
      }
      await _validateRead();
      if (!_syncReadCurrent(read, sourceOnly: true) || !shouldContinue()) {
        return null;
      }
      return LibrarySnapshot(
        notebooks: List.unmodifiable([read.notebook]),
        folders: read.folders,
        settings: const {},
        assets: read.assets,
        assetBytes: Map.unmodifiable(attachments),
      );
    });
  }

  // Source-only custody excludes preferences/recent navigation. Application,
  // merge and single-note revision writes keep the full catalog guard by default.
  bool _syncReadCurrent(
    CommittedNoteSyncRead read, {
    bool sourceOnly = false,
  }) =>
      identical(read._owner, this) &&
      !_closed &&
      !_idle.stopping &&
      (sourceOnly
          ? _syncSourceRevision == read._syncSourceRevision
          : _catalogRevision == read.catalogRevision) &&
      _restoreEpoch == read.restoreEpoch &&
      identical(_entries[read.notebook.id], read._entry);

  /// Reads the complete saved model, including cold pages and paper styles.
  /// A concurrent save, restoration or cancellation returns null. Callers that
  /// require current editor edits must first flush that editor's autosave queue.
  Future<CommittedNoteSyncRead?> readCommittedSyncNote(
    String id, {
    required bool Function() shouldContinue,
  }) async {
    if (!shouldContinue()) return null;
    final baseline = await _ordered(() async {
      await _validateSyncRead();
      final entry = _entries[id];
      if (entry == null) throw const FormatException('笔记不存在');
      return (
        entry: entry,
        revision: _catalogRevision,
        sourceRevision: _syncSourceRevision,
        epoch: _restoreEpoch,
      );
    });
    bool current() =>
        !_closed &&
        !_idle.stopping &&
        _syncSourceRevision == baseline.sourceRevision &&
        _restoreEpoch == baseline.epoch &&
        identical(_entries[id], baseline.entry) &&
        shouldContinue();
    if (!current()) return null;
    var note = _notebooks[id];
    if (note == null) {
      final pages = <NotePage>[];
      for (final pageId in baseline.entry.pageIds) {
        if (!current()) return null;
        final target = store;
        final page = target is PageBlockStore
            ? await target.readPageForMaintenance(
                'page/$id/$pageId',
                shouldContinue: current,
              )
            : await _readPage(id, pageId);
        if (!current()) return null;
        if (page == null || page.id != pageId) {
          throw FormatException('已提交页面缺失：$pageId');
        }
        pages.add(page);
      }
      note = Notebook.fromMetadata(baseline.entry.toMetadata(), pages);
    }
    final ancestors = <NoteFolder>[];
    final seen = <String>{};
    var parentId = note.folderId;
    while (parentId != null) {
      if (!seen.add(parentId)) throw const FormatException('文件夹不能形成循环');
      final folder = _folders[parentId];
      if (folder == null) throw const FormatException('笔记文件夹不存在');
      ancestors.add(folder);
      parentId = folder.parentId;
    }
    final assets = <String, AssetRecord>{};
    for (final assetId in notebookAssetIds(note)) {
      final asset = _assets[assetId];
      if (asset == null) throw FormatException('资源记录缺失：$assetId');
      assets[assetId] = asset;
    }
    final read = CommittedNoteSyncRead._(
      notebook: note,
      folders: ancestors.reversed.toList(),
      assets: assets,
      catalogRevision: baseline.revision,
      syncSourceRevision: baseline.sourceRevision,
      restoreEpoch: baseline.epoch,
      owner: this,
      entry: baseline.entry,
    );
    return _ordered(() async {
      if (!current()) return null;
      await _validateSyncRead();
      return current() ? read : null;
    });
  }

  /// Builds an owned projection after strict snapshot validation. Attachment
  /// acquisition checks its checkpoint and length here; fromSnapshot performs
  /// the sole digest validation before any projection can leave this method.
  Future<NoteSyncProjection?> readSyncProjection(
    CommittedNoteSyncRead read, {
    required bool Function() shouldContinue,
  }) async {
    if (!identical(read._owner, this)) {
      throw ArgumentError('同步读取属于另一个笔记库');
    }
    final attachments = <String, Uint8List>{};
    var attachmentBytes = 0;
    for (final id in read.assets.keys) {
      final bytes = await _readSyncAttachment(
        read,
        id,
        shouldContinue: shouldContinue,
        verifyDigest: false,
      );
      if (bytes == null) return null;
      attachments[id] = bytes;
      attachmentBytes += bytes.length;
    }
    bool current() =>
        _syncReadCurrent(read, sourceOnly: true) && shouldContinue();
    if (!current()) return null;
    final snapshot = LibrarySnapshot(
      notebooks: [read.notebook],
      folders: read.folders,
      settings: const {},
      assets: read.assets,
      assetBytes: attachments,
    );
    var points = 0;
    for (final page in read.notebook.pages) {
      for (final object in page.objects) {
        points += object.points.length;
        if (points > 5000) break;
      }
      if (points > 5000) break;
    }
    final NoteSyncProjection projection;
    try {
      // Only the owned snapshot crosses the worker boundary, not this read,
      // repository or its cancellation callback.
      projection = attachmentBytes >= 64 * 1024 || points > 5000
          ? await compute(
              NoteSyncProjection.fromSnapshot,
              snapshot,
              debugLabel: 'notes.sync.project',
            )
          : NoteSyncProjection.fromSnapshot(snapshot);
    } on FormatException catch (error) {
      throw FormatException(
        '笔记“${read.notebook.title}”同步准备失败：${error.message}',
      );
    }
    return _ordered(() async {
      if (!current()) return null;
      await _validateSyncRead();
      return current() ? projection : null;
    });
  }

  /// Acquires only an attachment referenced by this read and verifies its bytes.
  /// A changed checkpoint invalidates the whole read, not just this attachment.
  Future<Uint8List?> readSyncAttachment(
    CommittedNoteSyncRead read,
    String assetId, {
    required bool Function() shouldContinue,
  }) => _readSyncAttachment(
    read,
    assetId,
    shouldContinue: shouldContinue,
    verifyDigest: true,
  );

  // A caller skipping this digest must pass the bytes directly to the strict
  // projection constructor above, never expose them as a verified attachment.
  Future<Uint8List?> _readSyncAttachment(
    CommittedNoteSyncRead read,
    String assetId, {
    required bool Function() shouldContinue,
    required bool verifyDigest,
  }) async {
    if (!identical(read._owner, this)) {
      throw ArgumentError('同步读取属于另一个笔记库');
    }
    final asset = read.assets[assetId];
    if (asset == null) throw ArgumentError('附件不属于本次笔记读取');
    bool current() =>
        _syncReadCurrent(read, sourceOnly: true) && shouldContinue();
    if (!current()) return null;
    final bytes = await store.read('asset/$assetId');
    if (!current()) return null;
    if (bytes == null ||
        bytes.length != asset.size ||
        (verifyDigest && await contentDigest(bytes) != asset.sha256)) {
      throw FormatException('资源缺失或摘要校验失败：${asset.filename}');
    }
    if (!current()) return null;
    return _ordered(() async {
      if (!current()) return null;
      await _validateSyncRead();
      return current() ? bytes : null;
    });
  }
}

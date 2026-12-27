part of 'library_repository.dart';

LibrarySnapshot _restoreIncomingSnapshot(NoteSyncProjection projection) =>
    projection.toSnapshot();

/// An ephemeral checkpoint of the entire space, not a causal version or queue.
class LibrarySyncCatalog {
  LibrarySyncCatalog._(LibraryRepository owner, this.businessEpoch)
    : _owner = owner,
      catalogRevision = owner._catalogRevision,
      syncSourceRevision = owner._syncSourceRevision,
      restoreEpoch = owner._restoreEpoch,
      notebooks = Map.unmodifiable(owner._entries),
      folders = Map.unmodifiable(owner._folders),
      assets = Map.unmodifiable(owner._assets);

  final LibraryRepository _owner;
  final String businessEpoch;
  // Outgoing source custody can survive local preferences. Incoming business
  // commits still require the complete catalog revision captured alongside it.
  final int catalogRevision, syncSourceRevision, restoreEpoch;
  final Map<String, NotebookCatalogEntry> notebooks;
  final Map<String, NoteFolder> folders;
  final Map<String, AssetRecord> assets;
}

class LibrarySyncHeads {
  LibrarySyncHeads._(this.notebooks, this.folders);
  final Map<String, NoteSyncHead> notebooks;
  final Map<String, NoteFolderSyncHead> folders;
}

/// Owned provider facts captured on the repository queue. This is not a lease
/// over later writes or permission to collect retained history.
class LibrarySyncProtectionSnapshot {
  LibrarySyncProtectionSnapshot._(this.heads, Set<String> retainedContentIds)
    : retainedContentIds = Set.unmodifiable(retainedContentIds);

  final LibrarySyncHeads heads;
  final Set<String> retainedContentIds;
}

const _syncSourceGroupingKey = 'sync/source-groups-v1';

/// Business transaction lineage, independent of SDK admission or delivery.
/// A failed admission must not let a later edit split a related local change.
class LibrarySyncGrouping {
  LibrarySyncGrouping._(this._owner, this._bytes, this.groups);
  final LibraryRepository _owner;
  final Uint8List? _bytes;
  final List<List<String>> groups;
}

List<List<String>> _ownSyncGroups(Iterable<Iterable<String>> input) {
  final seen = <String>{};
  final result = <List<String>>[];
  for (final raw in input) {
    final group = raw.toList()..sort();
    if (group.isEmpty) throw const FormatException('源业务关联组不能为空');
    for (final id in group) {
      if (!RegExp(r'^(notebook|folder)/[a-zA-Z0-9_-]{1,128}$').hasMatch(id) ||
          !seen.add(id)) {
        throw const FormatException('源业务关联组包含无效或重复对象');
      }
    }
    result.add(List.unmodifiable(group));
  }
  result.sort((a, b) => a.first.compareTo(b.first));
  return List.unmodifiable(result);
}

class LibrarySyncNoteChange {
  const LibrarySyncNoteChange({
    required this.update,
    required this.localRead,
    required this.applyToLibrary,
  });
  final NoteSyncRevisionUpdate update;
  final CommittedNoteSyncRead? localRead;
  final bool applyToLibrary;
}

class LibrarySyncFolderChange {
  const LibrarySyncFolderChange({
    required this.update,
    required this.applyToLibrary,
  });
  final NoteFolderSyncRevisionUpdate update;
  final bool applyToLibrary;
}

class LibrarySyncTopologyConflict extends StoreConflictException {
  LibrarySyncTopologyConflict(String message, Iterable<String> objects)
    : objectIds = Set.unmodifiable(objects),
      super(message: message);
  final Set<String> objectIds;
}

/// Check the effective graph, including unchanged local objects. A deletion or
/// move must not hide an unseen local child or publish a cross-device cycle.
void validateLibrarySyncTopology({
  required Map<String, NotebookCatalogEntry> notebooks,
  required Map<String, NoteFolder> folders,
}) {
  final trashedAncestor = <String, bool>{};
  for (final start in folders.keys) {
    final path = <String>[];
    final visiting = <String>{};
    String? id = start;
    while (id != null && !trashedAncestor.containsKey(id)) {
      if (!visiting.add(id)) {
        throw LibrarySyncTopologyConflict('文件夹移动会形成循环，保留双方版本', [
          for (final item in path) 'folder/$item',
        ]);
      }
      final folder = folders[id];
      if (folder == null) {
        throw LibrarySyncTopologyConflict('文件夹仍被本地内容引用，保留关联事务', [
          'folder/$id',
          for (final item in path) 'folder/$item',
        ]);
      }
      path.add(id);
      id = folder.parentId;
    }
    var parentTrashed = id != null && trashedAncestor[id]!;
    for (final childId in path.reversed) {
      final folder = folders[childId]!;
      if (parentTrashed && folder.deletedAt == null) {
        final objects = <String>['folder/$childId'];
        var parent = folder.parentId;
        while (parent != null) {
          objects.add('folder/$parent');
          parent = folders[parent]!.parentId;
        }
        throw LibrarySyncTopologyConflict('文件夹中仍有未删除的本地内容，保留关联事务', objects);
      }
      parentTrashed = parentTrashed || folder.deletedAt != null;
      trashedAncestor[childId] = parentTrashed;
    }
  }
  for (final note in notebooks.values) {
    final folderId = note.folderId;
    if (folderId == null) continue;
    if (!folders.containsKey(folderId) ||
        (note.deletedAt == null && trashedAncestor[folderId]!)) {
      final objects = <String>['notebook/${note.id}'];
      String? parent = folderId;
      while (parent != null) {
        objects.add('folder/$parent');
        parent = folders[parent]?.parentId;
      }
      throw LibrarySyncTopologyConflict('笔记仍引用已删除的文件夹，保留关联事务', objects);
    }
  }
}

extension LibrarySyncTransactions on LibraryRepository {
  Future<LibrarySyncCatalog> captureSyncCatalog() => _ordered(() async {
    await _validateRead();
    return LibrarySyncCatalog._(this, await _readSyncEpoch());
  });

  /// Provider facts only. In particular a missing current object with an old
  /// head remains enumerable so its explicit tombstone can be prepared.
  Future<LibrarySyncHeads> readLibrarySyncHeads() => _ordered(() async {
    await _validateRead();
    return _readLibrarySyncHeads(await store.keys());
  });

  Future<LibrarySyncProtectionSnapshot> readLibrarySyncProtectionSnapshot() =>
      _ordered(() async {
        await _validateRead();
        final keys = await store.keys();
        final heads = await _readLibrarySyncHeads(keys);
        final noteBody = RegExp(r'^sync/revisions-v1/([a-f0-9]{64})/body$');
        final folderBody = RegExp(
          r'^sync/folder-revisions-v1/([a-f0-9]{64})/body$',
        );
        final retained = <String>{};
        for (final key in keys) {
          final note = noteBody.firstMatch(key);
          if (note != null) {
            retained.add('note-revision-v1:${note.group(1)}');
            continue;
          }
          final folder = folderBody.firstMatch(key);
          if (folder != null) {
            retained.add('folder-revision-v1:${folder.group(1)}');
          }
        }
        return LibrarySyncProtectionSnapshot._(heads, retained);
      });

  Future<LibrarySyncHeads> _readLibrarySyncHeads(List<String> keys) async {
    final notes = <String, NoteSyncHead>{};
    final folders = <String, NoteFolderSyncHead>{};
    final headKeys = keys
        .where(
          (key) =>
              key.startsWith('sync/heads-v1/') ||
              key.startsWith('sync/folder-heads-v1/'),
        )
        .toList(growable: false);
    final reader = store;
    final batch = reader is BatchKeyValueReader && headKeys.isNotEmpty
        ? await (reader as BatchKeyValueReader).readMany(headKeys)
        : null;
    for (final key in headKeys) {
      final bytes = batch == null ? await reader.read(key) : batch[key];
      if (bytes == null) throw const FormatException('同步当前修订索引缺失');
      final record = decodeJsonMap(bytes);
      if (key.startsWith('sync/heads-v1/')) {
        final head = NoteSyncHead.fromJson(record);
        if (key != await _syncHeadKey(head.noteId) ||
            notes.containsKey(head.noteId)) {
          throw const FormatException('同步当前笔记修订索引损坏');
        }
        notes[head.noteId] = head;
      } else {
        final head = NoteFolderSyncHead.fromJson(record);
        if (key != await _folderSyncHeadKey(head.folderId) ||
            folders.containsKey(head.folderId)) {
          throw const FormatException('同步当前文件夹修订索引损坏');
        }
        folders[head.folderId] = head;
      }
    }
    return LibrarySyncHeads._(
      Map.unmodifiable(notes),
      Map.unmodifiable(folders),
    );
  }

  Future<LibrarySyncGrouping> readLibrarySyncGrouping() => _ordered(() async {
    await _validateRead();
    final bytes = await store.read(_syncSourceGroupingKey);
    if (bytes == null) return LibrarySyncGrouping._(this, null, const []);
    final json = decodeJsonMap(bytes);
    if (json.length != 2 ||
        json['schemaVersion'] != 1 ||
        json['groups'] is! List) {
      throw const FormatException('源业务关联记录损坏');
    }
    final groups = _ownSyncGroups(
      (json['groups'] as List).map((g) => (g as List).cast<String>()),
    );
    return LibrarySyncGrouping._(this, bytes, groups);
  });

  /// Publish the saved source projection and its local heads together. This
  /// does not admit a transport task; the SDK subsequently takes custody.
  Future<void> retainLibrarySyncRevisions({
    required LibrarySyncCatalog checkpoint,
    required Set<String> workingRevisionIds,
    required List<LibrarySyncNoteChange> notebooks,
    required List<LibrarySyncFolderChange> folders,
    required LibrarySyncGrouping grouping,
    required List<List<String>> groups,
  }) {
    final notes = List<LibrarySyncNoteChange>.of(notebooks);
    final directories = List<LibrarySyncFolderChange>.of(folders);
    final ownedGroups = _ownSyncGroups(groups);
    final membership = <String, int>{
      for (var i = 0; i < ownedGroups.length; i++)
        for (final id in ownedGroups[i]) id: i,
    };
    for (final old in grouping.groups) {
      final groupId = membership[old.first];
      if (groupId == null || old.any((id) => membership[id] != groupId)) {
        throw ArgumentError('待发送的业务关联不能因重新准备而拆分');
      }
    }
    if (notes.any((c) => c.applyToLibrary) ||
        directories.any((c) => c.applyToLibrary) ||
        notes.map((c) => c.update.revision.noteId).toSet().length !=
            notes.length ||
        directories.map((c) => c.update.revision.folderId).toSet().length !=
            directories.length) {
      throw ArgumentError('源投影只能保管唯一业务对象');
    }
    return _enqueue(() async {
      await _validateRead();
      final epoch = await _readSyncEpoch();
      if (!_syncCatalogCurrent(checkpoint, sourceOnly: true) ||
          checkpoint.businessEpoch != epoch ||
          !identical(grouping._owner, this) ||
          !listEquals(
            grouping._bytes,
            await store.read(_syncSourceGroupingKey),
          )) {
        throw const StoreConflictException(message: '资料库已变化，需要重新准备源投影');
      }
      final writes = <String, Uint8List>{};
      final groupBytes = encodeJson({
        'schemaVersion': 1,
        'groups': ownedGroups,
      });
      if (!listEquals(groupBytes, grouping._bytes)) {
        writes[_syncSourceGroupingKey] = groupBytes;
      }
      for (final change in notes) {
        final id = change.update.revision.noteId, read = change.localRead;
        if (read != null
            ? !_syncReadCurrent(read, sourceOnly: true) ||
                  read.notebook.id != id
            : _entries.containsKey(id)) {
          throw const StoreConflictException(message: '笔记已变化，需要重新准备源投影');
        }
        writes.addAll(await _syncRevisionWrites(change.update, epoch));
      }
      for (final change in directories) {
        final body = change.update.revision;
        final local = _folders[body.folderId], expected = body.message.folder;
        if (change.update.selectHead &&
            (local == null || expected == null
                ? local != null || expected != null
                : !listEquals(
                    encodeJson(local.toJson()),
                    encodeJson(expected.toJson()),
                  ))) {
          throw const StoreConflictException(message: '文件夹源投影与本地内容不符');
        }
        writes.addAll(await _folderSyncRevisionWrites(change.update, epoch));
      }
      if (writes.isNotEmpty) await _commit(writes);
      _syncRevisionDecodeCache.retainWorkingSet(workingRevisionIds);
    });
  }

  bool _syncCatalogCurrent(
    LibrarySyncCatalog checkpoint, {
    bool sourceOnly = false,
  }) =>
      identical(checkpoint._owner, this) &&
      (sourceOnly
          ? checkpoint.syncSourceRevision == _syncSourceRevision
          : checkpoint.catalogRevision == _catalogRevision) &&
      checkpoint.restoreEpoch == _restoreEpoch;

  /// One Note business commit publishes all selected objects, retained branch
  /// bodies, heads and the complete original SDK proof. An editor barrier must
  /// cover every affected notebook before preparing this checkpoint.
  Future<NoteSyncCommitReceipt> commitLibrarySyncApplication({
    required LibrarySyncCatalog checkpoint,
    required NoteSyncCommitReceipt result,
    required List<LibrarySyncNoteChange> notebooks,
    required List<LibrarySyncFolderChange> folders,
  }) {
    final noteChanges = List<LibrarySyncNoteChange>.of(notebooks);
    final folderChanges = List<LibrarySyncFolderChange>.of(folders);
    if (noteChanges.map((c) => c.update.revision.noteId).toSet().length !=
            noteChanges.length ||
        folderChanges.map((c) => c.update.revision.folderId).toSet().length !=
            folderChanges.length) {
      throw ArgumentError('资料库应用包含重复对象');
    }
    if (noteChanges.any((c) => c.applyToLibrary && !c.update.selectHead) ||
        folderChanges.any((c) => c.applyToLibrary && !c.update.selectHead)) {
      throw ArgumentError('应用的业务内容必须同时成为当前修订');
    }
    return _enqueue(() async {
      await _validateRead();
      final original = await _lookupSyncApplication(result.key);
      if (original != null) return original;
      final epoch = await _readSyncEpoch();
      if (!_syncCatalogCurrent(checkpoint) ||
          checkpoint.businessEpoch != epoch ||
          result.key.businessEpoch != epoch) {
        throw const StoreConflictException(message: '资料库已变化，需要重新准备同步应用');
      }
      final writes = <String, Uint8List>{};
      final pages = <String, NotePage>{};
      final deletes = <String>{};
      final nextEntries = Map<String, NotebookCatalogEntry>.of(_entries);
      final nextFolders = Map<String, NoteFolder>.of(_folders);
      final nextAssets = Map<String, AssetRecord>.of(_assets);
      final nextRecent = Map<String, String>.of(_recent);
      final changedNotes = <String, Notebook?>{};
      var catalogChanged = false;

      for (final change in folderChanges) {
        final revision = change.update.revision;
        writes.addAll(await _folderSyncRevisionWrites(change.update, epoch));
        if (!change.applyToLibrary) continue;
        final incoming = revision.message.folder;
        if (incoming == null) {
          nextFolders.remove(revision.folderId);
        } else {
          nextFolders[revision.folderId] = incoming;
        }
        catalogChanged = true;
      }
      for (final change in noteChanges) {
        final revision = change.update.revision;
        final id = revision.noteId, local = change.localRead;
        if (local != null
            ? !_syncReadCurrent(local) || local.notebook.id != id
            : _entries.containsKey(id)) {
          throw const StoreConflictException(message: '笔记已变化，需要重新准备关联事务');
        }
        writes.addAll(await _syncRevisionWrites(change.update, epoch));
        if (!change.applyToLibrary) continue;
        catalogChanged = true;
        if (revision.deleted) {
          nextEntries.remove(id);
          nextRecent.remove(id);
          deletes.addAll({
            'notebook/$id',
            LibraryRepository._navigationKey(id),
            for (final page in _entries[id]?.pageIds ?? <String>[])
              'page/$id/$page',
          });
          changedNotes[id] = null;
          continue;
        }
        final snapshot = _largeSyncRevisionMessage(revision.message)
            ? await compute(
                _restoreIncomingSnapshot,
                revision.projection!,
                debugLabel: 'notes.sync.restore',
              )
            : revision.projection!.toSnapshot();
        // Ancestor folders inside an immutable notebook body are historical
        // context. Only explicit folder changes above mutate the shared graph.
        final note = snapshot.notebooks.single;
        for (final asset in snapshot.assets.values) {
          final old = nextAssets[asset.id];
          if (old != null &&
              (old.sha256 != asset.sha256 || old.size != asset.size)) {
            throw const StoreConflictException(message: '资源身份已被其他内容占用，保留双方版本');
          }
          nextAssets.putIfAbsent(asset.id, () => asset);
        }
        for (final asset in snapshot.assetBytes.entries) {
          final key = 'asset/${asset.key}';
          if (writes.containsKey(key) &&
              !listEquals(writes[key], asset.value)) {
            throw const StoreConflictException(message: '同批资源内容不一致');
          }
          writes[key] = asset.value;
        }
        final plan = await _noteWrites(note, previous: _notebooks[id]);
        writes.addAll(plan.records);
        pages.addAll(plan.pages);
        final retainedPages = note.pages.map((p) => p.id).toSet();
        deletes.addAll({
          for (final page in _entries[id]?.pageIds ?? <String>[])
            if (!retainedPages.contains(page)) 'page/$id/$page',
        });
        nextEntries[id] = NotebookCatalogEntry(
          _noteMetadata(note),
          note.pages.where((p) => !p.automaticBlank).length,
        );
        changedNotes[id] = note;
      }
      if (catalogChanged) {
        validateLibrarySyncTopology(
          notebooks: nextEntries,
          folders: nextFolders,
        );
        writes['catalog'] = encodeJson(
          _catalog(
            notes: nextEntries,
            folders: nextFolders,
            assets: nextAssets,
            recent: nextRecent,
          ),
        );
      }
      writes[await _syncReceiptKey(result.key)] = encodeJson(result.toJson());
      NoteSyncEditorGuard.forRepository(this).beforePublish(changedNotes.keys);
      await _commit(writes, pages: pages, deletes: deletes);
      if (catalogChanged) {
        _entries
          ..clear()
          ..addAll(nextEntries);
        _folders
          ..clear()
          ..addAll(nextFolders);
        _assets
          ..clear()
          ..addAll(nextAssets);
        _recent = nextRecent;
        for (final entry in changedNotes.entries) {
          _covers.remove(entry.key);
          if (entry.value == null) {
            _notebooks.remove(entry.key);
          } else {
            _notebooks[entry.key] = entry.value!;
          }
        }
      }
      return result;
    });
  }
}

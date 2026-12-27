part of 'library_repository.dart';

const _syncEpochKey = 'sync/business-epoch-v1';

extension LibrarySyncApplication on LibraryRepository {
  Future<String> syncBusinessEpoch() => _ordered(_checkedSyncEpoch);

  // Ordered reads on a pinned generation cannot see another writer's
  // catalog. Keep the full checks at capture and commit, not per object.
  Future<void> _validateSyncRead() async {
    final provider = store;
    if (provider is! PageBlockStore || !provider.hasPinnedGeneration) {
      await _validateRead();
    }
  }

  Future<String> _checkedSyncEpoch() async {
    await _validateSyncRead();
    return _readSyncEpoch();
  }

  Future<String> _readSyncEpoch() async {
    final bytes = await store.read(_syncEpochKey);
    if (bytes != null) {
      final json = decodeJsonMap(bytes);
      if (json['version'] != 1 ||
          json['epoch'] is! String ||
          (json['epoch'] as String).isEmpty) {
        throw const FormatException('同步业务代次损坏');
      }
      return json['epoch'] as String;
    }
    final epoch = newId('sync-epoch');
    await _commit({
      _syncEpochKey: encodeJson({'version': 1, 'epoch': epoch}),
    });
    return epoch;
  }

  Future<String> _syncReceiptAddress(List<String> address) async =>
      'sync/applied-v1/${await contentDigest(encodeJson(address))}';

  Future<String> _syncReceiptKey(NoteSyncCommitKey key) =>
      _syncReceiptAddress(key.lookupAddress);

  /// Restore the sender's known versions from one SDK page. Read only
  /// committed receipt metadata, never replay an apply or open notebook pages.
  Future<List<NoteSyncCommitReceipt>> readSyncSourceReceipts({
    required String applicationId,
    required String spaceId,
    required String replicaId,
    required String epoch,
    required List<(String, String)> batches,
  }) => _ordered(() async {
    await _validateRead();
    final addresses = <String, List<String>>{};
    for (final (source, batch) in batches) {
      final address = NoteSyncCommitKey.address(
        applicationId,
        spaceId,
        replicaId,
        source,
        batch,
      );
      addresses[await _syncReceiptAddress(address)] = address;
    }
    final reader = store;
    final records = reader is BatchKeyValueReader
        ? await (reader as BatchKeyValueReader).readMany(addresses.keys)
        : {for (final key in addresses.keys) key: await reader.read(key)};
    final result = <NoteSyncCommitReceipt>[];
    for (final entry in records.entries) {
      final bytes = entry.value;
      if (bytes == null) continue;
      try {
        final receipt = NoteSyncCommitReceipt.fromJson(decodeJsonMap(bytes));
        if (receipt.key.businessEpoch == epoch &&
            listEquals(receipt.key.lookupAddress, addresses[entry.key])) {
          result.add(receipt);
        }
      } on FormatException {
        // Invalid historical data isn't evidence that this peer has a version.
        // Recovery of the original receipt remains with the normal inbox.
        continue;
      } on TypeError {
        continue;
      }
    }
    return result;
  });

  Future<NoteSyncCommitReceipt?> lookupSyncApplication(
    NoteSyncCommitKey expected,
  ) => _ordered(() async {
    await _validateRead();
    return _lookupSyncApplication(expected);
  });

  Future<NoteSyncCommitReceipt?> _lookupSyncApplication(
    NoteSyncCommitKey expected,
  ) async {
    final bytes = await store.read(await _syncReceiptKey(expected));
    return bytes == null
        ? null
        : NoteSyncCommitReceipt.fromJson(decodeJsonMap(bytes));
  }

  /// Caller holds the live-editor save/apply barrier. The preparation checkpoint
  /// is rechecked inside the repository's single writer before publication.
  /// A conflict may commit only its retained revision records and receipt.
  Future<NoteSyncCommitReceipt> commitSyncApplication({
    required String noteId,
    required NoteSyncCommitReceipt result,
    required int expectedRestoreEpoch,
    required CommittedNoteSyncRead? localRead,
    required Map<String, Uint8List> syncRecords,
    LibrarySnapshot? snapshot,
    bool deleteNote = false,
    NoteSyncRevisionUpdate? revisionUpdate,
  }) {
    if (snapshot != null && deleteNote) throw ArgumentError('同步应用操作重复');
    if (syncRecords.keys.any(
      (key) =>
          !key.startsWith('sync/') ||
          key == _syncEpochKey ||
          key.startsWith('sync/applied-v1/'),
    )) {
      throw ArgumentError('同步修订记录越出保留命名空间');
    }
    final retained = {
      for (final entry in syncRecords.entries)
        entry.key: Uint8List.fromList(entry.value),
    };
    return _enqueue(() async {
      await _validateRead();
      final original = await _lookupSyncApplication(result.key);
      if (original != null) return original;
      if (result.key.businessEpoch != await _readSyncEpoch() ||
          expectedRestoreEpoch != _restoreEpoch) {
        throw const StoreConflictException(message: '资料库代次已改变，需要重新对账');
      }
      if (localRead != null
          ? !_syncReadCurrent(localRead) || localRead.notebook.id != noteId
          : _entries.containsKey(noteId)) {
        throw const StoreConflictException(message: '本地笔记已变化，需要重新准备同步应用');
      }
      retained[await _syncReceiptKey(result.key)] = encodeJson(result.toJson());
      if (revisionUpdate != null) {
        if (revisionUpdate.revision.noteId != noteId) {
          throw ArgumentError('同步修订必须属于应用的笔记');
        }
        final revisionWrites = await _syncRevisionWrites(
          revisionUpdate,
          result.key.businessEpoch,
        );
        if (syncRecords.keys.any(
          (key) =>
              key.startsWith('sync/revisions-v1/') ||
              key.startsWith('sync/heads-v1/'),
        )) {
          throw ArgumentError('同步保管记录必须通过修订接口发布');
        }
        retained.addAll(revisionWrites);
      }
      if (snapshot != null) {
        archiveCodec.validateSnapshot(snapshot);
        if (snapshot.notebooks.length != 1 ||
            snapshot.notebooks.single.id != noteId ||
            snapshot.settings.isNotEmpty ||
            snapshot.recent.isNotEmpty) {
          throw const FormatException('同步应用只接受目标笔记及其资源');
        }
        for (final asset in snapshot.assets.values) {
          final old = _assets[asset.id];
          if (old != null &&
              (old.sha256 != asset.sha256 || old.size != asset.size)) {
            throw const StoreConflictException(message: '资源身份已被其他内容占用，须保留冲突版本');
          }
        }
        final incoming = snapshot.notebooks.single;
        final pages = incoming.pages.map((page) => page.id).toSet();
        final removed = {
          for (final pageId in _entries[noteId]?.pageIds ?? <String>[])
            if (!pages.contains(pageId)) 'page/$noteId/$pageId',
        };
        await _applySnapshot(
          LibrarySnapshot(
            notebooks: [incoming],
            folders: {
              ..._folders,
              for (final f in snapshot.folders) f.id: f,
            }.values.toList(),
            settings: _settings,
            recent: _recent,
            assets: {..._assets, ...snapshot.assets},
            assetBytes: snapshot.assetBytes,
          ),
          additive: true,
          syncRecords: retained,
          syncDeletes: removed,
          beforePublish: () =>
              NoteSyncEditorGuard.forRepository(this).beforePublish([noteId]),
        );
      } else if (deleteNote) {
        final next = <String, Object>{..._entries}..remove(noteId);
        final recent = Map<String, String>.of(_recent)..remove(noteId);
        NoteSyncEditorGuard.forRepository(this).beforePublish([noteId]);
        await _commit(
          {
            ...retained,
            'catalog': encodeJson(_catalog(notes: next, recent: recent)),
          },
          deletes: {
            'notebook/$noteId',
            for (final id in _entries[noteId]?.pageIds ?? <String>[])
              'page/$noteId/$id',
          },
        );
        _notebooks.remove(noteId);
        _entries.remove(noteId);
        _covers.remove(noteId);
        _recent = recent;
      } else {
        await _commit(retained);
      }
      return result;
    });
  }
}

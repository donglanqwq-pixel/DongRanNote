part of 'library_repository.dart';

/// Optional derived data. No worker is part of the authoritative save queue:
/// any foreground operation revokes its generation, without waiting for a page.
class _IdleLibraryWork {
  _IdleLibraryWork(this.repo);
  final LibraryRepository repo;
  PageBlockStore? get blocks =>
      repo.store is PageBlockStore ? repo.store as PageBlockStore : null;
  DerivedCache? get cache => blocks?.derivedCache;
  bool stopping = false;
  Future<bool>? inFlight;
  bool _initialized = false;
  bool _legacyCleanupDone = false;
  List<String>? _legacyKeys;
  static const _legacyCleanupBatchSize = 32;
  int _ticket = 0;
  int _initialThrough = 0;
  int? _reclamationFailedAt;
  final Map<String, int> _tasks = {};
  // Session-local misses belong to a content version, not a scheduling ticket.
  final Map<String, String> _uncacheableVersions = {};

  bool get _reclaimTrash =>
      (blocks?.hasPendingTrashReclamation ?? false) &&
      _reclamationFailedAt != repo._catalogRevision;
  bool get hasWork =>
      !stopping &&
      (!_legacyCleanupDone ||
          (cache != null &&
              (_reclaimTrash || !_initialized || _tasks.isNotEmpty)));

  void _schedule(String key) {
    // Reinsert changed work behind pending pages; each key has one latest ticket.
    _tasks.remove(key);
    _tasks[key] = ++_ticket;
  }

  bool stopInitialPrefetch() {
    // A full-library scan in catalog order can evict the next page it needs
    // on every launch. Keep work requested by later reads or edits.
    if (_tasks.isEmpty || _tasks.values.first > _initialThrough) return false;
    _tasks.removeWhere((_, ticket) => ticket <= _initialThrough);
    return true;
  }

  void invalidatePage(String key) {
    if (stopping || repo._closed || !_initialized) return;
    if (blocks!.pageRootFor(key) == null) return;
    _schedule(key);
    repo._notifyIdleWork();
  }

  void committed(
    Map<String, Uint8List> writes,
    Set<String> deletes,
    Set<String> changedPages,
  ) {
    if (!_initialized) return; // The initial scan sees the committed catalog.
    for (final key in deletes) {
      if (key.startsWith('page/')) _tasks.remove(key);
      if (key.startsWith('notebook/')) {
        _tasks.remove('n/${key.substring(9)}');
        _uncacheableVersions.remove('n/${key.substring(9)}');
      }
    }
    for (final key in changedPages) {
      if (blocks!.pageRootFor(key) != null) _schedule(key);
      final id = key.split('/')[1];
      if (!deletes.contains('notebook/$id')) _schedule('n/$id');
    }
    for (final key in writes.keys) {
      if (key.startsWith('notebook/')) _schedule('n/${key.substring(9)}');
    }
  }

  Future<void> prune() async {
    final target = cache;
    if (target == null) return;
    final retained = <String>{};
    for (final page in blocks!.packablePageKeys) {
      retained
        ..add('p/$page')
        ..add('s/$page')
        ..add('ocr/$page');
    }
    for (final id in repo._entries.keys) {
      retained
        ..add('n/$id')
        ..add('c/$id');
    }
    await target.retainKeys(retained);
  }

  Future<String?> _version(NotebookCatalogEntry note) async {
    final roots = <String>[];
    for (final p in note.pageIds) {
      final root = blocks!.pageRootFor('page/${note.id}/$p');
      if (root == null) return null;
      roots.add(root);
    }
    return contentDigest(encodeJson([1, note.toMetadata(), roots]));
  }

  Future<bool> step(bool Function() stillIdle) {
    if (inFlight case final running?) return running;
    final work = _step(stillIdle).whenComplete(() => inFlight = null);
    return inFlight = work;
  }

  Future<bool> _step(bool Function() stillIdle) async {
    final target = cache;
    if (stopping || repo._closed) return false;
    final revision = repo._catalogRevision, epoch = repo._foregroundEpoch;
    bool active() =>
        !stopping &&
        !repo._closed &&
        repo._foregroundWork == 0 &&
        repo._foregroundEpoch == epoch &&
        repo._catalogRevision == revision &&
        stillIdle();
    if (!active()) return hasWork;
    if (!_legacyCleanupDone) {
      await _removeLegacyRecords(active);
      if (!_legacyCleanupDone || !active()) return hasWork;
    }
    if (target == null) return false;
    if (_reclaimTrash) {
      try {
        final complete = await blocks!.reclaimTrashStep(shouldContinue: active);
        if (complete && active()) await prune();
      } on Exception {
        _reclamationFailedAt = revision;
        repo.recoveryWarning = '逻辑清理已提交，旧数据文件空间回收未完成；可稍后再次运行维护。';
      }
      return hasWork;
    }
    if (!_initialized) {
      await prune();
      if (!active()) return true;
      for (final note in repo._entries.values) {
        for (final p in note.pageIds) {
          _schedule('page/${note.id}/$p');
        }
        _schedule('n/${note.id}');
      }
      _initialThrough = _ticket;
      _initialized = true;
    }
    if (_tasks.isEmpty) return false;
    final key = _tasks.keys.first, ticket = _tasks.values.first;
    try {
      if (key.startsWith('page/')) {
        await blocks!.preparePagePack(key, shouldContinue: active);
      } else {
        final note = repo._entries[key.substring(2)];
        if (note == null) {
          if (_tasks[key] == ticket) _tasks.remove(key);
          return hasWork;
        }
        final version = await _version(note);
        if (version != null &&
            _uncacheableVersions[key] != version &&
            active() &&
            !await target.containsVersion(key, version) &&
            active()) {
          Notebook? model = repo._notebooks[note.id];
          if (model == null) {
            final pages = <NotePage>[];
            for (final id in note.pageIds) {
              if (!active()) return true;
              final page = await blocks!.readPageForMaintenance(
                'page/${note.id}/$id',
                shouldContinue: active,
              );
              if (!active()) return true;
              if (page == null) throw const FormatException('已提交页面缺失');
              pages.add(page);
            }
            model = Notebook.fromMetadata(note.toMetadata(), pages);
          }
          final bytes = await prepareNotebookExportEntry(
            model,
            shouldContinue: active,
            maxBytes: derivedCacheMaxEntryBytes,
          );
          if (active()) {
            if (bytes == null) {
              _uncacheableVersions[key] = version;
            } else {
              await target.put(key, version, bytes);
              _uncacheableVersions.remove(key);
            }
          }
        }
      }
    } on Exception {
      // Best effort, once for this generation. The authoritative read path
      // still reports corruption when the user opens, verifies or exports.
    }
    if (active() && _tasks[key] == ticket) _tasks.remove(key);
    return hasWork;
  }

  // This retired namespace contains only sync custody, heads and receipts.
  // Local snapshots, media and page blocks live under different namespaces.
  // Delete references in bounded commits; never read or copy their payloads.
  Future<void> _removeLegacyRecords(bool Function() active) async {
    try {
      await repo._serialized(() async {
        if (!active()) return;
        final keys = _legacyKeys ??= (await repo.store.keys())
            .where((key) => key.startsWith('sync/'))
            .toList();
        if (!active()) return;
        if (keys.isEmpty) {
          _legacyCleanupDone = true;
          return;
        }
        final count = keys.length.clamp(0, _legacyCleanupBatchSize);
        final batch = keys.take(count).toSet();
        final pages = blocks;
        if (pages == null) {
          await repo._commit({}, deletes: batch);
        } else {
          await pages.removeLegacySyncBatch(batch, last: count == keys.length);
        }
        keys.removeRange(0, count);
        _legacyCleanupDone = keys.isEmpty;
      });
    } catch (_) {
      // Retry on the next open; a cleanup failure cannot block local editing.
      _legacyCleanupDone = true;
      repo.recoveryWarning = '旧同步记录清理未完成，下次打开笔记库时重试。';
    }
  }

  Future<Uint8List> exportBackup({
    Future<Uint8List?> Function(String id)? readAsset,
  }) async {
    final target = cache;
    Future<Uint8List> uncached() async =>
        encodeArchiveAsync(await repo._snapshot(), backup: true);
    if (readAsset == null && (target == null || repo._entries.isEmpty)) {
      return uncached();
    }
    final entries = <String, PreparedNotebookExportEntry>{};
    for (final note in repo._entries.values) {
      if (target == null) break;
      final version = await _version(note);
      if (version == null) continue;
      final key = 'n/${note.id}';
      final bytes = await target.get(key, version);
      if (bytes == null) {
        if (_uncacheableVersions[key] != version) _schedule(key);
        continue;
      }
      try {
        final entry = await parsePreparedNotebookExportEntry(bytes);
        if (entry.id == note.id && entry.folderId == note.folderId) {
          entries[note.id] = entry;
        } else {
          await target.remove(key);
          _schedule(key);
        }
      } on InvalidPreparedNotebookExportEntry {
        await target.remove(key);
        _schedule(key);
      }
    }
    if (entries.isEmpty && readAsset == null) return uncached();
    final ordered = <PreparedNotebookExportEntry>[];
    final needed = settingsAssetIds(repo.settings);
    for (final note in repo._entries.values) {
      var entry = entries[note.id];
      if (entry == null) {
        final model = await repo._loadNotebook(note.id);
        entry = await prepareLiveNotebookExportEntry(model);
      }
      needed.addAll(entry.assetIds);
      ordered.add(entry);
    }
    final assets = <String, AssetRecord>{}, assetBytes = <String, Uint8List>{};
    for (final id in needed) {
      final metadata = repo._assets[id],
          bytes = await (readAsset ?? repo.readAsset)(id);
      if (metadata == null || bytes == null) {
        throw const FormatException('备份引用的资源缺失');
      }
      assets[id] = metadata;
      assetBytes[id] = bytes;
    }
    await repo._validateRead();
    return assemblePreparedBackup(
      notebooks: ordered,
      folders: repo.folders,
      settings: repo.settings,
      assets: assets,
      assetBytes: assetBytes,
      recent: repo.recent,
    );
  }
}

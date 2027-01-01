import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/serial_queue.dart';
import '../core/models.dart';
import '../core/note_names.dart';
import '../platform/storage.dart';
import 'library_models.dart';
import 'derived_cache.dart';
import 'page_block_store.dart';
import 'page_blocks.dart' show PageBlockReadCancelled;
import 'cooperative_page_encoder.dart';
import 'compact_notebook_ink.dart';
import 'page_record_codec.dart';
import 'page_model_store.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';
import 'idle_page_scope.dart';
import 'import_timeline.dart';
import 'library_timeline.dart';
import 'note_snapshots.dart';
import 'notebook_editor_guard.dart';
import 'notebook_opening.dart';
import 'notebook_cover_raster.dart';
import 'safe_archive.dart';
export 'library_models.dart';
export 'key_value_store.dart';
export 'safe_archive.dart';
export 'note_snapshots.dart';
export 'notebook_opening.dart';
export 'notebook_cover_raster.dart';

part 'library_idle_maintenance.dart';
part 'library_exchange_source.dart';
part 'library_exchange_apply.dart';
part 'library_import.dart';

/// Opaque verified input retained only while the user confirms restoration.
class PreparedBackup {
  PreparedBackup._(this._archive);
  final DecodedNoteArchive _archive;
  BackupSummary get summary => _archive.summary;
}

enum LibrarySort { updated, title, created, recent, deleted }

int _compareDeletionTime(DateTime? a, DateTime? b) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  return b.compareTo(a);
}

/// One committed incarnation. Loading the first page or the entire notebook
/// never changes the entry identity used by editors and speculative readers.
class _StoredNote {
  _StoredNote(this.entry, this.revision, {this.loaded, this.cover});

  final NotebookCatalogEntry entry;
  final int revision;
  Notebook? loaded;
  NotePage? cover;
  String? exchangeVersion;
  Map<String, _PageExchange>? pageVersions;

  NotePage? page(int index) =>
      loaded?.pages[index] ?? (index == 0 ? cover : null);

  _StoredNote withMetadata(NotebookCatalogEntry next, int revision) =>
      _StoredNote(
        next,
        revision,
        loaded: loaded == null ? null : next.withLoadedPages(loaded!.pages),
        cover: cover,
      )..pageVersions = pageVersions;
}

/// Serialized durable transactions. All visible state is replaced only after
/// the storage commit succeeds; failures leave the previous library intact.
class LibraryRepository extends ChangeNotifier {
  LibraryRepository._(this.store);
  final KeyValueStore store;
  final SafeArchiveCodec archiveCodec = const SafeArchiveCodec();
  final _notes = <String, _StoredNote>{};
  Iterable<NotebookCatalogEntry> get _entries =>
      _notes.values.map((note) => note.entry);
  List<NotebookCatalogEntry> get catalogEntries => List.unmodifiable(_entries);
  NotebookCatalogEntry? catalogEntry(String id) => _notes[id]?.entry;
  Map<String, NoteFolder> _folders = {};
  Map<String, AssetRecord> _assets = {};
  final _preferences = ValueNotifier<Map<String, dynamic>>(const {});
  Map<String, dynamic> get _settings => _preferences.value;

  /// Committed preferences only; ordinary document saves have no UI settings effect.
  ValueListenable<Map<String, dynamic>> get preferences => _preferences;
  Map<String, String> _recent = {};
  final _operations = SerialQueue();
  String? lastError;
  String? recoveryWarning;
  DateTime? lastSaved;
  int _pendingWrites = 0;
  bool get isSaving => _pendingWrites != 0;
  bool hasRecoveryBackup = false;
  bool _closed = false;
  int _restoreEpoch = 0;
  int _catalogRevision = 0;
  int _exchangeRevision = 0;
  LibraryExchangeInventory? _exchangeInventory;
  Future<LibraryExchangeInventory>? _exchangeScan;
  int _foregroundEpoch = 0, _foregroundWork = 0;
  late final _idle = _IdleLibraryWork(this);
  void _notifyIdleWork() => notifyListeners();
  bool get supportsIdleMaintenance =>
      _idle.cache != null || !_idle._legacyCleanupDone;
  bool get hasIdleWork => !_closed && supportsIdleMaintenance && _idle.hasWork;

  /// Manual cache cleanup must not immediately refill the cache from the
  /// cold-open queue. Reads and subsequent edits can still request new packs.
  void cancelCachePrefetch() {
    _foregroundEpoch++;
    _idle._initialized = true;
    _idle._tasks.clear();
  }

  Future<bool> prepareIdleStep(bool Function() stillIdle) {
    final epoch = _foregroundEpoch;
    return withIdlePagePriority(
      () => _idle.step(stillIdle),
      () =>
          !(_idle.stopping || _closed) &&
          epoch == _foregroundEpoch &&
          stillIdle(),
      stopPrefetch: _idle.stopInitialPrefetch,
    );
  }

  final Map<String, String> _unsavedNotebooks = {};

  /// Changes only after a successful replacement restore. Editors capture this
  /// value on opening and supply it on save so an old controller cannot revive
  /// the replaced library.
  int get restoreEpoch => _restoreEpoch;

  /// Successful catalog publication, including saved note/folder changes.
  int get committedCatalogRevision => _catalogRevision;

  /// Last publication visible to peers. Local preferences and the recent list
  /// still advance the physical catalog revision used by the writer fence.
  int get committedExchangeRevision => _exchangeRevision;

  bool get hasUnsavedChanges => _unsavedNotebooks.isNotEmpty;

  List<Notebook> get notebooks => List.unmodifiable(
    _notes.values.map((record) => record.loaded).whereType<Notebook>(),
  );
  List<NoteFolder> get folders => List.unmodifiable(_folders.values);
  Map<String, AssetRecord> get assets => Map.unmodifiable(_assets);
  Map<String, dynamic> get settings => _settings;
  Map<String, String> get recent => Map.unmodifiable(_recent);
  Notebook? notebook(String id) => _notes[id]?.loaded;
  NoteFolder? folder(String id) => _folders[id];
  AssetRecord? asset(String? id) => _assets[id];
  bool get supportsAutomaticSnapshots => store is NoteSnapshotStore;

  Future<List<NoteSnapshotInfo>> noteSnapshots(String id) => _ordered(() async {
    final target = store;
    if (target is! NoteSnapshotStore) return const <NoteSnapshotInfo>[];
    return (target as NoteSnapshotStore).listNoteSnapshots(id);
  });

  Future<T> _snapshotRead<T>(
    Future<T> Function(NoteSnapshotStore target, bool Function() active) read, {
    bool Function()? shouldContinue,
  }) async {
    if (_closed || _idle.stopping) throw StateError('Repository is closed');
    await flush();
    final epoch = _restoreEpoch, revision = _catalogRevision;
    final target = store;
    if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
    bool active() =>
        !_closed &&
        !_idle.stopping &&
        epoch == _restoreEpoch &&
        revision == _catalogRevision &&
        (shouldContinue?.call() ?? true);
    if (!active()) throw const PageBlockReadCancelled();
    final result = await read(target as NoteSnapshotStore, active);
    if (!active()) throw const PageBlockReadCancelled();
    if (target is StoreReadValidation) {
      await (target as StoreReadValidation).validateRead();
    }
    if (!active()) throw const PageBlockReadCancelled();
    return result;
  }

  Future<NoteSnapshotPreview> noteSnapshotPreview(
    String noteId,
    String snapshotId,
  ) => _snapshotRead(
    (target, active) => target.readNoteSnapshotPreview(noteId, snapshotId),
  );

  Future<NotePage> noteSnapshotPage(
    String noteId,
    String snapshotId,
    String pageId, {
    bool Function()? shouldContinue,
  }) => _snapshotRead(
    (target, active) async => (await target.openNoteSnapshot(
      noteId,
      snapshotId,
    )).readPage(pageId, shouldContinue: active),
    shouldContinue: shouldContinue,
  );

  Future<Uint8List> noteSnapshotAsset(
    String noteId,
    String snapshotId,
    String assetId,
  ) => _snapshotRead(
    (target, active) =>
        target.readNoteSnapshotAsset(noteId, snapshotId, assetId),
  );

  Future<void> undoNoteSnapshotRestore(NoteSnapshotRestoreResult result) =>
      _enqueue(() async {
        if (_notes[result.noteId]?.revision != result.revision) {
          throw StateError('笔记已在恢复后修改，无法撤回此次恢复');
        }
        await _restoreNoteSnapshot(result.noteId, result.previousSnapshotId);
      });

  Future<NoteSnapshotReader> _openSnapshot(String noteId, String snapshotId) {
    final target = store;
    if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
    return (target as NoteSnapshotStore).openNoteSnapshot(noteId, snapshotId);
  }

  Future<Notebook> copyNoteSnapshot(String noteId, String snapshotId) =>
      _enqueue(() async {
        final current = catalogEntry(noteId);
        if (current == null || current.deletedAt != null) {
          throw StateError('笔记不存在');
        }
        final reader = await _openSnapshot(noteId, snapshotId);
        final source = await reader.readNotebook();
        final media = _IncomingMedia(_assets);
        final ids = await media.fromSnapshot(reader);
        return _saveCopy(
          source,
          '${source.title}（快照副本）',
          folderId: current.folderId,
          media: media,
          assetIds: ids,
        );
      });

  Future<NoteSnapshotRestoreResult> recoverNoteSnapshotPages(
    String noteId,
    String snapshotId,
    Set<String> pageIds,
  ) {
    final selected = Set.of(pageIds);
    return _enqueue(
      () => _restoreNoteSnapshot(noteId, snapshotId, selected: selected),
    );
  }

  Future<NoteSnapshotRestoreResult> restoreNoteSnapshot(
    String noteId,
    String snapshotId,
  ) => _enqueue(() => _restoreNoteSnapshot(noteId, snapshotId));

  Future<NoteSnapshotRestoreResult> _restoreNoteSnapshot(
    String noteId,
    String snapshotId, {
    Set<String>? selected,
  }) async {
    markLibraryPhase('snapshot.restore.begin');
    if (_unsavedNotebooks.isNotEmpty) throw StateError('请先保存或导出未保存的编辑，再恢复快照');
    final current = catalogEntry(noteId);
    if (current == null || current.deletedAt != null) {
      throw StateError('请先打开或从回收站恢复此笔记');
    }
    markLibraryPhase('snapshot.read.begin');
    final reader = await _openSnapshot(noteId, snapshotId);
    final media = _IncomingMedia(_assets);
    final Notebook restored;
    if (selected == null) {
      // Protection reads committed roots. Do not load the superseded notebook.
      final historical = await reader.readNotebook();
      final assets = await media.fromSnapshot(reader, preserveIds: true);
      final pages = assets.isEmpty
          ? historical.pages
          : await _restorePages(historical.pages, assets);
      restored = historical.copyWith(
        pages: pages,
        kind: current.kind,
        folderId: current.folderId,
        createdAt: current.createdAt,
        favorite: current.favorite,
        pinned: current.pinned,
        deletedAt: current.deletedAt,
        updatedAt: DateTime.now().toUtc(),
      );
    } else {
      final order = await reader.visiblePageIds();
      if (selected.isEmpty || !order.toSet().containsAll(selected)) {
        throw const FormatException('请选择快照中存在的页面');
      }
      final source = [
        for (final id in order)
          if (selected.contains(id)) await reader.readPage(id),
      ];
      final assets = await media.fromSnapshot(
        reader,
        only: {for (final page in source) ...page.assetIds},
      );
      final note = await _loadNotebook(noteId);
      final pages = await _restorePages(
        source,
        assets,
        kept: note.pages.where((page) => !selected.contains(page.id)),
      );
      restored = note.copyWith(
        pages: _placeRecoveredPages(note.pages, order, pages),
        updatedAt: DateTime.now().toUtc(),
      );
    }
    markLibraryPhase('snapshot.read.done');
    markLibraryPhase('snapshot.commit.begin');
    final protected = await _publishNotes(
      {noteId: restored},
      assets: media.assets,
      records: media.records,
      protectNoteId: noteId,
    );
    markLibraryPhase('snapshot.commit.done');
    return NoteSnapshotRestoreResult(
      noteId: noteId,
      previousSnapshotId: protected!,
      revision: _notes[noteId]!.revision,
      title: restored.title,
    );
  }

  static Future<LibraryRepository> open({KeyValueStore? store}) =>
      _open(store, false);

  static Future<LibraryRepository> openCatalog({KeyValueStore? store}) =>
      _open(store, true);

  static Future<LibraryRepository> _open(
    KeyValueStore? store,
    bool catalogOnly,
  ) async {
    if (catalogOnly) markLibraryPhase('catalog.store.begin');
    final repository = LibraryRepository._(store ?? await openPlatformStore());
    if (catalogOnly) markLibraryPhase('catalog.store.done');
    if (repository.store is StoreRecoveryInfo) {
      repository.recoveryWarning =
          (repository.store as StoreRecoveryInfo).recoveryWarning;
    }
    try {
      if (catalogOnly) markLibraryPhase('catalog.metadata.begin');
      await repository._load(catalogOnly: catalogOnly);
      if (catalogOnly) markLibraryPhase('catalog.metadata.done');
      final target = repository.store;
      if (target is PageBlockStore) {
        target.onPagePackInvalidated = repository._idle.invalidatePage;
      }
      return repository;
    } catch (_) {
      if (catalogOnly) markLibraryPhase('catalog.metadata.failed');
      await repository.store.close();
      repository.dispose();
      rethrow;
    }
  }

  Future<void> _load({required bool catalogOnly}) async {
    final catalogBytes = await store.read('catalog');
    if (catalogBytes == null) return;
    final catalog = decodeJsonMap(catalogBytes);
    if (catalog['version'] != 1) throw const FormatException('本地库版本不受支持，请升级应用');
    final revision = catalog['revision'] ?? 0;
    if (revision is! int || revision < 0 || revision >= 9007199254740991) {
      throw const FormatException('本地库提交版本无效');
    }
    _exchangeRevision = _catalogRevision = revision;
    final folders = (catalog['folders'] as List).map(
      (e) => NoteFolder.fromJson((e as Map).cast<String, dynamic>()),
    );
    _folders.addEntries(folders.map((e) => MapEntry(e.id, e)));
    final ids = (catalog['notebooks'] as List).cast<String>();
    const metadataReadBatchSize = 128;
    for (var start = 0; start < ids.length; start += metadataReadBatchSize) {
      final batchIds = ids.sublist(
        start,
        (start + metadataReadBatchSize).clamp(start, ids.length),
      );
      final target = store;
      final metadata = target is BatchKeyValueReader
          ? await (target as BatchKeyValueReader).readMany(
              batchIds.map((id) => 'notebook/$id'),
            )
          : <String, Uint8List?>{
              for (final id in batchIds)
                'notebook/$id': await target.read('notebook/$id'),
            };
      for (final id in batchIds) {
        final bytes = metadata['notebook/$id'];
        if (bytes == null) throw FormatException('笔记元数据缺失：$id');
        final note = decodeJsonMap(bytes);
        if (note['id'] != id) throw FormatException('笔记标识不匹配：$id');
        final pageIds = (note['pageIds'] as List).cast<String>();
        final scratchpadMode = note['scratchpadMode'] as bool? ?? false;
        var visible = scratchpadMode
            ? pageIds.length
            : note['visiblePageCount'] as int?;
        final pages = <NotePage>[];
        if (!catalogOnly) {
          for (final pageId in pageIds) {
            pages.add(await _readPage(id, pageId));
          }
          visible = scratchpadMode
              ? pages.length
              : pages.where((p) => !p.automaticBlank).length;
        }
        if (visible == null) {
          visible = 0;
          for (final pageId in pageIds) {
            final key = 'page/$id/$pageId';
            final target = store;
            final blank = target is PageVisibilityReader
                ? await (target as PageVisibilityReader).readPageAutomaticBlank(
                    key,
                  )
                : await () async {
                    final bytes = await store.read(key);
                    if (bytes == null) return null;
                    return (await decodePageRecordAsync(
                              bytes,
                            ))['automaticBlank']
                            as bool? ??
                        false;
                  }();
            if (blank == null) throw FormatException('已提交页面缺失：$pageId');
            if (!blank) visible = visible! + 1;
          }
        }
        final entry = NotebookCatalogEntry(note, visible!);
        _notes[id] = _StoredNote(
          entry,
          revision,
          loaded: catalogOnly ? null : entry.withLoadedPages(pages),
        );
      }
    }
    for (final json in catalog['assets'] as List? ?? []) {
      final asset = AssetRecord.fromJson((json as Map).cast<String, dynamic>());
      _assets[asset.id] = asset;
    }
    _preferences.value = immutableSettings(
      (catalog['settings'] as Map? ?? {}).cast<String, dynamic>(),
    );
    // Local opening history is optional; one damaged entry must not prevent
    // loading valid notebooks or carrying the remaining history into a backup.
    final recent = catalog['recent'];
    _recent = {};
    if (recent is Map) {
      for (final entry in recent.entries) {
        final id = entry.key, value = entry.value;
        if (id is! String || value is! String || !_notes.containsKey(id)) {
          continue;
        }
        final time = DateTime.tryParse(value);
        if (time != null) _recent[id] = time.toUtc().toIso8601String();
      }
    }
    final target = store;
    hasRecoveryBackup = target is StoreKeyLookup
        ? await (target as StoreKeyLookup).containsKey('recovery/backup')
        : (await target.keys()).contains('recovery/backup');
    if (target is StoreReadValidation) {
      await (target as StoreReadValidation).validateRead();
    }
  }

  Future<NotePage> _readPage(
    String noteId,
    String pageId, {
    bool verify = false,
  }) async {
    final key = 'page/$noteId/$pageId';
    final target = store;
    final NotePage? page;
    if (verify && target is PageBlockStore) {
      page = await target.readDurablePage(key);
    } else if (!verify && target is PageModelReader) {
      page = await (target as PageModelReader).readPage(key);
    } else {
      final bytes = await target.read(key);
      page = bytes == null
          ? null
          : NotePage.fromJson(await decodePageRecordAsync(bytes));
    }
    if (page == null || page.id != pageId) {
      throw FormatException('已提交页面缺失或标识不匹配：$pageId');
    }
    return page;
  }

  Future<void> _validateRead() async {
    final target = store;
    if (target is StoreReadValidation) {
      await (target as StoreReadValidation).validateRead();
    } else {
      final bytes = await store.read('catalog');
      final revision = bytes == null
          ? 0
          : (decodeJsonMap(bytes)['revision'] ?? 0);
      if (revision != _catalogRevision) throw const StoreConflictException();
    }
  }

  /// Serializes with writes, validates before publishing, and never caches failures.
  Future<Notebook> loadNotebook(String id) => _ordered(() => _loadNotebook(id));

  // Local navigation is not part of catalog/settings or exchange archives.
  static String _navigationKey(String id) => 'navigation/last-page/$id';
  static String _textDraftKey(String id) => 'navigation/text-drafts/$id';

  Future<String?> _readRememberedNotebookPage(
    NotebookCatalogEntry entry,
  ) async {
    try {
      final bytes = await store.read(_navigationKey(entry.id));
      if (bytes == null) return null;
      final pageId = decodeJsonMap(bytes)['pageId'];
      return pageId is String && entry.pageIds.contains(pageId) ? pageId : null;
    } on FormatException {
      // Invalid JSON or a damaged optional navigation blob is disposable.
      markLibraryPhase('opening.navigation.ignored');
    } on TypeError {
      // Valid JSON with a non-object root is invalid navigation as well.
      markLibraryPhase('opening.navigation.ignored');
    }
    return null;
  }

  /// Uncommitted text stays on this installation, outside note revisions.
  Future<Map<String, dynamic>?> readNotebookTextDrafts(String id) =>
      _ordered(() async {
        if (!_notes.containsKey(id)) return null;
        final bytes = await store.read(_textDraftKey(id));
        return bytes == null ? null : decodeJsonMap(bytes);
      });

  Future<void> saveNotebookTextDrafts(
    String id,
    Map<String, dynamic>? drafts, {
    int? expectedRestoreEpoch,
  }) {
    final epoch = expectedRestoreEpoch ?? _restoreEpoch;
    final bytes = drafts == null || drafts.isEmpty ? null : encodeJson(drafts);
    return _ordered(() async {
      if (epoch != _restoreEpoch || !_notes.containsKey(id)) return;
      final key = _textDraftKey(id);
      if (bytes == null) {
        await _commit({}, deletes: {key});
      } else {
        await _commit({key: bytes});
      }
    });
  }

  Future<void> rememberNotebookPage(String id, String pageId) =>
      _ordered(() async {
        final entry = catalogEntry(id);
        if (entry == null || !entry.pageIds.contains(pageId)) return;
        final key = _navigationKey(id);
        if (await _readRememberedNotebookPage(entry) == pageId) {
          await _validateRead();
          return;
        }
        await _commit({
          key: encodeJson({'pageId': pageId}),
        });
      });

  /// Decode only the remembered paper before entering the writable editor.
  Future<NotebookOpening> openNotebookPage(
    String id, {
    String? initialPageId,
  }) => _ordered(() async {
    final entry = catalogEntry(id);
    if (entry == null) throw const FormatException('笔记不存在');
    if (initialPageId != null && !entry.pageIds.contains(initialPageId)) {
      throw ArgumentError('页面不存在');
    }
    final pageId = entry.pageIds.length == 1
        ? entry.pageIds.single
        : initialPageId ??
              await _readRememberedNotebookPage(entry) ??
              entry.pageIds.first;
    var note = notebook(id);
    if (note == null) {
      final cover = cachedNotebookCover(id);
      final page = cover?.id == pageId ? cover! : await _readPage(id, pageId);
      note = entry.withLoadedPages([page]);
      await _validateRead();
    }
    return NotebookOpening(
      entry: entry,
      notebook: note,
      restoreEpoch: _restoreEpoch,
      initialPageId: pageId,
    );
  });

  void _checkOpening(NotebookOpening opening) {
    if (opening.restoreEpoch != _restoreEpoch ||
        !identical(catalogEntry(opening.entry.id), opening.entry)) {
      throw const StoreConflictException(message: '笔记已更改，请先导出当前编辑内容。');
    }
  }

  /// Search already knows the target page. Do not open the editor's last
  /// reading position or retain an extra page per notebook just to search it.
  Future<NotePage?> readCatalogPage(
    NotebookCatalogEntry entry,
    int index, {
    required bool Function() shouldContinue,
  }) => _ordered(() async {
    if (!identical(catalogEntry(entry.id), entry)) return null;
    final page = await _readCancellablePage(entry, index, shouldContinue);
    if (page == null) return null;
    await _validateRead();
    return shouldContinue() ? page : null;
  });

  /// One cancellable page per admission, allowing input between decode batches.
  Future<NotePage?> readOpeningPage(
    NotebookOpening opening,
    String pageId, {
    required bool Function() shouldContinue,
  }) => _ordered(() async {
    _checkOpening(opening);
    final index = opening.indexOf(pageId);
    if (index < 0) throw ArgumentError('页面不存在');
    final page = await _readCancellablePage(
      opening.entry,
      index,
      shouldContinue,
    );
    if (page == null) return null;
    await _validateRead();
    _checkOpening(opening);
    return shouldContinue() ? page : null;
  });

  Future<NotePage?> _readCancellablePage(
    NotebookCatalogEntry entry,
    int index,
    bool Function() shouldContinue,
  ) async {
    if (!shouldContinue()) return null;
    final pageId = entry.pageIds[index];
    final cached = _notes[entry.id]?.page(index);
    final target = store;
    final page =
        cached ??
        (target is PageBlockStore
            ? await target.readPageForMaintenance(
                'page/${entry.id}/$pageId',
                shouldContinue: shouldContinue,
              )
            : await _readPage(entry.id, pageId));
    if (!shouldContinue()) return null;
    if (page == null || page.id != pageId) {
      throw FormatException('已提交页面缺失：$pageId');
    }
    return page;
  }

  /// The complete baseline alone enters the repository cache, never a slice.
  Future<Notebook> finishNotebookOpening(
    NotebookOpening opening,
    Map<String, NotePage> pages,
  ) => _ordered(() async {
    _checkOpening(opening);
    final ordered = <NotePage>[];
    for (final id in opening.entry.pageIds) {
      final page = pages[id];
      if (page == null || page.id != id) {
        throw FormatException('页面尚未加载或标识不匹配：$id');
      }
      ordered.add(page);
    }
    final note = opening.entry.withLoadedPages(ordered);
    await _validateRead();
    _notes[note.id]!.loaded = note;
    return note;
  });

  Future<Notebook> _loadNotebook(String id) async {
    final record = _notes[id];
    if (record == null) throw const FormatException('笔记不存在');
    if (record.loaded case final note?) return note;
    final note = await _readNotebook(record);
    await _validateRead();
    return record.loaded = note;
  }

  Future<Notebook> _readNotebook(_StoredNote record) async {
    final entry = record.entry;
    final pages = <NotePage>[];
    for (final (index, id) in entry.pageIds.indexed) {
      pages.add(record.page(index) ?? await _readPage(entry.id, id));
    }
    return entry.withLoadedPages(pages);
  }

  // Searches, drag prefetch and idle exports borrow cold pages. They may be
  // cancelled between reads and never populate the editor cache.
  Future<Notebook?> _borrowNotebook(
    NotebookCatalogEntry entry,
    bool Function() active,
  ) async {
    if (notebook(entry.id) case final note?) return note;
    final pages = <NotePage>[];
    for (var index = 0; index < entry.pageIds.length; index++) {
      final page = await _readCancellablePage(entry, index, active);
      if (page == null) return null;
      pages.add(page);
    }
    return entry.withLoadedPages(pages);
  }

  NotePage? cachedNotebookCover(String id) => _notes[id]?.page(0);

  /// Available from the cold catalog, without decoding even one page block.
  String? notebookCoverVersion(String id) {
    final pageId = catalogEntry(id)?.pageIds.first;
    if (pageId == null) return null;
    final root = _idle.blocks?.pageRootFor('page/$id/$pageId');
    return root == null ? null : 'cover-png-v1/$root';
  }

  Future<NotebookCoverRaster?> loadNotebookCoverRaster(
    String id,
    String version,
  ) async {
    final epoch = _restoreEpoch;
    final bytes = await _idle.cache?.get('c/$id', version);
    if (bytes == null ||
        epoch != _restoreEpoch ||
        version != notebookCoverVersion(id)) {
      return null;
    }
    final cover = NotebookCoverRaster.decode(bytes);
    if (cover == null ||
        cover.assetDigests.entries.any(
          (entry) => _assets[entry.key]?.sha256 != entry.value,
        )) {
      return null;
    }
    return cover;
  }

  Future<void> storeNotebookCoverRaster(
    String id,
    String version,
    int epoch,
    NotePage page,
    Uint8List png,
  ) async {
    final cache = _idle.cache;
    if (cache == null ||
        _closed ||
        epoch != _restoreEpoch ||
        version != notebookCoverVersion(id) ||
        page.id != catalogEntry(id)?.pageIds.first) {
      return;
    }
    final digests = <String, String>{};
    for (final id in page.assetIds) {
      final digest = _assets[id]?.sha256;
      if (digest == null) return;
      digests[id] = digest;
    }
    await cache.put(
      'c/$id',
      version,
      NotebookCoverRaster(page.width / page.height, png, digests).encode(),
    );
  }

  Future<NotePage?> loadNotebookCover(String id) => _ordered(() async {
    final cover = cachedNotebookCover(id);
    if (cover != null) return cover;
    final entry = catalogEntry(id);
    if (entry == null) return null;
    final page = await _readPage(id, entry.pageIds.first);
    await _validateRead();
    _notes[id]!.cover = page;
    return page;
  });

  /// Keep reads and writes on the same generation without making a thumbnail
  /// read announce a save or clear a previous save error.
  Future<T> _ordered<T>(Future<T> Function() task) {
    _foregroundEpoch++;
    _foregroundWork++;
    return _serialized(task).whenComplete(() => _foregroundWork--);
  }

  Future<T> _serialized<T>(Future<T> Function() task) => _operations.run(() {
    if (_closed) throw StateError('Repository is closed');
    return task();
  });

  // Track queued writes for window close. The library and its observers
  // only need a notification when a committed directory becomes visible.
  Future<T> _enqueue<T>(Future<T> Function() task) {
    _pendingWrites++;
    return _ordered(() async {
      final before = _catalogRevision;
      try {
        final result = await task();
        lastError = null;
        lastSaved = DateTime.now().toUtc();
        return result;
      } on NotebookEditorBusyException {
        rethrow;
      } catch (error) {
        lastError = error.toString();
        rethrow;
      } finally {
        if (before != _catalogRevision) notifyListeners();
      }
    }).whenComplete(() => _pendingWrites--);
  }

  /// Separate local test data: excluded from notebook archives and retained
  /// through import, merge, replacement and recovery restores.
  static const eraseTestStoreKey = 'diagnostics/erase-table-v1';
  Future<Uint8List?> readEraseTestBook() =>
      _ordered(() => store.read(eraseTestStoreKey));

  Future<void> saveEraseTestBook(Uint8List bytes) {
    // Snapshot before queueing so callers cannot mutate an in-flight save.
    final snapshot = Uint8List.fromList(bytes);
    return _enqueue(() => _commit({eraseTestStoreKey: snapshot}));
  }

  Future<void> flush() => _operations.settled;

  /// A failed editor save remains a close blocker until that same notebook is
  /// successfully saved again. Successful settings/export operations cannot
  /// make an unsaved document look durable merely by clearing [lastError].
  /// A window can wait for just its own notebook. App exit and library-wide
  /// operations still require every notebook to be durable.
  Future<void> flushOrThrow({String? notebookId}) async {
    // The editor has awaited its own autosave. With no queued writes a
    // thumbnail or diagnostic read cannot affect the durability check.
    if (notebookId == null || isSaving) await flush();
    final failure = notebookId == null
        ? _unsavedNotebooks.values.firstOrNull
        : _unsavedNotebooks[notebookId];
    if (failure != null) throw StateError('仍有未保存的笔记：$failure');
  }

  Future<String?> _commit(
    Map<String, Uint8List> writes, {
    Map<String, dynamic>? catalog,
    Set<String> deletes = const {},
    Map<String, NotePage> pages = const {},
    String? protectNoteId,
    bool scheduleTrashReclamation = false,
    bool localOnly = false,
  }) async {
    final target = store;
    String? protected;
    if (deletes.any((k) => k.startsWith('page/')) &&
        !deletes.contains('exchange/v1/replica') &&
        await store.read('exchange/v1/replica') != null) {
      final removed = await _removedPages();
      removed.addAll(deletes.where((k) => k.startsWith('page/')));
      // Emptying the local trash must not send a page-only deletion for a
      // notebook whose manifest no longer exists here.
      if (deletes.any((key) => key.startsWith('notebook/'))) {
        removed.removeWhere(
          (key) => deletes.contains('notebook/${key.split('/')[1]}'),
        );
      }
      writes = {
        ...writes,
        'exchange/v1/removed-pages': encodeJson(removed.toList()),
      };
    }
    if (target is PageBlockStore) {
      protected = await target.commitLibrary(
        pages,
        writes,
        deletes,
        catalog: catalog,
        protectNoteId: protectNoteId,
        scheduleTrashReclamation: scheduleTrashReclamation,
      );
    } else {
      if (catalog != null) writes = {...writes, 'catalog': encodeJson(catalog)};
      if (protectNoteId != null) {
        if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
        protected = await (target as NoteSnapshotStore).commitNoteRestore(
          protectNoteId,
          pages,
          records: writes,
          deletes: deletes,
        );
      } else if (target is PageModelStore) {
        await target.commitPages(pages, records: writes, deletes: deletes);
      } else {
        if (pages.isNotEmpty) {
          throw StateError('Typed page store capability missing');
        }
        await target.commit(writes, deletes: deletes);
      }
    }
    if (catalog != null) {
      _catalogRevision++;
      if (!localOnly) {
        _exchangeRevision = _catalogRevision;
        _exchangeInventory = null;
      }
    }
    if (target is PageBlockStore) {
      _idle.committed(writes, deletes, target.changedPageKeys);
    }
    return protected;
  }

  Map<String, dynamic> _catalog({
    Iterable<String>? noteIds,
    Map<String, NoteFolder>? folders,
    Map<String, AssetRecord>? assets,
    Map<String, dynamic>? settings,
    Map<String, String>? recent,
  }) => {
    'version': 1,
    // Changes even when only an existing page changes. Browser instances can
    // therefore detect stale content edits, not merely directory additions.
    'revision': _catalogRevision + 1,
    'notebooks': (noteIds ?? _notes.keys).toList(),
    'folders': (folders ?? _folders).values.map((e) => e.toJson()).toList(),
    'assets': (assets ?? _assets).values.map((e) => e.toJson()).toList(),
    'settings': settings ?? _settings,
    'recent': recent ?? _recent,
  };

  // Validate the exact metadata to publish before the atomic write. The same
  // directory entry is installed after a successful save, restore or exchange.
  Future<String?> _publishNotes(
    Map<String, Notebook> notes, {
    Map<String, NoteFolder>? folders,
    Map<String, AssetRecord>? assets,
    Map<String, dynamic>? settings,
    Map<String, String>? recent,
    Map<String, Uint8List>? records,
    Uint8List? recoveryBackup,
    String? protectNoteId,
    VoidCallback? beforeCommit,
  }) async {
    // Only a protected whole-library replacement owns the entire key space.
    final replace = recoveryBackup != null;
    final writes = records ?? <String, Uint8List>{};
    final pages = <String, NotePage>{};
    final deletes = <String>{};
    final entries = <String, _StoredNote>{};
    for (final note in notes.values) {
      entries[note.id] = await _stageNote(
        note,
        writes,
        pages,
        deletes,
        replace: replace,
      );
    }
    final catalog = _catalog(
      noteIds: replace
          ? entries.keys
          : _notes.keys.followedBy(
              entries.keys.where((id) => !_notes.containsKey(id)),
            ),
      folders: folders,
      assets: assets,
      settings: settings,
      recent: recent,
    );
    if (replace) {
      writes['recovery/backup'] = recoveryBackup;
      for (final key in await store.keys()) {
        if (key != 'catalog' &&
            key != eraseTestStoreKey &&
            !key.startsWith('sync/') &&
            !writes.containsKey(key) &&
            !pages.containsKey(key)) {
          deletes.add(key);
        }
      }
    }
    beforeCommit?.call();
    final protected = await _commit(
      writes,
      catalog: catalog,
      pages: pages,
      deletes: deletes,
      protectNoteId: protectNoteId,
    );
    if (replace) {
      _notes.clear();
      hasRecoveryBackup = true;
    }
    _notes.addAll(entries);
    if (folders != null) _folders = folders;
    if (assets != null) _assets = assets;
    if (recent != null) _recent = recent;
    if (replace || protectNoteId != null) {
      _restoreEpoch++;
      _unsavedNotebooks.clear();
    }
    if (settings != null) _preferences.value = immutableSettings(settings);
    if (replace || protectNoteId != null) await _idle.prune();
    return protected;
  }

  Future<_StoredNote> _stageNote(
    Notebook note,
    Map<String, Uint8List> writes,
    Map<String, NotePage> pages,
    Set<String> deletes, {
    required bool replace,
  }) async {
    final previous = replace ? null : _notes[note.id];
    final old = <String, NotePage?>{
      if (previous != null)
        for (final (index, id) in previous.entry.pageIds.indexed)
          id: previous.page(index),
    };
    final retained = <String, _PageExchange>{};
    final changed = <NotePage>[];
    final ids = <String>[];
    var visible = 0;
    for (final page in note.pages) {
      ids.add(page.id);
      if (note.scratchpadMode || !page.automaticBlank) visible++;
      if (!identical(old.remove(page.id), page)) {
        changed.add(page);
      } else if (previous?.pageVersions?[page.id] case final version?) {
        retained[page.id] = version;
      }
    }
    final metadata = NotebookCatalogEntry.saved(note, ids, visible);
    final entry = _StoredNote(metadata, _catalogRevision + 1, loaded: note);
    if (retained.isNotEmpty) entry.pageVersions = retained;
    writes['notebook/${note.id}'] = encodeJson(metadata.toMetadata());
    for (final id in old.keys) {
      deletes.add('page/${note.id}/$id');
    }
    if (changed.isEmpty) return entry;
    if (store is PageModelStore) {
      for (final page in changed) {
        pages['page/${note.id}/${page.id}'] = page;
      }
      return entry;
    }
    final pointCount = changed.fold<int>(
      0,
      (count, page) =>
          count +
          page.storedObjects.fold<int>(
            0,
            (n, object) => n + object.points.length,
          ),
    );
    final encoded = kIsWeb
        ? await encodePagesCooperatively(changed)
        : pointCount > 5000
        ? await compute(
            _encodePagesWorker,
            changed,
            debugLabel: 'notes.save.pages',
          )
        : _encodePagesWorker(changed);
    for (final page in encoded.entries) {
      writes['page/${note.id}/${page.key}'] = page.value;
    }
    return entry;
  }

  void _validateDestination(String? id) {
    if (id != null &&
        (_folders[id] == null || _folders[id]!.deletedAt != null)) {
      throw const FormatException('目标文件夹不存在或位于回收站');
    }
  }

  String suggestNotebookTitle() => suggestNoteName(
    _entries.map((note) => note.title),
    start: _notes.length % noteNameIdeas.length,
  );

  Future<Notebook> createNotebook(
    String title, {
    String? folderId,
    PageBackground? background,
    double? width,
    double? height,
  }) async {
    final note = blankNotebook(
      title,
      folderId: folderId,
      background: background,
      width: width,
      height: height,
    );
    await saveNotebook(note);
    return note;
  }

  Notebook blankNotebook(
    String title, {
    String? folderId,
    PageBackground? background,
    double? width,
    double? height,
  }) {
    final savedStyle = _settings['defaultPaperStyle'];
    final style = savedStyle == null
        ? PaperStyle()
        : PaperStyle.fromJson(Map<String, dynamic>.from(savedStyle as Map));
    return Notebook.blank(
      title: title.trim().isEmpty ? suggestNotebookTitle() : title.trim(),
      folderId: folderId,
      background: background ?? style.background,
      width: width ?? style.width,
      height: height ?? style.height,
    );
  }

  Future<Notebook> copyNotebook(String noteId) {
    final epoch = _restoreEpoch;
    return _enqueue(() async {
      if (epoch != _restoreEpoch) throw StateError('资料库已被恢复替换，请刷新后重试');
      final current = catalogEntry(noteId);
      if (current == null || current.deletedAt != null) {
        throw StateError('笔记不存在或位于回收站');
      }
      _validateDestination(current.folderId);
      if (_unsavedNotebooks.containsKey(noteId)) {
        throw StateError('请先保存或导出未保存的编辑，再复制笔记');
      }
      final source = await _loadNotebook(noteId);
      return _saveCopy(
        source,
        '${source.title}（副本）',
        folderId: current.folderId,
      );
    });
  }

  /// Save the current immutable editor page without replacing it with an
  /// older persisted source. Media payloads remain shared immutable originals.
  Future<Notebook> createReusableContent({
    required Notebook source,
    required NotePage page,
    required NotebookKind kind,
    required String title,
    required int expectedRestoreEpoch,
  }) => _enqueue(() async {
    if (expectedRestoreEpoch != _restoreEpoch) {
      throw StateError('资料库已被恢复替换，请重新打开笔记后重试');
    }
    if (kind == NotebookKind.note) {
      throw ArgumentError.value(kind, 'kind', '请选择模板或素材');
    }
    final name = title.trim();
    if (name.isEmpty) throw const FormatException('名称不能为空');
    final selected = source.copyWith(
      pages: [page.copyWith(automaticBlank: false)],
      chapters: const [],
      kind: kind,
    );
    return _saveCopy(selected, name, remapLinks: kind == NotebookKind.template);
  });

  Future<Notebook> _saveCopy(
    Notebook source,
    String title, {
    String? folderId,
    bool remapLinks = true,
    _IncomingMedia? media,
    Map<String, String> assetIds = const {},
  }) async {
    for (final id in notebookAssetIds(source)) {
      if (!(media?.assets ?? _assets).containsKey(assetIds[id] ?? id)) {
        throw FormatException('原始资源缺失，无法保存：$id');
      }
    }
    final target = _CopyTarget(source);
    final cloned = await target.copy(
      source,
      folderId: folderId,
      assetIds: assetIds,
      local: remapLinks ? {source.id: target} : const {},
    );
    final now = DateTime.now().toUtc();
    final copy = cloned.copyWith(
      title: title,
      favorite: false,
      pinned: false,
      deletedAt: null,
      createdAt: now,
      updatedAt: now,
    );
    await _publishNotes(
      {copy.id: copy},
      assets: media?.assets,
      records: media?.records,
    );
    return copy;
  }

  Future<void> saveNotebook(
    Notebook note, {
    int? expectedRestoreEpoch,
    Notebook? expectedPrevious,
  }) {
    final epoch = expectedRestoreEpoch ?? _restoreEpoch;
    return _enqueue(() async {
      if (epoch != _restoreEpoch) throw StateError('资料库已被恢复替换，请重新打开笔记后编辑');
      try {
        if (expectedPrevious != null &&
            !identical(notebook(note.id), expectedPrevious)) {
          throw const StoreConflictException(
            message: '笔记已在保存队列中被修改，本次写入未保存。请先导出当前编辑内容。',
          );
        }
        if (note.pages.isEmpty) throw const FormatException('笔记至少需要一页');
        if (note.folderId != null && !_folders.containsKey(note.folderId)) {
          throw const FormatException('笔记文件夹不存在');
        }
        for (final id in notebookAssetIds(note)) {
          if (!_assets.containsKey(id)) throw FormatException('原始资源尚未保存：$id');
        }
        if (_notes.containsKey(note.id)) await _loadNotebook(note.id);
        await _publishNotes({note.id: note});
        _unsavedNotebooks.remove(note.id);
      } catch (error) {
        // A failed creation never opened an editor; only an existing editable
        // notebook can have unsaved changes that must block window closure.
        if (notebook(note.id) != null) {
          _unsavedNotebooks[note.id] = error.toString();
        }
        rethrow;
      }
    });
  }

  Future<void> _changeNotebookMetadata(
    Iterable<String> ids,
    NotebookCatalogEntry Function(NotebookCatalogEntry current) change,
  ) {
    final epoch = _restoreEpoch;
    final targets = ids.toSet();
    return _enqueue(() async {
      if (epoch != _restoreEpoch) throw StateError('资料库已被恢复替换，请刷新后重试');
      // Read inside the queue: pending edits must survive a batch metadata change.
      final changes = <String, NotebookCatalogEntry>{};
      for (final id in targets) {
        final current = catalogEntry(id);
        if (current == null) throw const FormatException('笔记不存在');
        final changed = change(current);
        if (!identical(current, changed)) changes[id] = changed;
      }
      await _commitLibraryMetadata(notes: changes);
    });
  }

  Future<void> renameNotebook(String id, String title) =>
      _changeNotebookMetadata([id], (current) {
        final name = title.trim();
        if (name.isEmpty) throw const FormatException('笔记名称不能为空');
        if (name == current.title) return current;
        return current.copyWith(title: name, updatedAt: DateTime.now().toUtc());
      });

  Future<void> moveNotebooks(Iterable<String> ids, String? folderId) =>
      _enqueue(() async {
        _validateDestination(folderId);
        final now = DateTime.now().toUtc();
        await _commitLibraryMetadata(
          notes: {
            for (final id in ids)
              if (catalogEntry(id) case final note?
                  when note.folderId != folderId)
                id: note.copyWith(folderId: folderId, updatedAt: now),
          },
        );
      });

  Future<void> markOpened(String id) => _enqueue(() async {
    if (!_notes.containsKey(id)) return;
    final next = Map<String, String>.of(_recent)
      ..[id] = DateTime.now().toUtc().toIso8601String();
    await _commit(const {}, catalog: _catalog(recent: next), localOnly: true);
    _recent = next;
  });

  Future<void> setFavorite(String id, bool value) => setFavorites([id], value);

  Future<void> setFavorites(Iterable<String> ids, bool value) =>
      _changeNotebookMetadata(
        ids,
        (note) =>
            note.favorite == value ? note : note.copyWith(favorite: value),
      );

  Future<void> setPinned(String id, bool value) => _changeNotebookMetadata([
    id,
  ], (note) => note.pinned == value ? note : note.copyWith(pinned: value));

  Future<void> trashNotebooks(Iterable<String> ids) =>
      _changeTrash(ids, trash: true);
  Future<void> restoreNotebooks(Iterable<String> ids) =>
      _changeTrash(ids, trash: false);

  Future<void> _changeTrash(Iterable<String> ids, {required bool trash}) =>
      _enqueue(() async {
        final deletedAt = trash ? _nextDeletionTimestamp() : null;
        final changes = <String, NotebookCatalogEntry>{};
        for (final id in ids) {
          final note = catalogEntry(id);
          if (note == null || (note.deletedAt != null) == trash) continue;
          changes[id] = note.copyWith(
            deletedAt: deletedAt,
            folderId: !trash && _folders[note.folderId]?.deletedAt != null
                ? null
                : note.folderId,
          );
        }
        await _commitLibraryMetadata(notes: changes);
      });

  Future<NoteFolder> createFolder(String name, {String? parentId}) =>
      _enqueue(() async {
        _validateDestination(parentId);
        if (name.trim().isEmpty) throw const FormatException('文件夹名称不能为空');
        final folder = NoteFolder(
          id: newId('folder'),
          name: name.trim(),
          parentId: parentId,
          createdAt: DateTime.now().toUtc(),
        );
        await _commitLibraryMetadata(folders: {folder.id: folder});
        return folder;
      });

  Future<void> renameFolder(String id, String name) => _enqueue(() async {
    final folder = _folders[id];
    final title = name.trim();
    if (folder == null || title.isEmpty) {
      throw const FormatException('文件夹或名称无效');
    }
    if (folder.name == title) return;
    await _commitLibraryMetadata(folders: {id: folder.copyWith(name: title)});
  });

  Set<String> descendantFolderIds(String id) => folderSubtreeIds([id]);

  /// Includes the selected roots. Build the child index once for the entire
  /// selection, even if the catalog lists children before their parents.
  Set<String> folderSubtreeIds(Iterable<String> roots) {
    final result = roots.toSet();
    if (result.isEmpty) return result;
    final children = <String, List<String>>{};
    for (final folder in _folders.values) {
      final parent = folder.parentId;
      if (parent != null) (children[parent] ??= []).add(folder.id);
    }
    final pending = result.toList();
    while (pending.isNotEmpty) {
      for (final id in children[pending.removeLast()] ?? const <String>[]) {
        if (result.add(id)) pending.add(id);
      }
    }
    return result;
  }

  Future<void> moveFolder(String id, String? parentId) => _enqueue(() async {
    _validateDestination(parentId);
    final folder = _folders[id];
    if (folder == null) throw const FormatException('文件夹不存在');
    if (folder.parentId == parentId) return;
    if (descendantFolderIds(id).contains(parentId)) {
      throw const FormatException('不能将文件夹移入自身或子目录');
    }
    await _commitLibraryMetadata(
      folders: {id: folder.copyWith(parentId: parentId)},
    );
  });

  Future<void> trashFolder(String id) => trashLibraryItems(folderIds: [id]);
  Future<void> restoreFolder(String id) => restoreLibraryItems(folderIds: [id]);

  /// Mixed selections move atomically. Selecting an ancestor and a descendant
  /// moves only the ancestor, preserving the selected subtree's hierarchy.
  Future<void> moveLibraryItems({
    Iterable<String> noteIds = const [],
    Iterable<String> folderIds = const [],
    String? targetFolderId,
  }) {
    final selectedNotes = noteIds.toSet(), selectedFolders = folderIds.toSet();
    return _enqueue(() async {
      _validateDestination(targetFolderId);
      _validateLibrarySelection(selectedNotes, selectedFolders);
      final covered = folderSubtreeIds(selectedFolders);
      if (covered.contains(targetFolderId)) {
        throw const FormatException('不能将文件夹移入自身或子目录');
      }
      final roots = selectedFolders.where((id) {
        var parent = _folders[id]!.parentId;
        while (parent != null) {
          if (selectedFolders.contains(parent)) return false;
          parent = _folders[parent]?.parentId;
        }
        return true;
      });
      final nextFolders = <String, NoteFolder>{};
      final nextNotes = <String, NotebookCatalogEntry>{};
      for (final id in roots) {
        if (_folders[id]!.deletedAt != null) {
          throw const FormatException('请先恢复回收站中的文件夹');
        }
        if (_folders[id]!.parentId != targetFolderId) {
          nextFolders[id] = _folders[id]!.copyWith(parentId: targetFolderId);
        }
      }
      final now = DateTime.now().toUtc();
      for (final id in selectedNotes) {
        final note = catalogEntry(id)!;
        if (note.deletedAt != null) throw const FormatException('请先恢复回收站中的笔记');
        if (!covered.contains(note.folderId) &&
            note.folderId != targetFolderId) {
          nextNotes[id] = note.copyWith(
            folderId: targetFolderId,
            updatedAt: now,
          );
        }
      }
      await _commitLibraryMetadata(notes: nextNotes, folders: nextFolders);
    });
  }

  Future<void> trashLibraryItems({
    Iterable<String> noteIds = const [],
    Iterable<String> folderIds = const [],
  }) {
    final selectedNotes = noteIds.toSet(), selectedFolders = folderIds.toSet();
    return _enqueue(() async {
      _validateLibrarySelection(selectedNotes, selectedFolders);
      final covered = folderSubtreeIds(selectedFolders);
      final nextFolders = <String, NoteFolder>{};
      final nextNotes = <String, NotebookCatalogEntry>{};
      final deletedAt = _nextDeletionTimestamp();
      for (final id in covered) {
        final folder = _folders[id]!;
        if (folder.deletedAt == null) {
          nextFolders[id] = folder.copyWith(deletedAt: deletedAt);
        }
      }
      for (final note in _entries) {
        if ((selectedNotes.contains(note.id) ||
                covered.contains(note.folderId)) &&
            note.deletedAt == null) {
          nextNotes[note.id] = note.copyWith(deletedAt: deletedAt);
        }
      }
      await _commitLibraryMetadata(notes: nextNotes, folders: nextFolders);
    });
  }

  /// A restored ancestor brings back only entries removed in that operation.
  /// An explicitly selected older child is independently restored as requested.
  Future<void> restoreLibraryItems({
    Iterable<String> noteIds = const [],
    Iterable<String> folderIds = const [],
  }) {
    final selectedNotes = noteIds.toSet(), selectedFolders = folderIds.toSet();
    return _enqueue(() async {
      _validateLibrarySelection(selectedNotes, selectedFolders);
      final restoringFolders = <String>{};
      final restoringNotes = selectedNotes
          .where((id) => catalogEntry(id)!.deletedAt != null)
          .toSet();
      final byDeletion = <DateTime, List<String>>{};
      for (final id in selectedFolders) {
        final deletedAt = _folders[id]!.deletedAt;
        if (deletedAt != null) (byDeletion[deletedAt] ??= []).add(id);
      }
      for (final group in byDeletion.entries) {
        final descendants = folderSubtreeIds(group.value);
        restoringFolders.addAll(
          _folders.values
              .where(
                (folder) =>
                    descendants.contains(folder.id) &&
                    folder.deletedAt == group.key,
              )
              .map((folder) => folder.id),
        );
        restoringNotes.addAll(
          _entries
              .where(
                (note) =>
                    descendants.contains(note.folderId) &&
                    note.deletedAt == group.key,
              )
              .map((note) => note.id),
        );
      }
      if (restoringFolders.isEmpty && restoringNotes.isEmpty) return;
      final nextFolders = <String, NoteFolder>{};
      final nextNotes = <String, NotebookCatalogEntry>{};
      for (final id in restoringFolders) {
        final folder = _folders[id]!;
        final parentDeleted = _folders[folder.parentId]?.deletedAt != null;
        nextFolders[id] = folder.copyWith(
          deletedAt: null,
          parentId: parentDeleted && !restoringFolders.contains(folder.parentId)
              ? null
              : folder.parentId,
        );
      }
      for (final id in restoringNotes) {
        final note = catalogEntry(id)!;
        nextNotes[id] = note.copyWith(
          deletedAt: null,
          folderId:
              _folders[note.folderId]?.deletedAt != null &&
                  !restoringFolders.contains(note.folderId)
              ? null
              : note.folderId,
        );
      }
      await _commitLibraryMetadata(notes: nextNotes, folders: nextFolders);
    });
  }

  void _validateLibrarySelection(Set<String> notes, Set<String> folders) {
    if (notes.any((id) => !_notes.containsKey(id)) ||
        folders.any((id) => !_folders.containsKey(id))) {
      throw const FormatException('选中的笔记或文件夹不存在，请刷新列表');
    }
  }

  DateTime _nextDeletionTimestamp() {
    var result = DateTime.now().toUtc();
    // Millisecond clocks (especially Web) can otherwise give two independent
    // deletion operations the same restoration group.
    for (final value in [
      ..._folders.values.map((f) => f.deletedAt),
      ..._entries.map((n) => n.deletedAt),
    ]) {
      if (value != null && !result.isAfter(value)) {
        result = value.add(const Duration(microseconds: 1));
      }
    }
    return result;
  }

  /// Directory edits never change the notebook inventory or page contents.
  /// Keep the delta private until the catalog and affected records commit.
  Future<void> _commitLibraryMetadata({
    Map<String, NotebookCatalogEntry> notes = const {},
    Map<String, NoteFolder> folders = const {},
  }) async {
    if (notes.isEmpty && folders.isEmpty) return;
    await _commit(
      {
        for (final note in notes.values)
          'notebook/${note.id}': encodeJson(note.toMetadata()),
      },
      catalog: _catalog(
        folders: folders.isEmpty ? null : {..._folders, ...folders},
      ),
    );
    _folders.addAll(folders);
    for (final note in notes.values) {
      _notes[note.id] = _notes[note.id]!.withMetadata(note, _catalogRevision);
    }
  }

  bool get hasTrash =>
      _entries.any((note) => note.deletedAt != null) ||
      _folders.values.any((folder) => folder.deletedAt != null);

  /// The UI must confirm this explicitly; normal delete calls only enter trash.
  Future<void> emptyTrash() => _enqueue(
    () => _purgeTrash(
      _entries
          .where((note) => note.deletedAt != null)
          .map((note) => note.id)
          .toSet(),
      _folders.values
          .where((folder) => folder.deletedAt != null)
          .map((folder) => folder.id)
          .toSet(),
    ),
  );

  /// Permanently removes only the selected trash entries and trashed contents
  /// of selected folders. Active or stale selections cannot trigger deletion.
  Future<void> purgeTrashedItems({
    Iterable<String> noteIds = const [],
    Iterable<String> folderIds = const [],
  }) {
    final notes = noteIds.toSet();
    final folders = folderIds.toSet();
    return _enqueue(() async {
      if (notes.any((id) => catalogEntry(id)?.deletedAt == null) ||
          folders.any((id) => _folders[id]?.deletedAt == null)) {
        throw const FormatException('选中的项目已不在回收站，请重新选择');
      }
      final descendants = folderSubtreeIds(folders);
      folders.addAll(
        descendants.where((id) => _folders[id]?.deletedAt != null),
      );
      notes.addAll(
        _entries
            .where(
              (note) =>
                  note.deletedAt != null && folders.contains(note.folderId),
            )
            .map((note) => note.id),
      );
      await _purgeTrash(notes, folders);
    });
  }

  Future<void> _purgeTrash(Set<String> noteIds, Set<String> folderIds) async {
    if (noteIds.isEmpty && folderIds.isEmpty) return;
    if (_entries.any(
          (note) =>
              folderIds.contains(note.folderId) && !noteIds.contains(note.id),
        ) ||
        _folders.values.any(
          (folder) =>
              folderIds.contains(folder.parentId) &&
              !folderIds.contains(folder.id),
        )) {
      throw const FormatException('文件夹仍有未移入回收站的内容，无法永久删除');
    }
    final retained = _notes.keys.where((id) => !noteIds.contains(id));
    final nextFolders = Map<String, NoteFolder>.of(_folders)
      ..removeWhere((id, _) => folderIds.contains(id));
    final unusedAssets = await _unsharedTrashAssets(noteIds, retained);
    final deletes = <String>{
      for (final id in noteIds) ...[
        'notebook/$id',
        _navigationKey(id),
        _textDraftKey(id),
        for (final page in catalogEntry(id)!.pageIds) 'page/$id/$page',
      ],
      for (final id in unusedAssets) 'asset/$id',
    };
    final nextAssets = Map<String, AssetRecord>.of(_assets)
      ..removeWhere((id, _) => unusedAssets.contains(id));
    final nextRecent = Map<String, String>.of(_recent)
      ..removeWhere((id, _) => noteIds.contains(id));
    final defer = _idle.blocks?.supportsIdleTrashReclamation ?? false;
    await _commit(
      const {},
      catalog: _catalog(
        noteIds: retained,
        folders: nextFolders,
        assets: nextAssets,
        recent: nextRecent,
      ),
      deletes: deletes,
      scheduleTrashReclamation: defer,
    );
    for (final id in noteIds) {
      _notes.remove(id);
      _unsavedNotebooks.remove(id);
    }
    _folders = nextFolders;
    _assets = nextAssets;
    _recent = nextRecent;
    if (!defer) {
      await _idle.prune();
      await _compactStore();
    }
  }

  // Reclamation only needs asset references. Never open a whole notebook or
  // pin its decoded ink in either the repository or the page store.
  Future<void> _visitAssets(
    Iterable<String> notes,
    void Function(Iterable<String>) visit, {
    bool Function()? done,
  }) async {
    for (final id in notes) {
      final entry = catalogEntry(id)!;
      for (var index = 0; index < entry.pageIds.length; index++) {
        if (done?.call() == true) return;
        final page = await _readCancellablePage(entry, index, () => true);
        if (page == null) throw const StoreConflictException();
        visit(page.assetIds);
      }
    }
  }

  Future<Set<String>> _unsharedTrashAssets(
    Set<String> discarded,
    Iterable<String> retained,
  ) async {
    final protected = settingsAssetIds(_settings);
    final candidates = <String>{};
    if (_assets.keys.every(protected.contains)) return candidates;
    await _visitAssets(discarded, candidates.addAll);
    candidates
      ..removeAll(protected)
      ..retainAll(_assets.keys);
    await _visitAssets(
      retained,
      candidates.removeAll,
      done: () => candidates.isEmpty,
    );
    await _validateRead();
    return candidates;
  }

  /// Run after flushing and closing editors, or retain every resource reachable
  /// from their unsaved state and undo history. Backups in recovery/backup carry
  /// independent bytes and therefore remain fully restorable after cleanup.
  Future<int> collectUnusedAssets({
    Iterable<String> retainedAssetIds = const [],
  }) {
    final protected = retainedAssetIds.toSet();
    return _enqueue(() async {
      final removed = _assets.keys.toSet()
        ..removeAll(settingsAssetIds(_settings))
        ..removeAll(protected);
      await _visitAssets(
        _notes.keys,
        removed.removeAll,
        done: () => removed.isEmpty,
      );
      await _validateRead();
      if (removed.isNotEmpty) {
        final next = Map<String, AssetRecord>.of(_assets)
          ..removeWhere((id, _) => removed.contains(id));
        await _commit(
          const {},
          catalog: _catalog(assets: next),
          deletes: removed.map((id) => 'asset/$id').toSet(),
        );
        _assets = next;
      }
      await _compactStore();
      return removed.length;
    });
  }

  Future<void> _compactStore() async {
    if (store is StoreMaintenance) {
      try {
        await (store as StoreMaintenance).compact();
      } catch (_) {
        recoveryWarning = '逻辑清理已提交，旧数据文件空间回收未完成；可稍后再次运行维护。';
      }
    }
  }

  Future<void> saveSettings(Map<String, dynamic> settings) async {
    final updates = immutableSettings(settings);
    await _enqueue(() => _writeSettings(updates));
  }

  // Merge inside the repository queue. A pen panel write ahead of this one
  // may have changed the width or colour since the toggle was pressed.
  Future<void> saveBrushResponse(Map<String, dynamic> patch) async {
    final updates = immutableSettings(patch);
    await _enqueue(
      () => _writeSettings({
        'currentBrush': {...?_settings['currentBrush'] as Map?, ...updates},
      }),
    );
  }

  Future<void> _writeSettings(Map<String, dynamic> updates) async {
    final next = immutableSettings({..._settings, ...updates});
    if (settingsAssetIds(next).any((id) => !_assets.containsKey(id))) {
      throw const FormatException('笔记库背景资源不存在');
    }
    if (_samePreferenceValue(_settings, next)) return;
    await _commit(const {}, catalog: _catalog(settings: next), localOnly: true);
    _preferences.value = next;
  }

  static bool _samePreferenceValue(Object? current, Object? next) {
    if (current is Map && next is Map) {
      return current.length == next.length &&
          current.keys.every(
            (key) =>
                next.containsKey(key) &&
                _samePreferenceValue(current[key], next[key]),
          );
    }
    if (current is List && next is List) {
      if (current.length != next.length) return false;
      for (var i = 0; i < current.length; i++) {
        if (!_samePreferenceValue(current[i], next[i])) return false;
      }
      return true;
    }
    return current == next;
  }

  /// Publish the wallpaper reference and original bytes in one durable commit.
  /// Replaced images remain collectible, just like other unused resources.
  Future<void> setLibraryBackground(
    Uint8List? bytes, {
    String filename = 'background',
    String mimeType = 'application/octet-stream',
    int? expectedRestoreEpoch,
    bool useBundledDefault = false,
  }) => _setBackground(
    libraryBackgroundSettingKey,
    bytes,
    filename: filename,
    mimeType: mimeType,
    expectedRestoreEpoch: expectedRestoreEpoch,
    useBundledDefault: useBundledDefault,
  );

  Future<void> setEditorWindowBackground(
    Uint8List? bytes, {
    String filename = 'background',
    String mimeType = 'application/octet-stream',
    int? expectedRestoreEpoch,
  }) => _setBackground(
    editorWindowBackgroundSettingKey,
    bytes,
    filename: filename,
    mimeType: mimeType,
    expectedRestoreEpoch: expectedRestoreEpoch,
  );

  Future<void> _setBackground(
    String settingKey,
    Uint8List? bytes, {
    String filename = 'background',
    String mimeType = 'application/octet-stream',
    int? expectedRestoreEpoch,
    bool useBundledDefault = false,
  }) {
    if (useBundledDefault && bytes != null) {
      throw ArgumentError('Cannot set a custom image and restore the default');
    }
    final epoch = expectedRestoreEpoch ?? _restoreEpoch;
    final captured = bytes == null ? null : Uint8List.fromList(bytes);
    return _enqueue(() async {
      if (epoch != _restoreEpoch) {
        throw StateError('资料库已被恢复替换，请重新选择背景');
      }
      final assets = Map<String, AssetRecord>.of(_assets);
      final writes = <String, Uint8List>{};
      String? id;
      if (captured != null) {
        if (captured.isEmpty || captured.length > 16 * 1024 * 1024) {
          throw const FormatException('背景图片须小于 16 MiB');
        }
        final digest = await contentDigest(captured);
        final existing = assets.values
            .where((asset) => asset.sha256 == digest)
            .firstOrNull;
        id = existing?.id ?? digest;
        if (existing == null) {
          assets[id] = AssetRecord(
            id: id,
            filename: filename,
            mimeType: mimeType,
            size: captured.length,
            sha256: digest,
          );
          writes['asset/$id'] = captured;
        }
      }
      final updated = {..._settings};
      if (useBundledDefault) {
        updated.remove(settingKey);
      } else {
        updated[settingKey] = id;
      }
      final settings = immutableSettings(updated);
      await _commit(
        writes,
        catalog: _catalog(assets: assets, settings: settings),
        localOnly: true,
      );
      _assets = assets;
      _preferences.value = settings;
    });
  }

  Future<AssetRecord> putAsset(
    Uint8List bytes, {
    required String filename,
    String mimeType = 'application/octet-stream',
  }) => _enqueue(() async {
    if (bytes.isEmpty || bytes.length > archiveCodec.limits.maxEntryBytes) {
      throw const FormatException('资源为空或超过 96 MiB 大小限制');
    }
    final hash = await contentDigest(bytes);
    for (final asset in _assets.values) {
      if (asset.sha256 == hash) return asset;
    }
    final asset = AssetRecord(
      id: hash,
      filename: filename,
      mimeType: mimeType,
      size: bytes.length,
      sha256: hash,
    );
    final next = Map<String, AssetRecord>.of(_assets)..[asset.id] = asset;
    await _commit({
      'asset/${asset.id}': bytes,
    }, catalog: _catalog(assets: next));
    _assets = next;
    return asset;
  });

  Future<Uint8List?> readAsset(String id) async {
    final asset = _assets[id];
    if (asset == null) return null;
    final target = store;
    if (target is PageBlockStore) return target.readAsset(asset);
    final bytes = await store.read('asset/$id');
    if (bytes == null ||
        bytes.length != asset.size ||
        await contentDigest(bytes) != asset.sha256) {
      throw FormatException('资源缺失或摘要校验失败：${asset.filename}');
    }
    return bytes;
  }

  List<Notebook> queryNotebooks({
    NotebookKind? kind = NotebookKind.note,
    String? folderId,
    String query = '',
    bool recursive = false,
    bool favoritesOnly = false,
    bool trash = false,
    bool allFolders = false,
    LibrarySort sort = LibrarySort.updated,
  }) => [
    for (final entry in queryCatalog(
      kind: kind,
      folderId: folderId,
      query: query,
      recursive: recursive,
      favoritesOnly: favoritesOnly,
      trash: trash,
      allFolders: allFolders,
      sort: sort,
    ))
      ?notebook(entry.id),
  ];

  List<NotebookCatalogEntry> queryCatalog({
    NotebookKind? kind = NotebookKind.note,
    String? folderId,
    String query = '',
    bool recursive = false,
    bool favoritesOnly = false,
    bool trash = false,
    bool allFolders = false,
    LibrarySort sort = LibrarySort.updated,
  }) {
    final search = query.trim().toLowerCase();
    final permitted = folderId != null && recursive
        ? descendantFolderIds(folderId)
        : {folderId};
    // Title keys live only for this title-sorted query. Other sort modes keep
    // their existing no-search path free of per-entry normalization/storage.
    final titles = sort == LibrarySort.title
        ? Map<NotebookCatalogEntry, String>.identity()
        : null;
    final result = _entries.where((n) {
      if ((n.deletedAt != null) != trash ||
          (!trash && kind != null && n.kind != kind) ||
          (!allFolders && !permitted.contains(n.folderId)) ||
          (favoritesOnly && !n.favorite)) {
        return false;
      }
      if (titles == null && search.isEmpty) return true;
      final title = n.title.toLowerCase();
      if (search.isNotEmpty && !title.contains(search)) return false;
      titles?[n] = title;
      return true;
    }).toList();
    result.sort((a, b) {
      if (sort != LibrarySort.deleted && a.pinned != b.pinned) {
        return a.pinned ? -1 : 1;
      }
      final order = switch (sort) {
        LibrarySort.title => titles![a]!.compareTo(titles[b]!),
        LibrarySort.created => b.createdAt.compareTo(a.createdAt),
        LibrarySort.updated => b.updatedAt.compareTo(a.updatedAt),
        LibrarySort.recent => (_recent[b.id] ?? '').compareTo(
          _recent[a.id] ?? '',
        ),
        LibrarySort.deleted => _compareDeletionTime(a.deletedAt, b.deletedAt),
      };
      return order == 0 && sort == LibrarySort.deleted
          ? a.id.compareTo(b.id)
          : order;
    });
    return result;
  }

  List<NoteFolder> queryFolders({
    String? parentId,
    String query = '',
    bool trash = false,
    bool allFolders = false,
    bool recentlyDeletedFirst = false,
  }) {
    final search = query.trim().toLowerCase();
    final matches = <({NoteFolder folder, String name})>[];
    for (final folder in _folders.values) {
      if ((folder.deletedAt != null) != trash ||
          (!allFolders && folder.parentId != parentId)) {
        continue;
      }
      // One normalized name serves both filtering and every sort comparison.
      // These keys belong only to this synchronous catalog snapshot.
      final name = folder.name.toLowerCase();
      if (search.isEmpty || name.contains(search)) {
        matches.add((folder: folder, name: name));
      }
    }
    matches.sort((a, b) {
      if (recentlyDeletedFirst) {
        final order = _compareDeletionTime(
          a.folder.deletedAt,
          b.folder.deletedAt,
        );
        if (order != 0) return order;
      }
      final name = a.name.compareTo(b.name);
      return name != 0 ? name : a.folder.id.compareTo(b.folder.id);
    });
    return [for (final match in matches) match.folder];
  }

  Future<LibrarySnapshot?> _documentSnapshot(
    Notebook note, {
    bool Function()? stillCurrent,
  }) async {
    final originals = await _archiveAssets(
      notebookAssetIds(note),
      stillCurrent: stillCurrent,
    );
    if (originals == null) return null;
    return LibrarySnapshot(
      notebooks: [note.copyWith(folderId: null)],
      folders: const [],
      settings: const {},
      assets: originals.assets,
      assetBytes: originals.bytes,
    );
  }

  Future<({Map<String, AssetRecord> assets, Map<String, Uint8List> bytes})?>
  _archiveAssets(
    Iterable<String> ids, {
    bool Function()? stillCurrent,
    Future<Uint8List?> Function(String id)? readOriginal,
  }) async {
    final bytes = <String, Uint8List>{};
    final assets = <String, AssetRecord>{};
    for (final id in ids) {
      if (stillCurrent?.call() == false) return null;
      final metadata = _assets[id];
      final data = await (readOriginal ?? readAsset)(id);
      if (stillCurrent?.call() == false) return null;
      if (metadata == null || data == null) throw const FormatException('资源缺失');
      bytes[id] = data;
      assets[id] = metadata;
    }
    return (assets: assets, bytes: bytes);
  }

  Future<Uint8List> exportNative(String id) async {
    // Explicit menu export captures an immutable snapshot before compression.
    final snapshot = await _ordered(
      () async => _documentSnapshot(await _loadNotebook(id)),
    );
    return encodeArchiveAsync(snapshot!, backup: false);
  }

  /// Bind the drag offer before the OS can delay its first file request.
  Future<Uint8List> Function() bindNotebookDragExport(String id) {
    final generation = _restoreEpoch;
    return () => _exportDraggedNotebook(id, generation);
  }

  // The recipient can request this file while an in-library move is pending.
  // Read the representation without making the move wait for pages.
  Future<Uint8List> _exportDraggedNotebook(String id, int generation) async {
    // A single intervening move/save can invalidate the optimistic read. Retry
    // it once, but never turn a drag from the old library into a new note.
    for (
      var attempt = 0;
      attempt < 2 && !_closed && generation == _restoreEpoch;
      attempt++
    ) {
      final entry = catalogEntry(id);
      if (entry == null || entry.deletedAt != null) {
        throw const FormatException('拖动的笔记已不可用');
      }
      final archive = await _readDragArchive(
        entry,
        shouldContinue: () => generation == _restoreEpoch,
        speculative: false,
      );
      if (archive != null) return archive;
    }
    throw StateError('拖动期间笔记库发生变化，请重试。');
  }

  /// Browser hover may never become a file export. Read and encode without
  /// holding the repository queue or populating the notebook cache.
  Future<Uint8List?> prepareNoteDragArchive(
    NotebookCatalogEntry entry, {
    required bool Function() shouldContinue,
  }) => _readDragArchive(
    entry,
    shouldContinue: shouldContinue,
    speculative: true,
  );

  Future<Uint8List?> _readDragArchive(
    NotebookCatalogEntry entry, {
    required bool Function() shouldContinue,
    required bool speculative,
  }) async {
    final revision = _catalogRevision;
    bool current() =>
        !_closed &&
        !_idle.stopping &&
        identical(catalogEntry(entry.id), entry) &&
        _catalogRevision == revision &&
        shouldContinue();
    if (!current()) return null;
    final note = await _borrowNotebook(entry, current);
    if (note == null || !current()) return null;
    final snapshot = await _documentSnapshot(note, stillCurrent: current);
    if (snapshot == null || !current()) return null;
    final Uint8List bytes;
    try {
      Future<Uint8List> encode() => encodeArchiveAsync(snapshot, backup: false);
      bytes = await (speculative
          ? withIdlePagePriority(encode, current)
          : encode());
    } on IdlePageWorkCancelled {
      return null;
    }
    if (!current()) return null;
    // The physical catalog check must not race this tab's own commit between
    // its storage write and its in-memory publication. Serialize only the
    // final check, not page reads, asset reads or compression.
    return _ordered(() async {
      if (!current()) return null;
      await _validateRead();
      return current() ? bytes : null;
    });
  }

  /// Capture editor content and verified originals even after a failed save.
  /// Compression needs neither the writer queue nor another catalog commit.
  Future<Uint8List> exportNotebookSnapshot(Notebook snapshot) async {
    final document = await _ordered(() => _documentSnapshot(snapshot));
    return encodeArchiveAsync(document!, backup: false);
  }

  Future<Uint8List> exportBackup() => _ordered(_idle.exportBackup);

  BackupSummary inspectArchive(Uint8List bytes, {bool? expectBackup}) =>
      archiveCodec.decode(bytes, expectBackup: expectBackup).summary;

  Future<BackupSummary> inspectArchiveAsync(
    Uint8List bytes, {
    bool? expectBackup,
  }) async =>
      (await decodeArchiveAsync(bytes, expectBackup: expectBackup)).summary;

  Future<Notebook> importNative(Uint8List bytes, {String? folderId}) async =>
      (await importNativeBatch([bytes], folderId: folderId)).single;

  Future<List<Notebook>> importNativeBatch(
    List<Uint8List> files, {
    String? folderId,
    int? expectedRestoreEpoch,
  }) => _enqueue(() async {
    if (expectedRestoreEpoch != null && expectedRestoreEpoch != _restoreEpoch) {
      throw StateError('资料库已被恢复替换，请重新选择保存位置');
    }
    if (files.isEmpty) throw ArgumentError.value(files, 'files', '不能为空');
    _validateDestination(folderId);
    markImportPhase('start');
    final decoded = <DecodedNoteArchive>[];
    for (final bytes in files) {
      decoded.add(await decodeNoteImportArchiveAsync(bytes));
    }
    markImportPhase('decoded');
    final imported = await _importArchives(
      [for (final archive in decoded) archive.snapshot],
      native: true,
      folderId: folderId,
    );
    markImportPhase('committed');
    return imported;
  });

  /// Replacing keeps a complete pre-restore archive in the same atomic commit.
  Future<BackupSummary> restoreBackup(
    Uint8List bytes, {
    bool replace = false,
  }) => restoreBackupBatch([bytes], replace: replace);

  Future<PreparedBackup> prepareBackup(Uint8List bytes) async {
    markLibraryPhase('backup.verify.begin');
    try {
      final decoded = await decodeArchiveAsync(bytes, expectBackup: true);
      markLibraryPhase('backup.verify.done');
      return PreparedBackup._(decoded);
    } catch (_) {
      markLibraryPhase('backup.verify.failed');
      rethrow;
    }
  }

  Future<BackupSummary> restoreBackupBatch(
    List<Uint8List> files, {
    bool replace = false,
  }) => _enqueue(() async {
    if (files.isEmpty) throw ArgumentError.value(files, 'files', '不能为空');
    final decoded = <DecodedNoteArchive>[];
    for (final bytes in files) {
      decoded.add(await decodeArchiveAsync(bytes, expectBackup: true));
    }
    return _restoreVerified(decoded, replace);
  });

  Future<BackupSummary> restorePreparedBackups(
    List<PreparedBackup> backups, {
    bool replace = false,
  }) {
    final decoded = [for (final backup in backups) backup._archive];
    return _enqueue(() => _restoreVerified(decoded, replace));
  }

  Future<BackupSummary> _restoreVerified(
    List<DecodedNoteArchive> decoded,
    bool replace,
  ) async {
    if (decoded.isEmpty) throw ArgumentError.value(decoded, 'backups', '不能为空');
    markLibraryPhase('backup.restore.begin');
    // Export within the existing queue; already-prepared entries are reused
    // only for the current content versions.
    final previous = replace
        ? await _exportRecoveryBackup(
            decoded.map((archive) => archive.snapshot),
          )
        : null;
    if (replace) markLibraryPhase('backup.previous_archive.ready');
    await _importArchives([
      for (final archive in decoded) archive.snapshot,
    ], recoveryBackup: previous);
    markLibraryPhase('backup.commit.done');
    if (decoded.length == 1) return decoded.single.summary;
    final summaries = decoded.map((archive) => archive.summary);
    return BackupSummary(
      noteCount: summaries.fold(0, (n, s) => n + s.noteCount),
      pageCount: summaries.fold(0, (n, s) => n + s.pageCount),
      folderCount: summaries.fold(0, (n, s) => n + s.folderCount),
      assetCount: summaries.fold(0, (n, s) => n + s.assetCount),
      totalBytes: summaries.fold(0, (n, s) => n + s.totalBytes),
      createdAt: summaries
          .map((s) => s.createdAt)
          .reduce((a, b) => a.isBefore(b) ? a : b),
      kind: 'backup',
    );
  }

  Future<void> restorePreviousBackup() => _enqueue(() async {
    final bytes = await store.read('recovery/backup');
    if (bytes == null) throw const FormatException('没有替换恢复前的副本');
    final next = (await decodeArchiveAsync(bytes, expectBackup: true)).snapshot;
    final current = await _exportRecoveryBackup([next]);
    await _importArchives([next], recoveryBackup: current);
  });

  /// A verified backup can supply an exact missing original while protecting
  /// the current library. Nothing is repaired or published before the restore's
  /// atomic commit; an unrelated resource or an I/O failure still fails closed.
  Future<Uint8List> _exportRecoveryBackup(
    Iterable<LibrarySnapshot> verified,
  ) async {
    // Resolve just the damaged original. An unrelated format error must not
    // restart export or re-read every healthy notebook and attachment.
    late final originals = <(String, int), Uint8List>{
      for (final snapshot in verified)
        for (final asset in snapshot.assets.values)
          (asset.sha256, asset.size): snapshot.assetBytes[asset.id]!,
    };
    return _idle.exportBackup(
      readAsset: (id) async {
        try {
          return await readAsset(id);
        } on FormatException {
          final asset = _assets[id];
          final original = asset == null
              ? null
              : originals[(asset.sha256, asset.size)];
          if (original == null) rethrow;
          return original;
        }
      },
    );
  }

  /// Reads durable records rather than trusting the in-memory editor state.
  Future<IntegrityReport> checkIntegrity() => _ordered(() async {
    final errors = <String>[];
    for (final entry in _entries) {
      try {
        if (await store.read('notebook/${entry.id}') == null) {
          errors.add('笔记元数据缺失：${entry.title}');
        }
        final used = <String>{};
        for (final id in entry.pageIds) {
          final page = await _readPage(entry.id, id, verify: true);
          used.addAll(page.assetIds);
        }
        for (final id in used) {
          if (!_assets.containsKey(id)) {
            errors.add('笔记引用缺失资源：${entry.title} / $id');
          }
        }
      } catch (error) {
        errors.add('${entry.title}：$error');
      }
    }
    for (final asset in _assets.values) {
      try {
        await readAsset(asset.id);
      } catch (error) {
        errors.add(error.toString());
      }
    }
    return IntegrityReport(
      checkedNotes: _notes.length,
      checkedAssets: _assets.length,
      errors: List.unmodifiable(errors),
    );
  });

  @override
  void dispose() {
    _preferences.dispose();
    super.dispose();
  }

  Future<void> close() async {
    _foregroundEpoch++;
    _idle.stopping = true;
    await flush();
    await _idle.inFlight;
    _closed = true;
    final target = store;
    if (target is PageBlockStore) target.onPagePackInvalidated = null;
    await store.close();
    dispose();
  }
}

Map<String, Uint8List> _encodePagesWorker(List<NotePage> pages) => {
  for (final page in pages) page.id: encodeJson(page.toJson()),
};

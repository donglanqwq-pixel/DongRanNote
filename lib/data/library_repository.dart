import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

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
import 'note_sync_commit.dart';
import 'note_sync_editor_guard.dart';
import 'note_sync_revision.dart';
import 'sync_bytes.dart';
import 'folder_sync_revision.dart';
import 'library_sync_message.dart';
import 'note_sync_version.dart';
import 'note_sync_message.dart';
import 'note_sync_projection.dart';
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
part 'library_sync_source.dart';
part 'library_sync_application.dart';
part 'library_sync_merge.dart';
part 'library_sync_revisions.dart';
part 'library_folder_sync_revisions.dart';
part 'library_sync_transactions.dart';

extension on NotebookCatalogEntry {
  // The catalog has already validated the outline against every page ID.
  // A partial opening must keep even chapters on pages not yet decoded.
  Notebook withLoadedPages(List<NotePage> pages) => Notebook(
    id: id,
    title: title,
    kind: kind,
    scratchpadMode: scratchpadMode,
    folderId: folderId,
    createdAt: createdAt,
    updatedAt: updatedAt,
    deletedAt: deletedAt,
    pinned: pinned,
    favorite: favorite,
    newPageStyle: newPageStyle,
    chapters: chapters,
    chaptersCleared: chaptersCleared,
    pages: pages,
  );
}

class _NoteWritePlan {
  const _NoteWritePlan(this.records, [this.pages = const {}]);
  final Map<String, Uint8List> records;
  final Map<String, NotePage> pages;
}

/// Allocate destination identities before remapping forward/cross-book links.
class _LinkImportIdentity {
  _LinkImportIdentity(Iterable<Notebook> notes) {
    for (final note in notes) {
      noteIds[note.id] = newId('note');
      for (final page in note.pages) {
        pageIds[(note.id, page.id)] = newId('page');
      }
    }
  }

  final noteIds = <String, String>{};
  final pageIds = <(String, String), String>{};

  NoteLink? remap(NoteLink? link, List<_LinkImportIdentity> batch) {
    if (link == null) return null;
    final key = (link.noteId, link.pageId);
    _LinkImportIdentity? target;
    if (noteIds.containsKey(link.noteId)) {
      target = this;
    } else {
      final candidates = batch.where(
        (item) => item.noteIds.containsKey(link.noteId),
      );
      if (candidates.length == 1) target = candidates.single;
    }
    final pageId = target?.pageIds[key];
    if (target == null || pageId == null) return link;
    return NoteLink(
      noteId: target.noteIds[link.noteId]!,
      pageId: pageId,
      region: link.region,
    );
  }
}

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

/// Serialized durable transactions. All visible state is replaced only after
/// the storage commit succeeds; failures leave the previous library intact.
class LibraryRepository extends ChangeNotifier {
  static const _archiveRemapSliceMicroseconds = 4000;

  LibraryRepository._(this.store);
  final KeyValueStore store;
  final SafeArchiveCodec archiveCodec = const SafeArchiveCodec();
  final Map<String, Notebook> _notebooks = {};
  final Map<String, NotebookCatalogEntry> _entries = {};
  final Map<String, NotePage> _covers = {};
  List<NotebookCatalogEntry> get catalogEntries =>
      List.unmodifiable(_entries.values);
  NotebookCatalogEntry? catalogEntry(String id) => _entries[id];
  final Map<String, NoteFolder> _folders = {};
  final Map<String, AssetRecord> _assets = {};
  final _preferences = ValueNotifier<Map<String, dynamic>>(const {});
  Map<String, dynamic> get _settings => _preferences.value;

  /// Committed preferences only; ordinary document saves have no UI settings effect.
  ValueListenable<Map<String, dynamic>> get preferences => _preferences;
  Map<String, String> _recent = {};
  Future<void> _pending = Future<void>.value();
  String? lastError;
  String? recoveryWarning;
  DateTime? lastSaved;
  bool isSaving = false;
  bool hasRecoveryBackup = false;
  bool _closed = false;
  int _restoreEpoch = 0;
  int _syncEpochLeaseCount = 0;
  Completer<void>? _syncEpochLeasesDrained;
  final _syncRevisionDecodeCache = _SyncRevisionDecodeCache();
  int _catalogRevision = 0;
  int _syncSourceRevision = 0;
  final Map<String, int> _noteRevisions = {};
  int _foregroundEpoch = 0, _foregroundWork = 0;
  late final _idle = _IdleLibraryWork(this);
  void _notifyIdleWork() => notifyListeners();
  bool get supportsIdleMaintenance => _idle.cache != null;
  bool get hasIdleWork => !_closed && supportsIdleMaintenance && _idle.hasWork;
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
  /// Sync-only head/receipt writes and repository reads do not advance it.
  int get committedCatalogRevision => _catalogRevision;

  /// Last catalog commit relevant to automatic publication. Opening a note
  /// and saving device preferences do not change its outgoing projections.
  /// Transactional guards still compare the full committedCatalogRevision.
  int get syncSourceRevision => _syncSourceRevision;
  bool get hasUnsavedChanges => _unsavedNotebooks.isNotEmpty;

  List<Notebook> get notebooks => List.unmodifiable(_notebooks.values);
  List<NoteFolder> get folders => List.unmodifiable(_folders.values);
  Map<String, AssetRecord> get assets => Map.unmodifiable(_assets);
  Map<String, dynamic> get settings => _settings;
  Map<String, String> get recent => Map.unmodifiable(_recent);
  Notebook? notebook(String id) => _notebooks[id];
  NoteFolder? folder(String id) => _folders[id];
  AssetRecord? asset(String? id) => _assets[id];
  bool get supportsAutomaticSnapshots => store is NoteSnapshotStore;

  Future<List<NoteSnapshotInfo>> noteSnapshots(String id) => _enqueue(() async {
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
    (target, active) => target.readNoteSnapshotPage(
      noteId,
      snapshotId,
      pageId,
      shouldContinue: active,
    ),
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
        if (_noteRevisions[result.noteId] != result.revision) {
          throw StateError('笔记已在恢复后修改，无法撤回此次恢复');
        }
        await _restoreNoteSnapshot(result.noteId, result.previousSnapshotId);
      });

  Future<LibrarySnapshot> _snapshotSelection(
    String noteId,
    String snapshotId, {
    Set<String>? pageIds,
    NoteSnapshotPreview? selectionPreview,
  }) async {
    final target = store;
    if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
    final snapshots = target as NoteSnapshotStore;
    late Notebook notebook;
    Map<String, AssetRecord> assets;
    if (pageIds == null) {
      final content = await snapshots.readNoteSnapshot(noteId, snapshotId);
      notebook = content.notebook;
      assets = content.assets;
    } else {
      final preview =
          selectionPreview ??
          await snapshots.readNoteSnapshotPreview(noteId, snapshotId);
      if (pageIds.isEmpty || !preview.pageIds.toSet().containsAll(pageIds)) {
        throw const FormatException('请选择快照中存在的页面');
      }
      final pages = <NotePage>[];
      for (final id in preview.pageIds) {
        if (pageIds.contains(id)) {
          pages.add(
            await snapshots.readNoteSnapshotPage(noteId, snapshotId, id),
          );
        }
      }
      notebook = Notebook(id: noteId, title: preview.info.title, pages: pages);
      final needed = notebookAssetIds(notebook);
      assets = {for (final id in needed) id: preview.assets[id]!};
    }
    final bytes = <String, Uint8List>{};
    for (final asset in assets.values) {
      bytes[asset.id] = await snapshots.readNoteSnapshotAsset(
        noteId,
        snapshotId,
        asset.id,
      );
    }
    return LibrarySnapshot(
      notebooks: [notebook],
      folders: const [],
      settings: const {},
      assets: assets,
      assetBytes: bytes,
      recent: const {},
    );
  }

  Future<Notebook> copyNoteSnapshot(String noteId, String snapshotId) =>
      _enqueue(() async {
        final current = _entries[noteId];
        if (current == null || current.deletedAt != null) {
          throw StateError('笔记不存在');
        }
        final incoming = await _snapshotSelection(noteId, snapshotId);
        final remapped = await _mergeSnapshot(
          incoming,
          nativeFolderId: current.folderId,
        );
        final copy = remapped.notebooks.single.copyWith(
          title: '${incoming.notebooks.single.title}（快照副本）',
          favorite: false,
          pinned: false,
          deletedAt: null,
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
        );
        await _applySnapshot(
          LibrarySnapshot(
            notebooks: [copy],
            folders: remapped.folders,
            settings: remapped.settings,
            assets: remapped.assets,
            assetBytes: remapped.assetBytes,
            recent: remapped.recent,
          ),
          additive: true,
        );
        return copy;
      });

  Future<NoteSnapshotRestoreResult> recoverNoteSnapshotPages(
    String noteId,
    String snapshotId,
    Set<String> pageIds,
  ) {
    final selected = Set<String>.of(pageIds);
    return _enqueue(() async {
      if (_unsavedNotebooks.isNotEmpty) throw StateError('请先保存或导出未保存的编辑，再恢复快照');
      final current = _entries.containsKey(noteId)
          ? await _loadNotebook(noteId)
          : null;
      if (current == null || current.deletedAt != null) {
        throw StateError('笔记不存在');
      }
      final target = store;
      if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
      final preview = await (target as NoteSnapshotStore)
          .readNoteSnapshotPreview(noteId, snapshotId);
      final incoming = await _snapshotSelection(
        noteId,
        snapshotId,
        pageIds: selected,
        selectionPreview: preview,
      );
      final remapped = await _mergeSnapshot(incoming, remapLinks: false);
      final pages = current.pages.toList();
      final untouchedObjects = current.pages
          .where((page) => !selected.contains(page.id))
          .expand((page) => page.objects)
          .toList();
      final occupiedObjectIds = untouchedObjects
          .map((object) => object.id)
          .toSet();
      final occupiedGroupIds = untouchedObjects
          .map((object) => object.groupId)
          .whereType<String>()
          .toSet();
      final occupiedCrossPageIds = untouchedObjects
          .map((object) => object.crossPageId)
          .whereType<String>()
          .toSet();
      NoteObject restoreIdentity(NoteObject original, NoteObject remapped) =>
          remapped.copyWith(
            id: occupiedObjectIds.contains(original.id)
                ? remapped.id
                : original.id,
            groupId: occupiedGroupIds.contains(original.groupId)
                ? remapped.groupId
                : original.groupId,
            crossPageId: occupiedCrossPageIds.contains(original.crossPageId)
                ? remapped.crossPageId
                : original.crossPageId,
          );
      final recovered = {
        for (final (index, page) in incoming.notebooks.single.pages.indexed)
          page.id: remapped.notebooks.single.pages[index].copyWith(
            id: page.id,
            automaticBlank: false,
            objects: [
              for (final (objectIndex, original) in page.objects.indexed)
                restoreIdentity(
                  original,
                  remapped.notebooks.single.pages[index].objects[objectIndex],
                ),
            ],
          ),
      };
      // Stable page identities keep current ordering, chapters and links intact.
      // Replace first so a missing page can anchor to any surviving neighbour.
      for (var index = 0; index < pages.length; index++) {
        final replacement = recovered[pages[index].id];
        if (replacement != null) pages[index] = replacement;
      }
      for (final (historicalIndex, pageId) in preview.pageIds.indexed) {
        final page = recovered[pageId];
        if (page == null || pages.any((current) => current.id == pageId)) {
          continue;
        }
        var contentEnd = pages.length;
        while (contentEnd > 0 && pages[contentEnd - 1].automaticBlank) {
          contentEnd--;
        }
        int? insertion;
        for (var index = historicalIndex - 1; index >= 0; index--) {
          final anchor = pages.indexWhere(
            (current) => current.id == preview.pageIds[index],
          );
          if (anchor >= 0 && anchor < contentEnd) {
            insertion = anchor + 1;
            break;
          }
        }
        if (insertion == null) {
          for (
            var index = historicalIndex + 1;
            index < preview.pageIds.length;
            index++
          ) {
            final anchor = pages.indexWhere(
              (current) => current.id == preview.pageIds[index],
            );
            if (anchor >= 0 && anchor < contentEnd) {
              insertion = anchor;
              break;
            }
          }
        }
        pages.insert(insertion ?? historicalIndex.clamp(0, contentEnd), page);
      }
      final restored = current.copyWith(
        pages: pages,
        updatedAt: DateTime.now().toUtc(),
      );
      final protected = await _applySnapshot(
        LibrarySnapshot(
          notebooks: [restored],
          folders: remapped.folders,
          settings: remapped.settings,
          assets: remapped.assets,
          assetBytes: remapped.assetBytes,
          recent: remapped.recent,
        ),
        protectNoteId: noteId,
        invalidateEditors: true,
      );
      return NoteSnapshotRestoreResult(
        noteId: noteId,
        previousSnapshotId: protected!,
        revision: _noteRevisions[noteId]!,
        title: restored.title,
      );
    });
  }

  Future<NoteSnapshotRestoreResult> restoreNoteSnapshot(
    String noteId,
    String snapshotId,
  ) => _enqueue(() => _restoreNoteSnapshot(noteId, snapshotId));

  Future<NoteSnapshotRestoreResult> _restoreNoteSnapshot(
    String noteId,
    String snapshotId,
  ) async {
    markLibraryPhase('snapshot.restore.begin');
    if (_unsavedNotebooks.isNotEmpty) {
      throw StateError('请先保存或导出未保存的编辑，再恢复快照');
    }
    // Protection reads the committed roots inside the atomic restore. Only
    // metadata is needed here; do not retain every superseded page while the
    // selected historical notebook is decoded.
    final current = _entries[noteId];
    if (current == null || current.deletedAt != null) {
      throw StateError('请先打开或从回收站恢复此笔记');
    }
    final target = store;
    if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
    markLibraryPhase('snapshot.read.begin');
    final snapshot = await (target as NoteSnapshotStore).readNoteSnapshot(
      noteId,
      snapshotId,
    );
    markLibraryPhase('snapshot.read.done');
    final restoredAssets = <String, AssetRecord>{};
    final restoredBytes = <String, Uint8List>{};
    final remappedAssets = <String, String>{};
    for (final asset in snapshot.assets.values) {
      final bytes = await (target as NoteSnapshotStore).readNoteSnapshotAsset(
        noteId,
        snapshotId,
        asset.id,
      );
      if (bytes.length != asset.size ||
          await contentDigest(bytes) != asset.sha256) {
        throw FormatException('自动快照原始资源缺失或损坏：${asset.filename}');
      }
      final existing = _assets[asset.id];
      final id = existing != null && existing.sha256 != asset.sha256
          ? newId('asset')
          : asset.id;
      if (id != asset.id) remappedAssets[asset.id] = id;
      restoredAssets[id] = AssetRecord(
        id: id,
        filename: asset.filename,
        mimeType: asset.mimeType,
        size: asset.size,
        sha256: asset.sha256,
      );
      restoredBytes[id] = bytes;
    }

    NotePage remapPage(NotePage page) {
      final backgroundId = remappedAssets[page.background.assetId];
      List<NoteObject>? objects;
      for (final (i, object) in page.objects.indexed) {
        final id = remappedAssets[object.assetId];
        if (id != null) {
          (objects ??= page.objects.toList())[i] = object.copyWith(assetId: id);
        }
      }
      if (objects == null && backgroundId == null) return page;
      return page.copyWith(
        background: backgroundId == null
            ? null
            : page.background.copyWith(assetId: backgroundId),
        objects: objects,
      );
    }

    final restored =
        Notebook.fromMetadata({
          ...current.toMetadata(),
          'chapters': snapshot.notebook.chapters
              .map((c) => c.toJson())
              .toList(),
          'pageIds': snapshot.notebook.pages.map((p) => p.id).toList(),
        }, snapshot.notebook.pages).copyWith(
          title: snapshot.notebook.title,
          scratchpadMode: snapshot.notebook.scratchpadMode,
          newPageStyle: snapshot.notebook.newPageStyle,
          pages: remappedAssets.isEmpty
              ? snapshot.notebook.pages
              : snapshot.notebook.pages.map(remapPage).toList(),
          updatedAt: DateTime.now().toUtc(),
        );
    markLibraryPhase('snapshot.commit.begin');
    final protected = await _applySnapshot(
      LibrarySnapshot(
        notebooks: [restored],
        folders: _folders.values.toList(),
        settings: _settings,
        assets: {..._assets, ...restoredAssets},
        assetBytes: restoredBytes,
        recent: _recent,
      ),
      invalidateEditors: true,
      protectNoteId: noteId,
    );
    markLibraryPhase('snapshot.commit.done');
    return NoteSnapshotRestoreResult(
      noteId: noteId,
      previousSnapshotId: protected!,
      revision: _noteRevisions[noteId]!,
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
    _catalogRevision = revision;
    _syncSourceRevision = revision;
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
        if (!catalogOnly) {
          final pages = <NotePage>[];
          for (final pageId in pageIds) {
            pages.add(await _readPage(id, pageId));
          }
          _notebooks[id] = Notebook.fromMetadata(note, pages);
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
        _entries[id] = NotebookCatalogEntry(note, visible!);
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
        if (id is! String || value is! String || !_entries.containsKey(id)) {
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

  Future<NotePage> _readPage(String noteId, String pageId) async {
    final key = 'page/$noteId/$pageId';
    final target = store;
    final page = target is PageModelReader
        ? await (target as PageModelReader).readPage(key)
        : await () async {
            final bytes = await target.read(key);
            return bytes == null
                ? null
                : NotePage.fromJson(await decodePageRecordAsync(bytes));
          }();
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

  Future<String?> _readRememberedNotebookPage(NotebookCatalogEntry entry) async {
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
        if (!_entries.containsKey(id)) return null;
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
      if (epoch != _restoreEpoch || !_entries.containsKey(id)) return;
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
        final entry = _entries[id];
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
    final entry = _entries[id];
    if (entry == null) throw const FormatException('笔记不存在');
    if (initialPageId != null && !entry.pageIds.contains(initialPageId)) {
      throw ArgumentError('页面不存在');
    }
    final pageId = entry.pageIds.length == 1
        ? entry.pageIds.single
        : initialPageId ??
              await _readRememberedNotebookPage(entry) ??
              entry.pageIds.first;
    var note = _notebooks[id];
    if (note == null) {
      final cover = _covers[id];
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
        !identical(_entries[opening.entry.id], opening.entry)) {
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
    if (!identical(_entries[entry.id], entry)) return null;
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
    final index = opening.entry.pageIds.indexOf(pageId);
    if (index < 0) throw ArgumentError('页面不存在');
    final page = await _readCancellablePage(opening.entry, index, shouldContinue);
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
    final cached =
        _notebooks[entry.id]?.pages[index] ??
        (index == 0 ? _covers[entry.id] : null);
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
    _notebooks[note.id] = note;
    return note;
  });

  Future<Notebook> _loadNotebook(String id) async {
    final cached = _notebooks[id];
    if (cached != null) return cached;
    final entry = _entries[id];
    if (entry == null) throw const FormatException('笔记不存在');
    final pages = <NotePage>[];
    final cover = _covers[id];
    for (final pageId in entry.pageIds) {
      pages.add(
        cover != null && cover.id == pageId
            ? cover
            : await _readPage(id, pageId),
      );
    }
    final note = entry.withLoadedPages(pages);
    await _validateRead();
    _notebooks[id] = note;
    return note;
  }

  /// A previously loaded cover can be painted while the directory changes.
  NotePage? cachedNotebookCover(String id) =>
      _notebooks[id]?.pages.first ?? _covers[id];

  /// Available from the cold catalog, without decoding even one page block.
  String? notebookCoverVersion(String id) {
    final pageId = _entries[id]?.pageIds.first;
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
        page.id != _entries[id]?.pageIds.first) {
      return;
    }
    final ids = <String>{
      ?page.background.assetId,
      for (final object in page.objects) ?object.assetId,
    };
    final digests = <String, String>{};
    for (final id in ids) {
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
    final entry = _entries[id];
    if (entry == null) return null;
    final page = await _readPage(id, entry.pageIds.first);
    await _validateRead();
    _covers[id] = page;
    return page;
  });

  Future<void> hydrateAll() => _ordered(_hydrateAll);
  Future<void> _hydrateAll() async {
    for (final id in _entries.keys.toList()) {
      await _loadNotebook(id);
    }
  }

  void _publishEntries(Map<String, NotebookCatalogEntry> entries) {
    final changed = entries.keys
        .where((id) => !identical(entries[id], _entries[id]))
        .toList();
    _entries
      ..clear()
      ..addAll(entries);
    _notebooks.removeWhere((id, _) => !entries.containsKey(id));
    for (final id in changed) {
      final loaded = _notebooks[id];
      if (loaded != null) {
        _notebooks[id] = Notebook.fromMetadata(
          entries[id]!.toMetadata(),
          loaded.pages,
        );
      }
    }
  }

  /// Keep reads and writes on the same generation without making a thumbnail
  /// read announce a save or clear a previous save error.
  Future<T> _ordered<T>(Future<T> Function() task) {
    _foregroundEpoch++;
    _foregroundWork++;
    return _serialized(task).whenComplete(() => _foregroundWork--);
  }

  Future<T> _serialized<T>(Future<T> Function() task) {
    final next = _pending.then((_) {
      if (_closed) throw StateError('Repository is closed');
      return task();
    });
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<T> _enqueue<T>(Future<T> Function() task) => _ordered(() async {
    isSaving = true;
    lastError = null;
    notifyListeners();
    try {
      final result = await task();
      lastSaved = DateTime.now().toUtc();
      return result;
    } on NoteSyncEditorBusyException {
      rethrow;
    } catch (error) {
      lastError = error.toString();
      rethrow;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  });

  /// Separate local test data: excluded from notebook archives and retained
  /// through import, merge, replacement and recovery restores.
  static const eraseTestStoreKey = 'diagnostics/erase-table-v1';
  Future<Uint8List?> readEraseTestBook() =>
      _enqueue(() => store.read(eraseTestStoreKey));

  Future<void> saveEraseTestBook(Uint8List bytes) {
    // Snapshot before queueing so callers cannot mutate an in-flight save.
    final snapshot = Uint8List.fromList(bytes);
    return _enqueue(() => _commit({eraseTestStoreKey: snapshot}));
  }

  Future<void> flush() => _pending;

  /// A failed editor save remains a close blocker until that same notebook is
  /// successfully saved again. Successful settings/export operations cannot
  /// make an unsaved document look durable merely by clearing [lastError].
  /// A window can wait for just its own notebook. App exit and library-wide
  /// operations still require every notebook to be durable.
  Future<void> flushOrThrow({String? notebookId}) async {
    await flush();
    final failure = notebookId == null
        ? _unsavedNotebooks.values.firstOrNull
        : _unsavedNotebooks[notebookId];
    if (failure != null) throw StateError('仍有未保存的笔记：$failure');
  }

  Future<String?> _commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
    Map<String, NotePage> pages = const {},
    String? protectNoteId,
    bool scheduleTrashReclamation = false,
    bool localPreferencesOnly = false,
  }) async {
    final target = store;
    String? protected;
    if (protectNoteId != null) {
      if (target is! NoteSnapshotStore) throw StateError('自动快照后端不可用');
      protected = await (target as NoteSnapshotStore).commitNoteRestore(
        protectNoteId,
        pages,
        records: writes,
        deletes: deletes,
      );
    } else if (target is PageBlockStore) {
      await target.commitPages(
        pages,
        records: writes,
        deletes: deletes,
        scheduleTrashReclamation: scheduleTrashReclamation,
      );
    } else if (target is PageModelStore) {
      await target.commitPages(pages, records: writes, deletes: deletes);
    } else {
      if (pages.isNotEmpty) {
        throw StateError('Typed page store capability missing');
      }
      await target.commit(writes, deletes: deletes);
    }
    if (writes.containsKey('catalog')) {
      _catalogRevision++;
      if (!localPreferencesOnly) _syncSourceRevision = _catalogRevision;
    }
    for (final key in {...writes.keys, ...deletes}) {
      if (key.startsWith('notebook/')) {
        _noteRevisions[key.substring(9)] = _catalogRevision;
      }
    }
    if (target is PageBlockStore) {
      _idle.committed(writes, deletes, target.changedPageKeys);
    }
    return protected;
  }

  Map<String, dynamic> _catalog({
    Map<String, Object>? notes,
    Map<String, NoteFolder>? folders,
    Map<String, AssetRecord>? assets,
    Map<String, dynamic>? settings,
    Map<String, String>? recent,
  }) => {
    'version': 1,
    // Changes even when only an existing page changes. Browser instances can
    // therefore detect stale content edits, not merely directory additions.
    'revision': _catalogRevision + 1,
    'notebooks': (notes ?? _entries).keys.toList(),
    'folders': (folders ?? _folders).values.map((e) => e.toJson()).toList(),
    'assets': (assets ?? _assets).values.map((e) => e.toJson()).toList(),
    'settings': settings ?? _settings,
    'recent': recent ?? _recent,
  };

  Map<String, dynamic> _noteMetadata(Notebook note) => {
    'schemaVersion': note.schemaVersion,
    if (note.kind != NotebookKind.note) 'kind': note.kind.name,
    if (note.scratchpadMode) 'scratchpadMode': true,
    if (note.chapters.isNotEmpty || note.chaptersCleared)
      'chapters': note.chapters.map((c) => c.toJson()).toList(),
    if (note.newPageStyle != null) 'newPageStyle': note.newPageStyle!.toJson(),
    'id': note.id,
    'title': note.title,
    'folderId': note.folderId,
    'createdAt': note.createdAt.toIso8601String(),
    'updatedAt': note.updatedAt.toIso8601String(),
    'pinned': note.pinned,
    'favorite': note.favorite,
    'deletedAt': note.deletedAt?.toIso8601String(),
    'pageIds': note.pages.map((e) => e.id).toList(),
    'visiblePageCount': note.scratchpadMode
        ? note.pages.length
        : note.pages.where((p) => !p.automaticBlank).length,
  };

  Future<_NoteWritePlan> _noteWrites(
    Notebook note, {
    Notebook? previous,
  }) async {
    final writes = <String, Uint8List>{
      'notebook/${note.id}': encodeJson(_noteMetadata(note)),
    };
    final oldPages = {
      for (final page in previous?.pages ?? <NotePage>[]) page.id: page,
    };
    final changed = note.pages
        .where((page) => !identical(oldPages[page.id], page))
        .toList();
    if (store is PageModelStore) {
      return _NoteWritePlan(writes, {
        for (final page in changed) 'page/${note.id}/${page.id}': page,
      });
    }
    final pointCount = changed.fold<int>(
      0,
      (count, page) =>
          count +
          page.objects.fold<int>(0, (n, object) => n + object.points.length),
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
    for (final entry in encoded.entries) {
      writes['page/${note.id}/${entry.key}'] = entry.value;
    }
    return _NoteWritePlan(writes);
  }

  void _validateDestination(String? id) {
    if (id != null &&
        (_folders[id] == null || _folders[id]!.deletedAt != null)) {
      throw const FormatException('目标文件夹不存在或位于回收站');
    }
  }

  String suggestNotebookTitle() => suggestNoteName(
    _entries.values.map((note) => note.title),
    start: _entries.length % noteNameIdeas.length,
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
      final current = _entries[noteId];
      if (current == null || current.deletedAt != null) {
        throw StateError('笔记不存在或位于回收站');
      }
      _validateDestination(current.folderId);
      if (_unsavedNotebooks.containsKey(noteId)) {
        throw StateError('请先保存或导出未保存的编辑，再复制笔记');
      }
      final source = await _loadNotebook(noteId);
      final assets = <String, AssetRecord>{};
      for (final id in notebookAssetIds(source)) {
        final asset = _assets[id];
        if (asset == null) throw FormatException('原始资源缺失，无法复制：$id');
        assets[id] = asset;
      }
      // Assets are immutable and already owned by this library. Remap document
      // identities without rereading or duplicating image/PDF payloads.
      final incoming = LibrarySnapshot(
        notebooks: [source],
        folders: const [],
        settings: const {},
        assets: assets,
        assetBytes: const {},
      );
      final remapped = await _mergeSnapshot(
        incoming,
        nativeFolderId: current.folderId,
      );
      final now = DateTime.now().toUtc();
      final copy = remapped.notebooks.single.copyWith(
        title: '${source.title}（副本）',
        pinned: false,
        favorite: false,
        createdAt: now,
        updatedAt: now,
        deletedAt: null,
      );
      await _applySnapshot(
        LibrarySnapshot(
          notebooks: [copy],
          folders: remapped.folders,
          settings: remapped.settings,
          assets: remapped.assets,
          assetBytes: remapped.assetBytes,
          recent: remapped.recent,
        ),
        additive: true,
      );
      return copy;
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
      folderId: null,
      pinned: false,
      favorite: false,
      deletedAt: null,
    );
    final assets = <String, AssetRecord>{};
    for (final id in notebookAssetIds(selected)) {
      final asset = _assets[id];
      if (asset == null) throw FormatException('原始资源缺失，无法保存：$id');
      assets[id] = asset;
    }
    final remapped = await _mergeSnapshot(
      LibrarySnapshot(
        notebooks: [selected],
        folders: const [],
        settings: const {},
        assets: assets,
        assetBytes: const {},
      ),
      remapLinks: kind == NotebookKind.template,
    );
    final now = DateTime.now().toUtc();
    final result = remapped.notebooks.single.copyWith(
      title: name,
      createdAt: now,
      updatedAt: now,
    );
    await _applySnapshot(
      LibrarySnapshot(
        notebooks: [result],
        folders: remapped.folders,
        settings: remapped.settings,
        assets: remapped.assets,
        assetBytes: remapped.assetBytes,
        recent: remapped.recent,
      ),
      additive: true,
    );
    return result;
  });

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
            !identical(_notebooks[note.id], expectedPrevious)) {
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
        final old = _entries.containsKey(note.id)
            ? await _loadNotebook(note.id)
            : null;
        final next = <String, Object>{..._entries, note.id: note};
        final writes = await _noteWrites(note, previous: old);
        writes.records['catalog'] = encodeJson(_catalog(notes: next));
        final currentIds = note.pages.map((e) => e.id).toSet();
        final removed = {
          for (final page in old?.pages ?? <NotePage>[])
            if (!currentIds.contains(page.id)) 'page/${note.id}/${page.id}',
        };
        await _commit(writes.records, pages: writes.pages, deletes: removed);
        _notebooks[note.id] = note;
        _covers.remove(note.id);
        _entries[note.id] = NotebookCatalogEntry(
          _noteMetadata(note),
          note.scratchpadMode
              ? note.pages.length
              : note.pages.where((p) => !p.automaticBlank).length,
        );
        _unsavedNotebooks.remove(note.id);
      } catch (error) {
        // A failed creation never opened an editor; only an existing editable
        // notebook can have unsaved changes that must block window closure.
        if (_notebooks.containsKey(note.id)) {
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
      final next = Map<String, NotebookCatalogEntry>.of(_entries);
      final writes = <String, Uint8List>{};
      for (final id in targets) {
        final current = next[id];
        if (current == null) throw const FormatException('笔记不存在');
        final changed = change(current);
        if (identical(current, changed)) continue;
        next[id] = changed;
        writes['notebook/$id'] = encodeJson(changed.toMetadata());
      }
      if (writes.isEmpty) return;
      writes['catalog'] = encodeJson(_catalog(notes: next));
      await _commit(writes);
      _publishEntries(next);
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
        final next = Map<String, NotebookCatalogEntry>.of(_entries);
        final writes = <String, Uint8List>{};
        for (final id in ids) {
          final note = next[id];
          if (note == null || note.folderId == folderId) continue;
          final moved = note.copyWith(
            folderId: folderId,
            updatedAt: DateTime.now().toUtc(),
          );
          next[id] = moved;
          writes['notebook/$id'] = encodeJson(moved.toMetadata());
        }
        if (writes.isEmpty) return;
        writes['catalog'] = encodeJson(_catalog(notes: next));
        await _commit(writes);
        _publishEntries(next);
      });

  Future<void> markOpened(String id) => _enqueue(() async {
    if (!_entries.containsKey(id)) return;
    final next = Map<String, String>.of(_recent)
      ..[id] = DateTime.now().toUtc().toIso8601String();
    await _commit({
      'catalog': encodeJson(_catalog(recent: next)),
    }, localPreferencesOnly: true);
    _recent = next;
  });

  Future<void> setFavorite(String id, bool value) => setFavorites([id], value);

  Future<void> setFavorites(Iterable<String> ids, bool value) =>
      _changeNotebookMetadata(
        ids,
        (note) =>
            note.favorite == value ? note : note.copyWith(favorite: value),
      );

  Future<void> setPinned(String id, bool value) =>
      _changeNotebookMetadata(
        [id],
        (note) => note.pinned == value ? note : note.copyWith(pinned: value),
      );

  Future<void> trashNotebooks(Iterable<String> ids) =>
      _changeTrash(ids, trash: true);
  Future<void> restoreNotebooks(Iterable<String> ids) =>
      _changeTrash(ids, trash: false);

  Future<void> _changeTrash(Iterable<String> ids, {required bool trash}) =>
      _enqueue(() async {
        final next = Map<String, NotebookCatalogEntry>.of(_entries);
        final writes = <String, Uint8List>{};
        final deletedAt = trash ? _nextDeletionTimestamp() : null;
        for (final id in ids) {
          final note = next[id];
          if (note == null || (note.deletedAt != null) == trash) continue;
          final parent = _folders[note.folderId];
          final updated = note.copyWith(
            deletedAt: deletedAt,
            folderId: !trash && parent?.deletedAt != null
                ? null
                : note.folderId,
          );
          next[id] = updated;
          writes['notebook/$id'] = encodeJson(updated.toMetadata());
        }
        if (writes.isEmpty) return;
        writes['catalog'] = encodeJson(_catalog(notes: next));
        await _commit(writes);
        _publishEntries(next);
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
        final next = Map<String, NoteFolder>.of(_folders)..[folder.id] = folder;
        await _commit({'catalog': encodeJson(_catalog(folders: next))});
        _folders[folder.id] = folder;
        return folder;
      });

  Future<void> renameFolder(String id, String name) => _enqueue(() async {
    final folder = _folders[id];
    final title = name.trim();
    if (folder == null || title.isEmpty) {
      throw const FormatException('文件夹或名称无效');
    }
    if (folder.name == title) return;
    final next = Map<String, NoteFolder>.of(_folders)
      ..[id] = folder.copyWith(name: title);
    await _commit({'catalog': encodeJson(_catalog(folders: next))});
    _folders
      ..clear()
      ..addAll(next);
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
    final next = Map<String, NoteFolder>.of(_folders)
      ..[id] = folder.copyWith(parentId: parentId);
    await _commit({'catalog': encodeJson(_catalog(folders: next))});
    _folders
      ..clear()
      ..addAll(next);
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
      final nextFolders = Map<String, NoteFolder>.of(_folders);
      final nextNotes = Map<String, NotebookCatalogEntry>.of(_entries);
      var changed = false;
      for (final id in roots) {
        if (_folders[id]!.deletedAt != null) {
          throw const FormatException('请先恢复回收站中的文件夹');
        }
        if (_folders[id]!.parentId != targetFolderId) {
          nextFolders[id] = _folders[id]!.copyWith(parentId: targetFolderId);
          changed = true;
        }
      }
      final now = DateTime.now().toUtc();
      for (final id in selectedNotes) {
        final note = _entries[id]!;
        if (note.deletedAt != null) throw const FormatException('请先恢复回收站中的笔记');
        if (!covered.contains(note.folderId) &&
            note.folderId != targetFolderId) {
          nextNotes[id] = note.copyWith(
            folderId: targetFolderId,
            updatedAt: now,
          );
          changed = true;
        }
      }
      if (changed) await _commitLibraryMetadata(nextNotes, nextFolders);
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
      final nextFolders = Map<String, NoteFolder>.of(_folders);
      final nextNotes = Map<String, NotebookCatalogEntry>.of(_entries);
      final deletedAt = _nextDeletionTimestamp();
      var changed = false;
      for (final id in covered) {
        final folder = _folders[id]!;
        if (folder.deletedAt == null) {
          nextFolders[id] = folder.copyWith(deletedAt: deletedAt);
          changed = true;
        }
      }
      for (final note in _entries.values) {
        if ((selectedNotes.contains(note.id) ||
                covered.contains(note.folderId)) &&
            note.deletedAt == null) {
          nextNotes[note.id] = note.copyWith(deletedAt: deletedAt);
          changed = true;
        }
      }
      if (changed) await _commitLibraryMetadata(nextNotes, nextFolders);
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
          .where((id) => _entries[id]!.deletedAt != null)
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
          _entries.values
              .where(
                (note) =>
                    descendants.contains(note.folderId) &&
                    note.deletedAt == group.key,
              )
              .map((note) => note.id),
        );
      }
      if (restoringFolders.isEmpty && restoringNotes.isEmpty) return;
      final nextFolders = Map<String, NoteFolder>.of(_folders);
      final nextNotes = Map<String, NotebookCatalogEntry>.of(_entries);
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
        final note = _entries[id]!;
        nextNotes[id] = note.copyWith(
          deletedAt: null,
          folderId: nextFolders[note.folderId]?.deletedAt != null
              ? null
              : note.folderId,
        );
      }
      await _commitLibraryMetadata(nextNotes, nextFolders);
    });
  }

  void _validateLibrarySelection(Set<String> notes, Set<String> folders) {
    if (notes.any((id) => !_entries.containsKey(id)) ||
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
      ..._entries.values.map((n) => n.deletedAt),
    ]) {
      if (value != null && !result.isAfter(value)) {
        result = value.add(const Duration(microseconds: 1));
      }
    }
    return result;
  }

  Future<void> _commitLibraryMetadata(
    Map<String, NotebookCatalogEntry> notes,
    Map<String, NoteFolder> folders,
  ) async {
    final writes = <String, Uint8List>{
      'catalog': encodeJson(_catalog(notes: notes, folders: folders)),
      for (final note in notes.values)
        if (!identical(note, _entries[note.id]))
          'notebook/${note.id}': encodeJson(note.toMetadata()),
    };
    await _commit(writes);
    _publishEntries(notes);
    _folders
      ..clear()
      ..addAll(folders);
  }

  bool get hasTrash =>
      _entries.values.any((note) => note.deletedAt != null) ||
      _folders.values.any((folder) => folder.deletedAt != null);

  /// The UI must confirm this explicitly; normal delete calls only enter trash.
  Future<void> emptyTrash() => _enqueue(
    () => _purgeTrash(
      _entries.values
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
      if (notes.any((id) => _entries[id]?.deletedAt == null) ||
          folders.any((id) => _folders[id]?.deletedAt == null)) {
        throw const FormatException('选中的项目已不在回收站，请重新选择');
      }
      final descendants = folderSubtreeIds(folders);
      folders.addAll(
        descendants.where((id) => _folders[id]?.deletedAt != null),
      );
      notes.addAll(
        _entries.values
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
    if (_entries.values.any(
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
    final nextNotes = Map<String, NotebookCatalogEntry>.of(_entries)
      ..removeWhere((id, _) => noteIds.contains(id));
    final nextFolders = Map<String, NoteFolder>.of(_folders)
      ..removeWhere((id, _) => folderIds.contains(id));
    final unusedAssets = await _unsharedTrashAssets(noteIds, nextNotes.keys);
    final deletes = <String>{
      for (final id in noteIds) ...[
        'notebook/$id',
        _navigationKey(id),
        _textDraftKey(id),
        for (final page in _entries[id]!.pageIds) 'page/$id/$page',
      ],
      for (final id in unusedAssets) 'asset/$id',
    };
    final nextAssets = Map<String, AssetRecord>.of(_assets)
      ..removeWhere((id, _) => unusedAssets.contains(id));
    final nextRecent = Map<String, String>.of(_recent)
      ..removeWhere((id, _) => !nextNotes.containsKey(id));
    final defer = _idle.blocks?.supportsIdleTrashReclamation ?? false;
    await _commit(
      {
        'catalog': encodeJson(
          _catalog(
            notes: nextNotes,
            folders: nextFolders,
            assets: nextAssets,
            recent: nextRecent,
          ),
        ),
      },
      deletes: deletes,
      scheduleTrashReclamation: defer,
    );
    _publishEntries(nextNotes);
    _covers.removeWhere((id, _) => !nextNotes.containsKey(id));
    _unsavedNotebooks.removeWhere((id, _) => !nextNotes.containsKey(id));
    _folders
      ..clear()
      ..addAll(nextFolders);
    _assets
      ..clear()
      ..addAll(nextAssets);
    _recent = nextRecent;
    if (!defer) {
      await _idle.prune();
      await _compactStore();
    }
  }

  Future<Set<String>> _unsharedTrashAssets(
    Set<String> discarded,
    Iterable<String> retained,
  ) async {
    final protected = settingsAssetIds(_settings).toSet();
    final candidates = <String>{};
    if (!_assets.keys.any((id) => !protected.contains(id))) return candidates;
    for (final id in discarded) {
      candidates.addAll(notebookAssetIds(await _loadNotebook(id)));
    }
    candidates
      ..removeAll(protected)
      ..retainAll(_assets.keys);
    // Ink-only deletions do not need to hydrate the surviving library.
    // Snapshot media reachability is still checked by store compaction.
    for (final id in retained) {
      if (candidates.isEmpty) break;
      candidates.removeAll(notebookAssetIds(await _loadNotebook(id)));
    }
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
      await _hydrateAll();
      final referenced = _notebooks.values.expand(notebookAssetIds).toSet()
        ..addAll(settingsAssetIds(_settings))
        ..addAll(protected);
      final next = Map<String, AssetRecord>.of(_assets)
        ..removeWhere((id, _) => !referenced.contains(id));
      final removed = _assets.keys
          .where((id) => !next.containsKey(id))
          .toList();
      if (removed.isNotEmpty) {
        await _commit({
          'catalog': encodeJson(_catalog(assets: next)),
        }, deletes: removed.map((id) => 'asset/$id').toSet());
        _assets
          ..clear()
          ..addAll(next);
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
    // Snapshot at invocation, before a busy queue can yield to caller mutation.
    final updates = immutableSettings(settings);
    await _enqueue(() async {
      final next = immutableSettings({..._settings, ...updates});
      if (settingsAssetIds(next).any((id) => !_assets.containsKey(id))) {
        throw const FormatException('笔记库背景资源不存在');
      }
      if (_samePreferenceValue(_settings, next)) return;
      await _commit({
        'catalog': encodeJson(_catalog(settings: next)),
      }, localPreferencesOnly: true);
      _preferences.value = next;
    });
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
      writes['catalog'] = encodeJson(
        _catalog(assets: assets, settings: settings),
      );
      await _commit(writes);
      _assets
        ..clear()
        ..addAll(assets);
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
      'catalog': encodeJson(_catalog(assets: next)),
    });
    _assets[asset.id] = asset;
    return asset;
  });

  Future<Uint8List?> readAsset(String id) async {
    final asset = _assets[id];
    if (asset == null) return null;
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
      ?_notebooks[entry.id],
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
    final result = _entries.values
        .where((n) {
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
        })
        .toList();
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

  Future<LibrarySnapshot> _snapshot({
    String? noteId,
    Notebook? editedNotebook,
  }) async {
    if (editedNotebook == null) {
      if (noteId == null) {
        await _hydrateAll();
      } else {
        await _loadNotebook(noteId);
      }
    }
    final singleNotebook = noteId != null || editedNotebook != null;
    final notes = editedNotebook != null
        ? [editedNotebook]
        : noteId == null
        ? notebooks
        : [_notebooks[noteId] ?? (throw const FormatException('笔记不存在'))];
    return (await _snapshotFromNotes(notes, singleNotebook: singleNotebook))!;
  }

  Future<LibrarySnapshot?> _snapshotFromNotes(
    List<Notebook> notes, {
    required bool singleNotebook,
    bool Function()? stillCurrent,
  }) async {
    final ids = notes.expand(notebookAssetIds).toSet()
      ..addAll(singleNotebook ? const <String>{} : settingsAssetIds(_settings));
    final bytes = <String, Uint8List>{};
    final assets = <String, AssetRecord>{};
    for (final id in ids) {
      if (stillCurrent?.call() == false) return null;
      final data = await readAsset(id);
      if (stillCurrent?.call() == false) return null;
      if (data == null) throw const FormatException('资源缺失');
      bytes[id] = data;
      assets[id] = _assets[id]!;
    }
    return LibrarySnapshot(
      notebooks: singleNotebook
          ? notes.map((n) => n.copyWith(folderId: null)).toList()
          : notes,
      folders: singleNotebook ? [] : folders,
      settings: singleNotebook ? {} : _settings,
      assets: assets,
      assetBytes: bytes,
      recent: singleNotebook ? {} : _recent,
    );
  }

  Future<Uint8List> exportNative(String id) async {
    // Explicit menu export captures an immutable snapshot before compression.
    final snapshot = await _ordered(() => _snapshot(noteId: id));
    return encodeArchiveAsync(snapshot, backup: false);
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
      final entry = _entries[id];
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
        identical(_entries[entry.id], entry) &&
        _catalogRevision == revision &&
        shouldContinue();
    if (!current()) return null;
    var note = _notebooks[entry.id];
    if (note == null) {
      final pages = <NotePage>[];
      for (var i = 0; i < entry.pageIds.length; i++) {
        final page = await _readCancellablePage(entry, i, current);
        if (page == null) return null;
        pages.add(page);
      }
      note = Notebook.fromMetadata(entry.toMetadata(), pages);
    }
    final snapshot = await _snapshotFromNotes(
      [note],
      singleNotebook: true,
      stillCurrent: current,
    );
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

  /// Rescue the immutable editor snapshot after a failed save or a browser
  /// conflict. This reads verified originals and never writes catalog/pages or
  /// clears the unsaved marker. It therefore also works when storage is full.
  Future<Uint8List> exportNotebookSnapshot(Notebook snapshot) => _enqueue(
    () async => encodeArchiveAsync(
      await _snapshot(editedNotebook: snapshot),
      backup: false,
    ),
  );
  Future<Uint8List> exportBackup() => _enqueue(_idle.exportBackup);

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
  }) => _enqueue(() async {
    if (files.isEmpty) throw ArgumentError.value(files, 'files', '不能为空');
    _validateDestination(folderId);
    markImportPhase('start');
    final decoded = <DecodedNoteArchive>[];
    for (final bytes in files) {
      decoded.add(await decodeNoteImportArchiveAsync(bytes));
    }
    markImportPhase('decoded');
    final identities = [
      for (final archive in decoded)
        _LinkImportIdentity(archive.snapshot.notebooks),
    ];
    LibrarySnapshot? next;
    for (var index = 0; index < decoded.length; index++) {
      final archive = decoded[index];
      next = await _mergeSnapshot(
        archive.snapshot,
        nativeFolderId: folderId,
        base: next,
        identity: identities[index],
        batchIdentities: identities,
      );
    }
    markImportPhase('remapped');
    final imported = kIsWeb ? await compactImportedNotes(next!) : next!;
    if (kIsWeb) markImportPhase('compacted');
    await _applySnapshot(imported, additive: true);
    markImportPhase('committed');
    return imported.notebooks;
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
    LibrarySnapshot? next = replace ? decoded.first.snapshot : null;
    final merging = decoded.skip(replace ? 1 : 0).toList();
    final identities = [
      for (final archive in merging)
        _LinkImportIdentity(archive.snapshot.notebooks),
    ];
    for (var index = 0; index < merging.length; index++) {
      next = await _mergeSnapshot(
        merging[index].snapshot,
        base: next,
        identity: identities[index],
        batchIdentities: identities,
      );
    }
    markLibraryPhase('backup.commit.begin');
    await _applySnapshot(
      next!,
      recoveryBackup: previous,
      invalidateEditors: replace,
      additive: !replace,
    );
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
    await _applySnapshot(
      next,
      recoveryBackup: current,
      invalidateEditors: true,
    );
  });

  /// A verified backup can supply an exact missing original while protecting
  /// the current library. Nothing is repaired or published before the restore's
  /// atomic commit; an unrelated resource or an I/O failure still fails closed.
  Future<Uint8List> _exportRecoveryBackup(
    Iterable<LibrarySnapshot> verified,
  ) async {
    try {
      return await _idle.exportBackup();
    } on FormatException {
      // Keep the ordinary cached export path for readable libraries. Only
      // damaged content needs the verified originals supplied below.
    }
    final originals = <(String, int), Uint8List>{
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

  Future<LibrarySnapshot> _mergeSnapshot(
    LibrarySnapshot incoming, {
    String? nativeFolderId,
    LibrarySnapshot? base,
    _LinkImportIdentity? identity,
    List<_LinkImportIdentity> batchIdentities = const [],
    bool remapLinks = true,
  }) async {
    // This work is still inside the same serialized operation; yielding does
    // not publish a partial catalog or admit a second write.
    final slice = Stopwatch()..start();
    Future<void> yieldAndReset() async {
      await yieldPageWork();
      slice.reset();
    }

    final folderIds = {
      for (final folder in incoming.folders) folder.id: newId('folder'),
    };
    final assetIds = <String, String>{};
    final mergedAssets = Map<String, AssetRecord>.of(base?.assets ?? _assets);
    final newBytes = <String, Uint8List>{...?base?.assetBytes};
    final assetsByDigest = <String, String>{};
    if (incoming.assets.isNotEmpty) {
      for (final asset in mergedAssets.values) {
        assetsByDigest.putIfAbsent(asset.sha256, () => asset.id);
        if (slice.elapsedMicroseconds >= _archiveRemapSliceMicroseconds) {
          await yieldAndReset();
        }
      }
    }
    for (final entry in incoming.assets.entries) {
      final equivalent = assetsByDigest[entry.value.sha256];
      if (equivalent != null) {
        assetIds[entry.key] = equivalent;
      } else {
        final id = mergedAssets.containsKey(entry.key)
            ? newId('asset')
            : entry.key;
        assetIds[entry.key] = id;
        mergedAssets[id] = AssetRecord(
          id: id,
          filename: entry.value.filename,
          mimeType: entry.value.mimeType,
          size: entry.value.size,
          sha256: entry.value.sha256,
        );
        assetsByDigest[entry.value.sha256] = id;
        newBytes[id] = incoming.assetBytes[entry.key]!;
      }
      if (slice.elapsedMicroseconds >= _archiveRemapSliceMicroseconds) {
        await yieldAndReset();
      }
    }
    final linkIdentity = identity ?? _LinkImportIdentity(incoming.notebooks);
    final noteIds = linkIdentity.noteIds;
    final notes = <Notebook>[];
    for (final note in incoming.notebooks) {
      final id = noteIds[note.id]!;
      final groups = <String, String>{};
      final crossPageIds = <String, String>{};
      final pages = <NotePage>[];
      final pageIds = {
        for (final page in note.pages)
          page.id: linkIdentity.pageIds[(note.id, page.id)]!,
      };
      for (final page in note.pages) {
        final pageId = pageIds[page.id]!;
        final objects = <NoteObject>[];
        for (final object in page.objects) {
          objects.add(
            object.copyWith(
              id: newId('object'),
              groupId: object.groupId == null
                  ? null
                  : groups.putIfAbsent(object.groupId!, () => newId('group')),
              crossPageId: object.crossPageId == null
                  ? null
                  : crossPageIds.putIfAbsent(
                      object.crossPageId!,
                      () => newId('stroke'),
                    ),
              assetId: assetIds[object.assetId],
              link: remapLinks
                  ? linkIdentity.remap(object.link, batchIdentities)
                  : object.link,
            ),
          );
          if (slice.elapsedMicroseconds >= _archiveRemapSliceMicroseconds) {
            await yieldAndReset();
          }
        }
        pages.add(
          page.copyWith(
            id: pageId,
            background: page.background.copyWith(
              assetId: assetIds[page.background.assetId],
            ),
            objects: objects,
          ),
        );
        if (slice.elapsedMicroseconds >= _archiveRemapSliceMicroseconds) {
          await yieldAndReset();
        }
      }
      NoteChapter remapChapter(NoteChapter chapter) => chapter.copyWith(
        id: newId('chapter'),
        pageId: pageIds[chapter.pageId]!,
        children: chapter.children.map(remapChapter).toList(),
      );
      notes.add(
        note.copyWith(
          chapters: note.chapters.map(remapChapter).toList(),
          id: id,
          pages: pages,
          folderId: folderIds[note.folderId] ?? nativeFolderId,
        ),
      );
    }
    return LibrarySnapshot(
      notebooks: [...?base?.notebooks, ...notes],
      folders: [
        ...?base?.folders,
        if (base == null) ..._folders.values,
        ...incoming.folders.map(
          (f) =>
              f.copyWith(id: folderIds[f.id], parentId: folderIds[f.parentId]),
        ),
      ],
      settings: {
        ...incoming.settings,
        for (final key in backgroundSettingKeys)
          if (incoming.settings[key] case final String id) key: assetIds[id],
        ...base?.settings ?? _settings,
      },
      assets: mergedAssets,
      assetBytes: newBytes,
      recent: {
        ...base?.recent ?? _recent,
        for (final e in incoming.recent.entries)
          if (noteIds.containsKey(e.key)) noteIds[e.key]!: e.value,
      },
    );
  }

  Future<String?> _applySnapshot(
    LibrarySnapshot next, {
    Uint8List? recoveryBackup,
    bool invalidateEditors = false,
    bool additive = false,
    String? protectNoteId,
    Map<String, Uint8List> syncRecords = const {},
    Set<String> syncDeletes = const {},
    void Function()? beforePublish,
  }) async {
    final notes = {for (final note in next.notebooks) note.id: note};
    if (invalidateEditors && _syncEpochLeaseCount != 0) {
      await _syncEpochLeasesDrained!.future;
    }
    final partial = additive || protectNoteId != null;
    final folders = {for (final folder in next.folders) folder.id: folder};
    final writes = <String, Uint8List>{
      ...syncRecords,
      'catalog': encodeJson(
        _catalog(
          notes: partial ? {..._entries, ...notes} : notes,
          folders: folders,
          assets: next.assets,
          settings: next.settings,
          recent: next.recent,
        ),
      ),
    };
    final typedPages = <String, NotePage>{};
    for (final note in next.notebooks) {
      if (identical(note, _notebooks[note.id])) continue;
      final plan = await _noteWrites(note, previous: _notebooks[note.id]);
      writes.addAll(plan.records);
      typedPages.addAll(plan.pages);
    }
    for (final entry in next.assetBytes.entries) {
      writes['asset/${entry.key}'] = entry.value;
    }
    if (recoveryBackup != null) writes['recovery/backup'] = recoveryBackup;
    // A merge only appends freshly remapped notebooks/assets. Replacements
    // must still reconcile every logical record with the incoming archive.
    final deletes = <String>{...syncDeletes};
    if (protectNoteId != null) {
      final retained = notes[protectNoteId]!.pages.map((p) => p.id).toSet();
      for (final pageId in _entries[protectNoteId]!.pageIds) {
        if (!retained.contains(pageId)) {
          deletes.add('page/$protectNoteId/$pageId');
        }
      }
    } else if (!partial) {
      final expected = <String>{
        'catalog',
        'recovery/backup',
        eraseTestStoreKey,
        for (final key in await store.keys())
          if (key.startsWith('sync/')) key,
        for (final note in next.notebooks) ...{
          'notebook/${note.id}',
          for (final page in note.pages) 'page/${note.id}/${page.id}',
        },
        for (final id in next.assets.keys) 'asset/$id',
      };
      deletes.addAll(
        (await store.keys()).where((key) => !expected.contains(key)),
      );
    }
    if (invalidateEditors && await store.read(_syncEpochKey) != null) {
      writes[_syncEpochKey] = encodeJson({
        'version': 1,
        'epoch': newId('sync-epoch'),
      });
    }
    beforePublish?.call();
    final protected = await _commit(
      writes,
      pages: typedPages,
      deletes: deletes,
      protectNoteId: protectNoteId,
    );
    if (partial) {
      for (final id in notes.keys) {
        _covers.remove(id);
      }
    } else {
      _covers.clear();
      _notebooks.clear();
      _entries.clear();
    }
    _notebooks.addAll(notes);
    _entries.addEntries(
      notes.values.map(
        (n) => MapEntry(
          n.id,
          NotebookCatalogEntry(
            _noteMetadata(n),
            n.scratchpadMode
                ? n.pages.length
                : n.pages.where((p) => !p.automaticBlank).length,
          ),
        ),
      ),
    );
    _folders
      ..clear()
      ..addAll(folders);
    _assets
      ..clear()
      ..addAll(next.assets);
    _recent = Map.of(next.recent);
    if (invalidateEditors) {
      _restoreEpoch++;
      _unsavedNotebooks.clear();
    }
    if (recoveryBackup != null) hasRecoveryBackup = true;
    _preferences.value = immutableSettings(next.settings);
    if (!additive) await _idle.prune();
    return protected;
  }

  /// Reads durable records rather than trusting the in-memory editor state.
  Future<IntegrityReport> checkIntegrity() => _enqueue(() async {
    final errors = <String>[];
    for (final entry in _entries.values) {
      try {
        final note = await _loadNotebook(entry.id);
        if (await store.read('notebook/${note.id}') == null) {
          errors.add('笔记元数据缺失：${note.title}');
        }
        for (final page in note.pages) {
          final data = await store.read('page/${note.id}/${page.id}');
          if (data == null) {
            errors.add('页面缺失：${note.title} / ${page.id}');
          } else {
            NotePage.fromJson(await decodePageRecordAsync(data));
          }
        }
        for (final id in notebookAssetIds(note)) {
          if (!_assets.containsKey(id)) {
            errors.add('笔记引用缺失资源：${note.title} / $id');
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
      checkedNotes: _entries.length,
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
    _syncRevisionDecodeCache.clear();
    final target = store;
    if (target is PageBlockStore) target.onPagePackInvalidated = null;
    await store.close();
    dispose();
  }
}

Map<String, Uint8List> _encodePagesWorker(List<NotePage> pages) => {
  for (final page in pages) page.id: encodeJson(page.toJson()),
};

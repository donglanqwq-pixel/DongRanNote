import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_model_store.dart';

class _Reads extends MemoryKeyValueStore {
  final reads = <String>[];
  String? failKey;
  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    if (key == failKey) throw StateError('injected read failure');
    return super.read(key);
  }
}

class _Validated extends _Reads implements StoreReadValidation {
  bool failValidation = false;
  @override
  Future<void> validateRead() async {
    if (failValidation) throw const StoreConflictException();
  }
}

class _PausedReadStore extends _Reads {
  String? pausedKey;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Uint8List?> read(String key) async {
    if (key == pausedKey && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.read(key);
  }
}

class _PausedCatalogCommitStore extends _Reads {
  bool pauseNextCatalogCommit = false;
  final durable = Completer<void>();
  final publish = Completer<void>();

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await super.commit(writes, deletes: deletes);
    if (!pauseNextCatalogCommit || !writes.containsKey('catalog')) return;
    pauseNextCatalogCommit = false;
    durable.complete();
    await publish.future;
  }
}

Notebook _note(String id, {String? assetId}) => Notebook(
  id: id,
  title: id,
  pages: [
    NotePage(
      id: '$id-first',
      objects: [
        NoteObject(
          id: '$id-ink',
          type: ObjectType.ink,
          points: List.generate(
            32,
            (i) => InkPoint(i.toDouble(), i.toDouble()),
          ),
        ),
        if (assetId != null)
          NoteObject(id: '$id-image', type: ObjectType.image, assetId: assetId),
      ],
    ),
    NotePage(id: '$id-second'),
    NotePage(id: '$id-auto', automaticBlank: true),
  ],
);

Future<void> _seed(
  _Reads raw, {
  bool blocks = false,
  bool assets = false,
}) async {
  final store = blocks ? await PageBlockStore.open(raw) : raw;
  final repo = await LibraryRepository.open(store: store);
  final asset = assets
      ? await repo.putAsset(Uint8List.fromList([1, 2, 3]), filename: 'a.bin')
      : null;
  await repo.saveNotebook(_note('a', assetId: asset?.id));
  await repo.saveNotebook(_note('b', assetId: asset?.id));
  await repo.close();
  raw.reads.clear();
}

void main() {
  test('metadata changes retain cold exchange pages without reopening ink', () async {
    final raw = _Reads();
    await _seed(raw);
    final repo = await LibraryRepository.openCatalog(store: raw);
    final first = await repo.exchangeInventory();
    raw.reads.clear();
    await repo.renameNotebook('a', 'edited');
    final next = await repo.exchangeInventory();
    expect(next.versions['notebook/a'], isNot(first.versions['notebook/a']));
    expect(next.versions['page/a/a-first'], first.versions['page/a/a-first']);
    expect(raw.reads.where((key) => key.startsWith('page/')), isEmpty);
    expect(repo.notebooks, isEmpty);
    await repo.close();
  });

  test('only committed changes notify library and sync observers', () async {
    final raw = _Reads();
    await _seed(raw);
    final repo = await LibraryRepository.openCatalog(store: raw);
    final titles = <String>[];
    repo.addListener(() => titles.add(repo.catalogEntry('a')!.title));
    await repo.exportBackup();
    await repo.checkIntegrity();
    await repo.noteSnapshots('a');
    expect(repo.lastSaved, isNull);
    final write = repo.renameNotebook('a', 'Published');
    expect(repo.isSaving, isTrue);
    await write;
    expect(repo.isSaving, isFalse);
    await repo.renameNotebook('a', 'Published');
    expect(titles, ['Published']);
    await repo.close();
  });

  test('one catalog validation covers a cold backup in catalog order', () async {
    final raw = _Reads();
    await _seed(raw, assets: true);
    final repo = await LibraryRepository.openCatalog(store: raw);
    raw.reads.clear();
    final bytes = await repo.exportBackup();
    expect(raw.reads.where((k) => k == 'catalog'), hasLength(1));
    expect(raw.reads.where((k) => k.startsWith('asset/')), hasLength(1));
    final restored = repo.archiveCodec.decode(bytes, expectBackup: true).snapshot;
    expect(restored.notebooks.map((n) => n.id), ['a', 'b']);
    expect(restored.assetBytes.values.single, [1, 2, 3]);
    await repo.close();
  });

  test('failed bulk validation publishes no partial cold notebooks', () async {
    final raw = _Validated();
    await _seed(raw);
    final repo = await LibraryRepository.openCatalog(store: raw);
    raw.failValidation = true;
    await expectLater(repo.exportBackup(), throwsA(isA<StoreConflictException>()));
    expect(repo.notebooks, isEmpty);
    raw.failValidation = false;
    await repo.loadNotebook('b');
    final bytes = await repo.exportBackup();
    final restored = repo.archiveCodec.decode(bytes, expectBackup: true).snapshot;
    expect(restored.notebooks.map((n) => n.id), ['a', 'b']);
    await repo.close();
  });

  test(
    'moving a cold note does not wait for the browser drag prefetch',
    () async {
      final raw = _PausedReadStore();
      await _seed(raw, blocks: true);
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.openCatalog(store: store);
      final folder = await repo.createFolder('Destination');
      final before = repo.catalogEntry('a')!;
      raw.pausedKey = store.pageRootFor('page/a/a-first');
      expect(raw.pausedKey, isNotNull);
      final preparing = repo.prepareNoteDragArchive(
        before,
        shouldContinue: () => true,
      );
      const timeout = Duration(seconds: 5);
      try {
        await raw.entered.future.timeout(timeout);
        await repo
            .moveLibraryItems(noteIds: ['a'], targetFolderId: folder.id)
            .timeout(timeout);
        expect(repo.catalogEntry('a')!.folderId, folder.id);
        expect(repo.notebook('a'), isNull);
      } finally {
        raw.release.complete();
        await preparing;
        await repo.close();
      }
      expect(await preparing, isNull, reason: 'never cache the old offer');
    },
  );

  test(
    'browser drag prefetch leaves no decoded notebook in the catalog cache',
    () async {
      final raw = _Reads();
      await _seed(raw, blocks: true, assets: true);
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.openCatalog(store: store);
      try {
        final bytes = await repo.prepareNoteDragArchive(
          repo.catalogEntry('a')!,
          shouldContinue: () => true,
        );
        expect(repo.notebooks, isEmpty);
        final archive = await decodeNoteImportArchiveAsync(bytes!);
        final note = archive.snapshot.notebooks.single;
        expect(note.id, 'a');
        expect(note.folderId, isNull);
        expect(note.pages.map((page) => page.id), [
          'a-first',
          'a-second',
          'a-auto',
        ]);
        expect(note.pages.first.objects.first.points, hasLength(32));
        expect(archive.snapshot.assetBytes.values.single, [1, 2, 3]);
      } finally {
        await repo.close();
      }
    },
  );

  test('a requested drag file does not hold up moving a cold note', () async {
    final raw = _PausedReadStore();
    await _seed(raw, blocks: true, assets: true);
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.openCatalog(store: store);
    final destination = await repo.createFolder('Destination');
    raw.pausedKey = store.pageRootFor('page/a/a-first');
    expect(raw.pausedKey, isNotNull);
    final exporting = repo.bindNotebookDragExport('a')();
    const timeout = Duration(seconds: 3);
    try {
      await raw.entered.future.timeout(timeout);
      await repo
          .moveLibraryItems(noteIds: ['a'], targetFolderId: destination.id)
          .timeout(timeout);
      expect(repo.catalogEntry('a')!.folderId, destination.id);
      expect(repo.notebook('a'), isNull);
      raw.release.complete();
      final archive = await decodeNoteImportArchiveAsync(await exporting);
      final note = archive.snapshot.notebooks.single;
      expect(note.id, 'a');
      expect(note.folderId, isNull);
      expect(note.pages.map((page) => page.id), [
        'a-first',
        'a-second',
        'a-auto',
      ]);
      expect(note.pages.first.objects.first.points, hasLength(32));
      expect(archive.snapshot.assetBytes.values.single, [1, 2, 3]);
      expect(repo.notebook('a'), isNull);
    } finally {
      if (!raw.release.isCompleted) raw.release.complete();
      try {
        await exporting;
      } finally {
        await repo.close();
      }
    }
  });

  test(
    'a drag offer cannot copy a same-ID note from a replacement library',
    () async {
      final replacement = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      await replacement.saveNotebook(
        _note('a').copyWith(title: 'Replacement note'),
      );
      final backup = await replacement.exportBackup();
      await replacement.close();

      final raw = _PausedReadStore();
      await _seed(raw, blocks: true);
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.openCatalog(store: store);
      raw.pausedKey = store.pageRootFor('page/a/a-first');
      expect(raw.pausedKey, isNotNull);
      final unrequested = repo.bindNotebookDragExport('a');
      final exporting = expectLater(
        repo.bindNotebookDragExport('a')(),
        throwsStateError,
      );
      const timeout = Duration(seconds: 5);
      try {
        await raw.entered.future.timeout(timeout);
        await repo.restoreBackup(backup, replace: true).timeout(timeout);
        expect(repo.catalogEntry('a')!.title, 'Replacement note');
        await expectLater(unrequested(), throwsStateError);
      } finally {
        raw.release.complete();
        try {
          await exporting;
        } finally {
          await repo.close();
        }
      }
    },
  );

  test(
    'drag prefetch does not mistake its own unfinished commit for a conflict',
    () async {
      final raw = _PausedCatalogCommitStore();
      await _seed(raw, blocks: true);
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final folder = await repo.createFolder('Destination');
      try {
        raw.pauseNextCatalogCommit = true;
        final moving = repo.moveLibraryItems(
          noteIds: ['a'],
          targetFolderId: folder.id,
        );
        await raw.durable.future.timeout(const Duration(seconds: 5));
        var finished = false;
        final preparing = repo
            .prepareNoteDragArchive(
              repo.catalogEntry('a')!,
              shouldContinue: () => true,
            )
            .whenComplete(() => finished = true);
        try {
          // The physical catalog is committed but the repository still sees
          // the previous version until this very same write returns.
          await Future.any([
            preparing,
            Future<void>.delayed(const Duration(milliseconds: 400)),
          ]);
          expect(finished, isFalse);
        } finally {
          raw.publish.complete();
          await moving;
        }
        expect(await preparing, isNull);
        await repo.renameNotebook('a', 'Still writable');
        expect(repo.catalogEntry('a')!.folderId, folder.id);
        expect(repo.catalogEntry('a')!.title, 'Still writable');
      } finally {
        if (!raw.publish.isCompleted) raw.publish.complete();
        await repo.close();
      }
    },
  );

  test(
    'catalog reads metadata only, lazy cover and one notebook are cached',
    () async {
      final raw = _Reads();
      await _seed(raw);
      final repo = await LibraryRepository.openCatalog(store: raw);
      expect(repo.catalogEntries.map((e) => e.visiblePageCount), [2, 2]);
      expect(repo.notebooks, isEmpty);
      expect(raw.reads.where((key) => key.startsWith('page/')), isEmpty);
      var notifications = 0;
      repo.addListener(() => notifications++);
      final cover = await repo.loadNotebookCover('a');
      expect(cover!.id, 'a-first');
      expect(raw.reads.where((key) => key.startsWith('page/')), [
        'page/a/a-first',
      ]);
      raw.reads.clear();
      expect(identical(await repo.loadNotebookCover('a'), cover), isTrue);
      expect(raw.reads, isEmpty);
      final a = await repo.loadNotebook('a');
      expect(a.pages.length, 3);
      expect(identical(a.pages.first, cover), isTrue);
      expect(raw.reads, isNot(contains('page/a/a-first')));
      expect(notifications, 0);
      expect(repo.lastSaved, isNull);
      expect(repo.notebook('b'), isNull);
      expect(raw.reads.any((key) => key.startsWith('page/b/')), isFalse);
      raw.reads.clear();
      expect(identical(await repo.loadNotebook('a'), a), isTrue);
      expect(raw.reads, isEmpty);
      await repo.close();
    },
  );

  test(
    'legacy block visibility reads manifests but no object or point records',
    () async {
      final raw = _Reads();
      await _seed(raw, blocks: true);
      for (final id in ['a', 'b']) {
        final metadata = decodeJsonMap(raw.records['notebook/$id']!)
          ..remove('visiblePageCount');
        raw.records['notebook/$id'] = encodeJson(metadata);
      }
      final repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      expect(repo.catalogEntries.map((e) => e.visiblePageCount), [2, 2]);
      expect(raw.reads.where((key) => key.contains('/page/')).length, 6);
      expect(
        raw.reads.where(
          (key) => key.contains('/object/') || key.contains('/points/'),
        ),
        isEmpty,
      );
      expect(repo.notebooks, isEmpty);
      await repo.close();
    },
  );

  test(
    'metadata, folder and settings changes preserve unloaded pages and catalog',
    () async {
      final raw = _Reads();
      await _seed(raw);
      final repo = await LibraryRepository.openCatalog(store: raw);
      final folder = await repo.createFolder('folder');
      await repo.setFavorite('a', true);
      await repo.renameNotebook('a', 'renamed');
      await repo.moveLibraryItems(
        noteIds: ['a', 'b'],
        targetFolderId: folder.id,
      );
      await repo.trashLibraryItems(folderIds: [folder.id]);
      await repo.restoreLibraryItems(folderIds: [folder.id]);
      await repo.saveSettings({'theme': 'dark'});
      expect(repo.notebooks, isEmpty);
      expect(raw.reads.where((key) => key.startsWith('page/')), isEmpty);
      await repo.close();
      final reopened = await LibraryRepository.open(store: raw);
      expect(reopened.notebooks.length, 2);
      expect(reopened.notebook('a')!.favorite, isTrue);
      expect(reopened.notebook('a')!.title, 'renamed');
      expect(
        reopened.notebooks.every(
          (n) => n.pages.length == 3 && n.folderId == folder.id,
        ),
        isTrue,
      );
      await reopened.close();
    },
  );

  test(
    'failed read and validation never publish a partial model and can retry',
    () async {
      final raw = _Validated();
      await _seed(raw);
      final repo = await LibraryRepository.openCatalog(store: raw);
      raw.failKey = 'page/a/a-second';
      await expectLater(repo.loadNotebook('a'), throwsStateError);
      expect(repo.notebook('a'), isNull);
      raw.failKey = null;
      raw.failValidation = true;
      await expectLater(
        repo.loadNotebook('a'),
        throwsA(isA<StoreConflictException>()),
      );
      expect(repo.notebook('a'), isNull);
      raw.failValidation = false;
      expect((await repo.loadNotebook('a')).pages.length, 3);
      await repo.close();
    },
  );

  test('single export and save retain unloaded notebooks; collection and trash retain shared originals', () async {
    final raw = _Reads();
    await _seed(raw, blocks: true, assets: true);
    final repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(raw),
    );
    final bytes = await repo.exportNative('a');
    expect(repo.inspectArchive(bytes).pageCount, 3);
    expect(repo.notebook('b'), isNull);
    final a = repo.notebook('a')!;
    await repo.saveNotebook(a.copyWith(title: 'edited'), expectedPrevious: a);
    expect(repo.catalogEntries.length, 2);
    expect(repo.notebook('b'), isNull);
    await repo.trashNotebooks(['a']);
    await expectLater(
      repo.purgeTrashedItems(noteIds: ['a', 'b']),
      throwsFormatException,
    );
    expect(repo.catalogEntries.length, 2);
    await repo.purgeTrashedItems(noteIds: ['a']);
    expect(repo.catalogEntries.single.id, 'b');
    expect(repo.assets.length, 1);
    expect(repo.notebooks, isEmpty, reason: 'purge must not open the surviving note');
    expect(await repo.collectUnusedAssets(), 0);
    expect((await repo.checkIntegrity()).isValid, isTrue);
    expect(repo.notebooks, isEmpty, reason: 'maintenance must not retain the library');
    await repo.close();
    final reopened = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    expect(reopened.notebooks.single.id, 'b');
    expect(reopened.assets.length, 1);
    await reopened.close();
  });

  test(
    'merge import and backup replacement preserve every unloaded notebook',
    () async {
      final raw = _Reads();
      await _seed(raw);
      final repo = await LibraryRepository.openCatalog(store: raw);
      final one = await repo.exportNative('a');
      await repo.close();
      final cold = await LibraryRepository.openCatalog(store: raw);
      raw.reads.clear();
      await cold.importNative(one);
      expect(cold.notebook('b'), isNull);
      expect(raw.reads.where((k) => k.startsWith('page/b/')), isEmpty);
      expect(cold.catalogEntries.length, 3);
      final backup = await cold.exportBackup();
      await cold.restoreBackup(backup, replace: true);
      expect(cold.catalogEntries.length, 3);
      await cold.restorePreviousBackup();
      expect(cold.catalogEntries.length, 3);
      expect((await cold.checkIntegrity()).isValid, isTrue);
      await cold.close();
    },
  );
  test(
    'cold recycle-bin restore reuses the last snapshot without reading strokes',
    () async {
      final raw = _Reads();
      var now = DateTime.utc(2026, 10, 1);
      Future<PageBlockStore> blocks() => PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy.standard,
        now: () => now,
      );
      final initial = await LibraryRepository.open(store: await blocks());
      await initial.saveNotebook(_note('a'));
      await initial.trashNotebooks(['a']);
      await initial.close();
      now = now.add(const Duration(hours: 1));
      final cold = await LibraryRepository.openCatalog(store: await blocks());
      raw.reads.clear();
      await cold.restoreNotebooks(['a']);
      expect(
        raw.reads.where(
          (k) =>
              k.contains('/object/') ||
              k.contains('/points/') ||
              k.contains('/page/'),
        ),
        isEmpty,
      );
      expect(cold.catalogEntry('a')!.deletedAt, isNull);
      expect(cold.notebooks, isEmpty);
      expect(await cold.noteSnapshots('a'), hasLength(1));
      expect(
        (await cold.loadNotebook('a')).pages.first.objects.single.points,
        hasLength(32),
      );
      await cold.close();
    },
  );

  test(
    'cold single snapshot restore never hydrates an unrelated notebook',
    () async {
      final raw = _Reads();
      Future<PageBlockStore> blocks() =>
          PageBlockStore.open(raw, snapshots: AutomaticSnapshotPolicy.standard);
      final initial = await LibraryRepository.open(store: await blocks());
      await initial.saveNotebook(_note('a'));
      await initial.saveNotebook(_note('b'));
      final first = (await initial.noteSnapshots('a')).single;
      await initial.saveNotebook(
        _note('a').copyWith(pages: [NotePage(id: 'replacement')]),
      );
      await initial.close();
      final cold = await LibraryRepository.openCatalog(store: await blocks());
      await cold.restoreNoteSnapshot('a', first.id);
      expect(cold.notebook('b'), isNull);
      expect(cold.catalogEntry('b'), isNotNull);
      expect(cold.notebook('a')!.pages.first.id, 'a-first');
      expect(await cold.store.read('page/a/replacement'), isNull);
      expect((await cold.loadNotebook('b')).pages.length, 3);
      await cold.close();
    },
  );

  test(
    'cold integrity reports unreadable notebooks instead of throwing',
    () async {
      final raw = _Reads();
      await _seed(raw);
      final repo = await LibraryRepository.openCatalog(store: raw);
      raw.records.remove('page/b/b-second');
      final report = await repo.checkIntegrity();
      expect(report.checkedNotes, 2);
      expect(report.isValid, isFalse);
      expect(report.errors.single, contains('b'));
      expect(repo.notebook('b'), isNull);
      await repo.close();
    },
  );
}

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

Notebook _note({bool scratchpadMode = false}) => Notebook(
  id: 'note',
  title: 'Scratchpad storage',
  scratchpadMode: scratchpadMode,
  pages: [
    NotePage(id: 'page'),
    NotePage(id: 'tail', automaticBlank: true),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('missing field is ordinary and only true is serialized', () {
    final legacy = _note().toJson();
    expect(legacy.containsKey('scratchpadMode'), isFalse);
    expect(Notebook.fromJson(legacy).scratchpadMode, isFalse);
    final metadata = {
      ...legacy,
      'pageIds': ['page', 'tail'],
    };
    final entry = NotebookCatalogEntry(metadata, 1);
    expect(entry.scratchpadMode, isFalse);
    expect(entry.toMetadata().containsKey('scratchpadMode'), isFalse);
    final enabled = _note().copyWith(scratchpadMode: true);
    expect(Notebook.fromJson(enabled.toJson()).scratchpadMode, isTrue);
    expect(enabled.copyWith(title: 'Renamed').scratchpadMode, isTrue);
    expect(
      enabled
          .copyWith(scratchpadMode: false)
          .toJson()
          .containsKey('scratchpadMode'),
      isFalse,
    );
    final enabledEntry = entry.copyWith(scratchpadMode: true);
    expect(enabledEntry.toMetadata()['scratchpadMode'], isTrue);
    expect(enabledEntry.copyWith(title: 'Renamed').scratchpadMode, isTrue);
    expect(
      enabledEntry
          .copyWith(scratchpadMode: false)
          .toMetadata()
          .containsKey('scratchpadMode'),
      isFalse,
    );
  });

  for (final blocked in [false, true]) {
    test('cold catalog/save/copy preserve field (blocks=$blocked)', () async {
      final raw = MemoryKeyValueStore();
      Future<KeyValueStore> openStore() async =>
          blocked ? await PageBlockStore.open(raw) : raw;
      var repo = await LibraryRepository.open(store: await openStore());
      await repo.saveNotebook(_note());
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: await openStore());
      expect(repo.catalogEntry('note')!.scratchpadMode, isFalse);
      expect(repo.catalogEntry('note')!.visiblePageCount, 1);
      final legacy = await repo.loadNotebook('note');
      expect(legacy.scratchpadMode, isFalse);
      await repo.saveNotebook(legacy.copyWith(scratchpadMode: true));
      expect(repo.catalogEntry('note')!.visiblePageCount, 2);
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: await openStore());
      expect(repo.catalogEntry('note')!.scratchpadMode, isTrue);
      expect(repo.catalogEntry('note')!.visiblePageCount, 2);
      await repo.renameNotebook('note', 'Renamed');
      expect((await repo.loadNotebook('note')).scratchpadMode, isTrue);
      final copy = await repo.copyNotebook('note');
      expect(copy.scratchpadMode, isTrue);
      await repo.saveNotebook(copy.copyWith(scratchpadMode: false));
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: await openStore());
      expect(repo.catalogEntry('note')!.scratchpadMode, isTrue);
      expect(repo.catalogEntry(copy.id)!.scratchpadMode, isFalse);
      expect(repo.catalogEntry(copy.id)!.visiblePageCount, 1);
      expect((await repo.loadNotebook(copy.id)).scratchpadMode, isFalse);
      await repo.close();
    });
  }

  test('native archive and merged/replaced backups retain the field', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final source = _note(scratchpadMode: true);
    await repo.saveNotebook(source);
    final archive = await repo.exportNotebookSnapshot(source);
    final imported = await repo.importNative(archive);
    expect(imported.scratchpadMode, isTrue);
    final backup = await repo.exportBackup();
    for (final replace in [false, true]) {
      final raw = MemoryKeyValueStore();
      var restored = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      await restored.restoreBackup(backup, replace: replace);
      expect(restored.catalogEntries, hasLength(2));
      expect(restored.catalogEntries.every((e) => e.scratchpadMode), isTrue);
      expect(
        restored.catalogEntries.every((e) => e.visiblePageCount == 2),
        isTrue,
      );
      await restored.close();
      restored = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(raw),
      );
      for (final entry in restored.catalogEntries) {
        expect((await restored.loadNotebook(entry.id)).scratchpadMode, isTrue);
      }
      await restored.close();
    }
  });

  for (final historicalMode in [false, true]) {
    test(
      'cold whole snapshot restore uses historical mode $historicalMode',
      () async {
        final raw = MemoryKeyValueStore();
        Future<PageBlockStore> openStore() => PageBlockStore.open(
          raw,
          snapshots: AutomaticSnapshotPolicy.standard,
        );
        var repo = await LibraryRepository.open(store: await openStore());
        final original = _note(scratchpadMode: historicalMode);
        await repo.saveNotebook(original);
        final historical = (await repo.noteSnapshots(original.id)).single;
        await repo.saveNotebook(
          original.copyWith(scratchpadMode: !historicalMode),
        );
        await repo.close();
        repo = await LibraryRepository.openCatalog(store: await openStore());
        final result = await repo.restoreNoteSnapshot(
          original.id,
          historical.id,
        );
        expect(repo.catalogEntry(original.id)!.scratchpadMode, historicalMode);
        expect(
          (await repo.loadNotebook(original.id)).scratchpadMode,
          historicalMode,
        );
        await repo.undoNoteSnapshotRestore(result);
        expect(
          (await repo.loadNotebook(original.id)).scratchpadMode,
          !historicalMode,
        );
        await repo.close();
      },
    );
  }

  test('sync projection and object delta retain notebook metadata', () {
    NoteSyncProjection project(bool enabled) => NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [_note(scratchpadMode: enabled)],
        folders: const [],
        settings: const {},
        assets: const {},
        assetBytes: const {},
      ),
    );
    final base = project(false);
    final next = project(true);
    final received = NoteSyncProjection.fromRecords(
      noteId: next.noteId,
      records: next.records,
      attachments: next.attachments,
    );
    expect(received.toSnapshot().notebooks.single.scratchpadMode, isTrue);
    final delta = NoteSyncDelta.between(base, next);
    expect(delta.upserts.keys.single.kind, NoteSyncRecordKind.notebook);
    expect(
      delta.materialize(base).toSnapshot().notebooks.single.scratchpadMode,
      isTrue,
    );
    expect(
      NoteSyncDelta.between(
        next,
        base,
      ).materialize(next).toSnapshot().notebooks.single.scratchpadMode,
      isFalse,
    );
  });
}

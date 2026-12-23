import 'dart:io';

import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/data/opt_in_indexeddb_snapshot_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/experiments/incremental_object_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  late Directory dir;
  setUp(() async {
    await Directory('build').create(recursive: true);
    dir = await Directory('build').createTemp('typed-object-repo-');
  });
  tearDown(() async => dir.delete(recursive: true));
  Future<void> seed() async {
    final repo = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    await repo.saveNotebook(
      Notebook(
        id: 'n',
        title: 'original',
        pages: [
          NotePage(
            id: 'p',
            objects: [
              for (var i = 0; i < 100; i++)
                NoteObject(
                  id: 'o$i',
                  type: ObjectType.ink,
                  points: [
                    for (var j = 0; j < 50; j++)
                      InkPoint(j + .125, i + .875, pressure: .625),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
    await repo.close();
  }

  Future<(LibraryRepository, IncrementalObjectStore)> open() async {
    final store = await IncrementalObjectStore.open(
      await FileKeyValueStore.open(dir),
      enableExperimentalWrites: true,
    );
    return (await LibraryRepository.open(store: store), store);
  }

  test(
    'real repository hot append reaches typed store without full-page encoding',
    () async {
      await seed();
      final (repo, store) = await open();
      var note = repo.notebook('n')!;
      note = note.copyWith(pages: [note.pages.first.copyWith(width: 777)]);
      await repo.saveNotebook(note);
      expect(store.lastEncodedObjects, 100);
      final fresh = NoteObject(
        id: 'fresh',
        type: ObjectType.ink,
        points: [const InkPoint(3.125, 4.875, pressure: .625)],
      );
      note = note.copyWith(
        pages: [
          note.pages.first.copyWith(
            objects: [...note.pages.first.objects, fresh],
          ),
        ],
      );
      await repo.saveNotebook(note);
      expect(store.lastEncodedObjects, 1);
      expect(store.lastWrittenObjectRecords, 1);
      expect(
        store.lastSubmittedBytes,
        lessThan(encodeJson(note.pages.first.toJson()).length ~/ 4),
      );
      note = note.copyWith(
        pages: [
          note.pages.first.copyWith(
            objects: note.pages.first.objects.reversed.skip(1).toList(),
          ),
        ],
      );
      await repo.saveNotebook(note);
      expect(store.lastEncodedObjects, 0);
      expect(store.lastWrittenObjectRecords, 0);
      final expected = note.toJson();
      await repo.close();
      final (reopened, _) = await open();
      expect(reopened.notebook('n')!.toJson(), expected);
      await reopened.close();
    },
  );
  test('real oversized backup replacement rejects with old library and restore epoch intact', () async {
    await seed();
    final (repo, store) = await open();
    final before = repo.notebook('n')!.toJson();
    final oldCatalog = await store.read('catalog');
    final epoch = repo.restoreEpoch;
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    await source.saveNotebook(
      Notebook(
        id: 'too-many',
        title: '129 pages',
        pages: [for (var i = 0; i < 129; i++) NotePage(id: 'p$i')],
      ),
    );
    final backup = await source.exportBackup();
    await expectLater(
      repo.restoreBackup(backup, replace: true),
      throwsFormatException,
    );
    expect(repo.notebook('n')!.toJson(), before);
    expect(repo.notebooks.length, 1);
    expect(repo.restoreEpoch, epoch);
    expect(repo.hasRecoveryBackup, isFalse);
    expect(await store.read('catalog'), oldCatalog);
    final fresh = await FileKeyValueStore.open(dir);
    expect(await fresh.read('catalog'), oldCatalog);
    await fresh.close();
    await repo.close();
    await source.close();
  });
  test('real oversized object backup rejects before any publication', () async {
    await seed();
    final (repo, store) = await open();
    final before = repo.notebook('n')!.toJson();
    final oldCatalog = await store.read('catalog');
    final epoch = repo.restoreEpoch;
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    await source.saveNotebook(
      Notebook(
        id: 'huge',
        title: 'huge synthetic',
        pages: [
          NotePage(
            id: 'p',
            objects: [
              for (var i = 0; i < 20001; i++)
                NoteObject(id: 'o$i', type: ObjectType.text, text: 'x'),
            ],
          ),
        ],
      ),
    );
    final archive = await source.exportBackup();
    await expectLater(
      repo.restoreBackup(archive, replace: true),
      throwsA(isA<FormatException>()),
    );
    expect(repo.notebook('n')!.toJson(), before);
    expect(repo.notebook('huge'), isNull);
    expect(repo.restoreEpoch, epoch);
    expect(await store.read('catalog'), oldCatalog);
    final fresh = await FileKeyValueStore.open(dir);
    expect(await fresh.read('catalog'), oldCatalog);
    await fresh.close();
    await source.close();
    await repo.close();
  });
  test('real failed typed save retries the same new identity without cache or data loss', () async {
    await seed();
    final (repo, store) = await open();
    var note = repo.notebook('n')!;
    note = note.copyWith(pages: [note.pages.first.copyWith(width: 777)]);
    await repo.saveNotebook(note);
    final beforeCache = store.cacheEntryCount;
    final before = note.toJson();
    final fresh = NoteObject(
      id: 'retry',
      type: ObjectType.text,
      text: 'same identity',
    );
    final changed = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [...note.pages.first.objects, fresh],
        ),
      ],
    );
    await Directory('${dir.path}/index.json.pending').create();
    await expectLater(
      repo.saveNotebook(changed),
      throwsA(isA<FileSystemException>()),
    );
    expect(repo.notebook('n')!.toJson(), before);
    expect(store.cacheEntryCount, beforeCache);
    await Directory('${dir.path}/index.json.pending').delete();
    await repo.saveNotebook(changed);
    expect(store.lastEncodedObjects, 1);
    expect((await repo.checkIntegrity()).errors, isEmpty);
    await repo.close();
  });
  test('typed real repository composes with actual IndexedDB transaction snapshot layer', () async {
    final factory = newIdbFactoryMemory();
    Future<Database> db() => factory.open(
      'typed-composition',
      version: 1,
      onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
    );
    final seed = await LibraryRepository.open(
      store: await OptInIndexedDbSnapshotStore.open(await db()),
    );
    final original = await seed.createNotebook('typed idb');
    await seed.close();
    final store = await IncrementalObjectStore.open(
      await OptInIndexedDbSnapshotStore.open(await db()),
      enableExperimentalWrites: true,
    );
    final repo = await LibraryRepository.open(store: store);
    var note = repo.notebook(original.id)!;
    note = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'first',
              type: ObjectType.ink,
              points: [const InkPoint(1.125, 2.875, pressure: .625)],
            ),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    expect(store.lastEncodedObjects, 1);
    note = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            ...note.pages.first.objects,
            NoteObject(
              id: 'second',
              type: ObjectType.text,
              text: 'unchanged first',
            ),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    expect(store.lastEncodedObjects, 1);
    final archive = await repo.exportBackup();
    final restored = await LibraryRepository.open(store: MemoryKeyValueStore());
    await restored.restoreBackup(archive, replace: true);
    expect(restored.notebook(note.id)!.toJson(), note.toJson());
    await repo.close();
    final reopenedStore = await IncrementalObjectStore.open(
      await OptInIndexedDbSnapshotStore.open(await db()),
      enableExperimentalWrites: true,
    );
    final reopened = await LibraryRepository.open(store: reopenedStore);
    expect(reopened.notebook(note.id)!.toJson(), note.toJson());
    await reopened.close();
    await restored.close();
  });
}

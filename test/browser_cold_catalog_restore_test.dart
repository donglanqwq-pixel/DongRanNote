@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/idb_transaction_done_web.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'malformed IndexedDB reading position does not block notebook open',
    () async {
      final name =
          'reading-position-test-${DateTime.now().microsecondsSinceEpoch}';
      Future<Database> connect() => idbFactoryBrowser.open(
        name,
        version: 1,
        onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
      );
      Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          IndexedDbKeyValueStore(await connect()),
        ),
      );
      final note = Notebook(
        id: 'note',
        title: 'valid',
        pages: [
          NotePage(id: 'first'),
          NotePage(id: 'second'),
        ],
      );
      const key = 'navigation/last-page/note';
      addTearDown(() => idbFactoryBrowser.deleteDatabase(name));
      final seed = await open();
      try {
        await seed.saveNotebook(note);
        await seed.rememberNotebookPage(note.id, 'second');
      } finally {
        await seed.close();
      }

      final raw = await connect();
      try {
        final tx = raw.transaction('records', idbModeReadWrite);
        final done = idbTransactionDone(tx);
        await tx.objectStore('records').put('not a byte array', key);
        await done;
      } finally {
        raw.close();
      }

      final reader = await open();
      try {
        await expectLater(reader.store.read(key), throwsFormatException);
        expect((await reader.openNotebookPage(note.id)).initialPageId, 'first');
        expect((await reader.loadNotebook(note.id)).toJson(), note.toJson());
        await reader.rememberNotebookPage(note.id, 'second');
        expect(
          (await reader.openNotebookPage(note.id)).initialPageId,
          'second',
        );
      } finally {
        await reader.close();
      }
    },
  );

  test('snapshot root reuse persists after cold IndexedDB reopen', () async {
    final name = 'snapshot-root-test-${DateTime.now().microsecondsSinceEpoch}';
    addTearDown(() => idbFactoryBrowser.deleteDatabase(name));
    var now = DateTime.utc(2026, 11, 18);
    Future<LibraryRepository> open() async {
      final db = await idbFactoryBrowser.open(
        name,
        version: 1,
        onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
      );
      return LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          IndexedDbKeyValueStore(db),
          snapshots: AutomaticSnapshotPolicy.standard,
          now: () => now,
        ),
      );
    }

    final note = Notebook(
      id: 'note',
      title: 'original',
      pages: [
        NotePage(
          id: 'first',
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              points: const [
                InkPoint(
                  1,
                  2,
                  time: 3,
                  pressure: .5,
                  tilt: .2,
                  orientation: -.2,
                ),
                InkPoint(
                  4,
                  5,
                  time: 6,
                  pressure: .7,
                  tilt: .3,
                  orientation: .8,
                ),
              ],
            ),
          ],
        ),
        NotePage(id: 'second'),
      ],
    );
    final seed = await open();
    late NoteSnapshotInfo original;
    try {
      await seed.saveNotebook(note);
      original = (await seed.noteSnapshots(note.id)).single;
      now = now.add(const Duration(minutes: 1));
      await seed.saveNotebook(
        note.copyWith(
          title: 'current',
          pages: [
            note.pages.first.copyWith(label: 'keep protected'),
            note.pages.last,
          ],
        ),
      );
    } finally {
      await seed.close();
    }
    final reader = await open();
    try {
      await reader.restoreNoteSnapshot(note.id, original.id);
    } finally {
      await reader.close();
    }
    final reopened = await open();
    try {
      final current = await reopened.loadNotebook(note.id);
      expect(current.title, 'original');
      expect(
        current.pages.map((p) => p.toJson()),
        note.pages.map((p) => p.toJson()),
      );
      final protected = (await reopened.noteSnapshots(note.id)).first;
      now = now.add(const Duration(minutes: 1));
      await reopened.restoreNoteSnapshot(note.id, protected.id);
      expect((await reopened.loadNotebook(note.id)).title, 'current');
      expect(
        (await reopened.loadNotebook(note.id)).pages.first.label,
        'keep protected',
      );
      expect((await reopened.checkIntegrity()).isValid, isTrue);
    } finally {
      await reopened.close();
    }
  });

  test(
    'cold IndexedDB directory, confirmed backup and recycle-bin restore',
    () async {
      final name = 'cold-catalog-test-${DateTime.now().microsecondsSinceEpoch}';
      var now = DateTime.utc(2026, 11, 1);
      Future<LibraryRepository> open() async {
        final db = await idbFactoryBrowser.open(
          name,
          version: 1,
          onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
        );
        return LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            IndexedDbKeyValueStore(db),
            snapshots: AutomaticSnapshotPolicy.standard,
            now: () => now,
          ),
        );
      }

      var repo = await open();
      try {
        final a = await repo.createNotebook('first');
        final backup = await repo.exportBackup();
        await repo.createNotebook('second');
        await repo.trashNotebooks([a.id]);
        await repo.close();
        now = now.add(const Duration(hours: 1));
        repo = await open();
        expect(repo.notebooks, isEmpty);
        expect(repo.hasRecoveryBackup, isFalse);
        await repo.restoreNotebooks([a.id]);
        expect(repo.catalogEntry(a.id)!.deletedAt, isNull);
        expect(repo.notebooks, isEmpty);
        final verified = await repo.prepareBackup(backup);
        await repo.restorePreparedBackups([verified]);
        expect(repo.notebooks, hasLength(1));
        expect(repo.catalogEntries, hasLength(3));
        await repo.restorePreparedBackups([verified], replace: true);
        await repo.close();
        repo = await open();
        expect(repo.hasRecoveryBackup, isTrue);
        await repo.restorePreviousBackup();
        expect(repo.catalogEntries, hasLength(3));
        expect((await repo.checkIntegrity()).isValid, isTrue);
      } finally {
        await repo.close();
        await idbFactoryBrowser.deleteDatabase(name);
      }
    },
  );
}

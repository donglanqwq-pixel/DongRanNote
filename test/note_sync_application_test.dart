import 'dart:typed_data';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Notebook note(String title) => Notebook(
  id: 'note',
  title: title,
  pages: [
    NotePage(
      id: 'page',
      objects: [NoteObject(id: 'text', type: ObjectType.text, text: title)],
    ),
  ],
);

LibrarySnapshot snapshot(Notebook value) => LibrarySnapshot(
  notebooks: [value],
  folders: const [],
  settings: const {},
  assets: const {},
  assetBytes: const {},
);

NoteSyncCommitReceipt receipt(
  String epoch, {
  String batch = 'batch',
  int digest = 1,
}) => NoteSyncCommitReceipt(
  key: NoteSyncCommitKey(
    applicationId: 'com.donglan.dongrannote',
    spaceId: 'space',
    replicaId: 'receiver',
    businessEpoch: epoch,
    sourceReplicaId: 'sender',
    batchId: batch,
    contentDigest: Uint8List.fromList(List.filled(32, digest)),
  ),
  receipt: Uint8List.fromList([9, 0, 255]),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native file transactions retain business content and original receipt across reopen and restore', () async {
    final root = Directory('build/tool-temp').absolute;
    await root.create(recursive: true);
    final directory = await root.createTemp('note-sync-application-');
    addTearDown(() async {
      if (directory.parent.path != root.path) {
        throw StateError('Unexpected test root');
      }
      await directory.delete(recursive: true);
    });
    Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(directory),
        snapshots: AutomaticSnapshotPolicy.standard,
      ),
    );
    var repo = await open();
    try {
      await repo.saveNotebook(note('before synchronization'));
      final backup = await repo.exportBackup();
      final epoch = await repo.syncBusinessEpoch();
      final result = receipt(epoch);
      final read = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      await repo.commitSyncApplication(
        noteId: 'note',
        result: result,
        expectedRestoreEpoch: repo.restoreEpoch,
        localRead: read,
        snapshot: snapshot(note('synchronized content')),
        syncRecords: {
          'sync/history/revision': Uint8List.fromList([7, 0, 255]),
        },
      );
      await repo.close();
      repo = await open();
      expect(
        repo.notebooks,
        isEmpty,
        reason: 'Reopen uses the real cold catalog',
      );
      expect((await repo.loadNotebook('note')).title, 'synchronized content');
      expect(
        (await repo.lookupSyncApplication(result.key))!.toJson(),
        result.toJson(),
      );
      expect(await repo.store.read('sync/history/revision'), [7, 0, 255]);
      expect(await repo.syncBusinessEpoch(), epoch);
      await repo.restoreBackup(backup, replace: true);
      final restoredEpoch = await repo.syncBusinessEpoch();
      expect(restoredEpoch, isNot(epoch));
      await repo.close();
      repo = await open();
      expect((await repo.loadNotebook('note')).title, 'before synchronization');
      expect(await repo.syncBusinessEpoch(), restoredEpoch);
      expect(
        (await repo.lookupSyncApplication(result.key))!.toJson(),
        result.toJson(),
      );
      expect(await repo.store.read('sync/history/revision'), [7, 0, 255]);
    } finally {
      await repo.close();
    }
  });

  test(
    'content and full application receipt publish once or neither publishes',
    () async {
      final store = MemoryKeyValueStore();
      var repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(note('local'));
      final epoch = await repo.syncBusinessEpoch();
      final read = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      final result = receipt(epoch);
      Future<NoteSyncCommitReceipt> apply() => repo.commitSyncApplication(
        noteId: 'note',
        result: result,
        expectedRestoreEpoch: repo.restoreEpoch,
        localRead: read,
        snapshot: snapshot(note('remote')),
        syncRecords: {
          'sync/history/revision': Uint8List.fromList([1, 2, 3]),
        },
      );
      store.failNextCommit = true;
      await expectLater(apply(), throwsStateError);
      expect(repo.notebook('note')!.title, 'local');
      expect(await repo.lookupSyncApplication(result.key), isNull);
      expect(await repo.store.read('sync/history/revision'), isNull);

      await apply();
      expect(repo.notebook('note')!.title, 'remote');
      final committedCount = store.commitCount;
      // A replay uses the original committed key even if the caller's epoch or
      // content differs; SDK verification must see that original conflict.
      final wrong = receipt('different-epoch', digest: 2);
      final original = await repo.commitSyncApplication(
        noteId: 'note',
        result: wrong,
        expectedRestoreEpoch: -1,
        localRead: null,
        snapshot: snapshot(note('must not overwrite')),
        syncRecords: const {},
      );
      expect(original.key.toJson(), result.key.toJson());
      expect(store.commitCount, committedCount);
      await repo.close();
      repo = await LibraryRepository.open(store: store);
      expect(await repo.syncBusinessEpoch(), epoch);
      expect(
        (await repo.lookupSyncApplication(wrong.key))!.key.toJson(),
        result.key.toJson(),
      );
      expect((await repo.loadNotebook('note')).title, 'remote');
      await repo.close();
    },
  );

  test(
    'stale preparation cannot commit and deletion keeps its original receipt',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final epoch = await repo.syncBusinessEpoch();
      await repo.saveNotebook(note('first'));
      final stale = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      await repo.saveNotebook(note('new local edit'));
      final result = receipt(epoch);
      await expectLater(
        repo.commitSyncApplication(
          noteId: 'note',
          result: result,
          expectedRestoreEpoch: repo.restoreEpoch,
          localRead: stale,
          snapshot: snapshot(note('remote')),
          syncRecords: const {},
        ),
        throwsA(isA<StoreConflictException>()),
      );
      expect(await repo.lookupSyncApplication(result.key), isNull);
      final current = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      await repo.markOpened('note');
      final latest = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      expect(current, isNotNull);
      await repo.commitSyncApplication(
        noteId: 'note',
        result: result,
        expectedRestoreEpoch: repo.restoreEpoch,
        localRead: latest,
        deleteNote: true,
        syncRecords: const {},
      );
      expect(repo.catalogEntry('note'), isNull);
      expect(
        (await repo.lookupSyncApplication(result.key))!.receipt,
        result.receipt,
      );
      final catalog = decodeJsonMap((await repo.store.read('catalog'))!);
      expect((catalog['recent'] as Map).containsKey('note'), isFalse);
      await repo.close();
    },
  );

  test('replacement restore changes business epoch and retains original replay facts', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveNotebook(note('backup'));
    final backup = await repo.exportBackup();
    final epoch = await repo.syncBusinessEpoch();
    final result = receipt(epoch);
    final read = await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    );
    await repo.commitSyncApplication(
      noteId: 'note',
      result: result,
      expectedRestoreEpoch: repo.restoreEpoch,
      localRead: read,
      snapshot: snapshot(note('remote')),
      syncRecords: const {},
    );
    await repo.restoreBackup(backup, replace: true);
    expect(await repo.syncBusinessEpoch(), isNot(epoch));
    expect((await repo.loadNotebook('note')).title, 'backup');
    expect(
      (await repo.lookupSyncApplication(result.key))!.key.toJson(),
      result.key.toJson(),
    );
    await repo.close();
  });
}

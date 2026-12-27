import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'note_sync_application_test.dart' as fixtures;

class _Snapshot extends MemoryKeyValueStore implements SnapshotKeyValueStore {
  final reads = <String>[];

  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    return super.read(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'listener checks the pinned epoch without reloading the catalog',
    () async {
      final raw = _Snapshot();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(fixtures.note('before'));
      final backup = await repo.exportBackup();
      final original = await repo.syncBusinessEpoch();
      raw.reads.clear();
      for (var i = 0; i < 3; i++) {
        final lease = await repo.acquireSyncEpochLease();
        lease.close();
        expect(lease.epoch, original);
      }
      expect(raw.reads, List.filled(3, 'sync/business-epoch-v1'));
      raw.reads.clear();
      expect(await repo.syncBusinessEpoch(), original);
      expect(raw.reads, ['sync/business-epoch-v1']);
      await repo.restoreBackup(backup, replace: true);
      final next = await repo.acquireSyncEpochLease();
      next.close();
      expect(next.epoch, isNot(original));
      expect(await repo.syncBusinessEpoch(), next.epoch);
    },
  );

  test(
    'pinned source preparation checks the catalog at capture, not per page',
    () async {
      final raw = _Snapshot();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      addTearDown(repo.close);
      await repo.saveNotebook(fixtures.note('saved'));
      await repo.syncBusinessEpoch();
      raw.reads.clear();
      await repo.captureSyncCatalog();
      expect(raw.reads, contains('catalog'));
      raw.reads.clear();
      final read = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      final projection = await repo.readSyncProjection(
        read!,
        shouldContinue: () => true,
      );
      expect(projection!.noteId, 'note');
      expect(raw.reads, isNot(contains('catalog')));
    },
  );

  Future<LibraryRepository> withExternalCatalogChange() async {
    final raw = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    addTearDown(repo.close);
    await repo.saveNotebook(fixtures.note('before'));
    await raw.commit({
      'catalog': encodeJson({'version': 1}),
    });
    return repo;
  }

  test(
    'mutable source checks the catalog before returning cached pages',
    () async {
      final repo = await withExternalCatalogChange();
      await expectLater(
        repo.readCommittedSyncNote('note', shouldContinue: () => true),
        throwsA(isA<StoreConflictException>()),
      );
    },
  );

  test(
    'a mutable backing must still detect a changed catalog before a lease',
    () async {
      final repo = await withExternalCatalogChange();
      await expectLater(
        repo.acquireSyncEpochLease(),
        throwsA(isA<StoreConflictException>()),
      );
      await expectLater(
        repo.syncBusinessEpoch(),
        throwsA(isA<StoreConflictException>()),
      );
    },
  );

  test('ordinary saves proceed while epoch lease is held', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final lease = await repo.acquireSyncEpochLease();
    try {
      await repo
          .saveNotebook(fixtures.note('saved during lease'))
          .timeout(const Duration(seconds: 2));
      expect(repo.notebook('note')!.title, 'saved during lease');
      expect(await repo.syncBusinessEpoch(), lease.epoch);
    } finally {
      lease.close();
      await repo.close();
    }
  });

  test(
    'replacement waits for all old leases and queues new leases behind it',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(fixtures.note('backup'));
      final backup = await repo.exportBackup();
      final first = await repo.acquireSyncEpochLease();
      final second = await repo.acquireSyncEpochLease();
      final oldEpoch = first.epoch;
      await repo.renameNotebook('note', 'before restore');
      final oldRestoreEpoch = repo.restoreEpoch;
      var restored = false, acquired = false;
      final restoring = repo.restoreBackup(backup, replace: true).then((_) {
        restored = true;
      });
      // restoreBackup enqueues its transaction synchronously before returning.
      final acquiring = repo.acquireSyncEpochLease().then((lease) {
        acquired = true;
        return lease;
      });
      NoteSyncEpochLease? next;
      try {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(restored, isFalse);
        expect(acquired, isFalse);
        expect(repo.restoreEpoch, oldRestoreEpoch);
        expect(
          decodeJsonMap((await store.read('sync/business-epoch-v1'))!)['epoch'],
          oldEpoch,
        );
        first.close();
        first.close();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          restored,
          isFalse,
          reason: 'Second lease still protects old epoch',
        );
        second.close();
        await restoring.timeout(const Duration(seconds: 3));
        next = await acquiring.timeout(const Duration(seconds: 3));
        expect(next.epoch, isNot(oldEpoch));
        expect(repo.restoreEpoch, oldRestoreEpoch + 1);
        expect(repo.notebook('note')!.title, 'backup');
      } finally {
        first.close();
        second.close();
        await restoring;
        next ??= await acquiring;
        next.close();
        next.close();
        await repo.close();
      }
    },
  );

  test(
    'failed replacement releases queue without corrupting lease accounting',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(fixtures.note('backup'));
      final backup = await repo.exportBackup();
      final lease = await repo.acquireSyncEpochLease();
      final oldEpoch = lease.epoch;
      store.failNextCommit = true;
      final failure = expectLater(
        repo.restoreBackup(backup, replace: true),
        throwsStateError,
      );
      final acquiring = repo.acquireSyncEpochLease();
      lease.close();
      lease.close();
      await failure;
      final next = await acquiring.timeout(const Duration(seconds: 3));
      try {
        expect(next.epoch, oldEpoch);
        expect(repo.restoreEpoch, 0);
      } finally {
        next.close();
        await repo.close();
      }
    },
  );
}

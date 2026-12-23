import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'note_sync_application_test.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

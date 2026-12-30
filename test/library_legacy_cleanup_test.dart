import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _CleanupStore extends MemoryKeyValueStore {
  int scans = 0;
  @override
  Future<List<String>> keys() {
    scans++;
    return super.keys();
  }

  final reads = <String>[];
  final deletionBatches = <Set<String>>[];

  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    return super.read(key);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await super.commit(writes, deletes: deletes);
    if (deletes.isNotEmpty) deletionBatches.add(Set.of(deletes));
  }
}

void main() {
  test(
    'idle cleanup removes only retired records in bounded batches',
    () async {
      final raw = _CleanupStore();
      final repo = await LibraryRepository.open(store: raw);
      final note = await repo.createNotebook('local note');
      await repo.trashNotebooks([note.id]);
      await repo.saveEraseTestBook(Uint8List.fromList([5, 6]));
      for (var i = 0; i < 75; i++) {
        raw.records['sync/revisions-v1/$i/body'] = Uint8List.fromList([i]);
      }
      raw.records['sync-other/local'] = Uint8List.fromList([7]);
      final retained = {
        for (final entry in raw.records.entries)
          if (!entry.key.startsWith('sync/')) entry.key: entry.value,
      };
      final revision = repo.committedCatalogRevision;
      raw.reads.clear();
      expect(repo.hasIdleWork, isTrue);
      await repo.prepareIdleStep(() => false);
      expect(raw.deletionBatches, isEmpty);
      while (repo.hasIdleWork) {
        await repo.prepareIdleStep(() => true);
      }
      expect(raw.deletionBatches.map((batch) => batch.length), [32, 32, 11]);
      expect(raw.reads.where((key) => key.startsWith('sync/')), isEmpty);
      expect(raw.records.keys, unorderedEquals(retained.keys));
      for (final entry in retained.entries) {
        expect(raw.records[entry.key], orderedEquals(entry.value));
      }
      expect(repo.committedCatalogRevision, revision);
      expect(repo.catalogEntry(note.id)!.deletedAt, isNotNull);
      await repo.close();
    },
  );

  test('cleanup failure leaves opening and local saving usable and retries on reopen', () async {
    final raw = _CleanupStore();
    raw.records['sync/business-epoch-v1'] = Uint8List.fromList([1]);
    final repo = await LibraryRepository.open(store: raw);
    raw.failNextCommit = true;
    await repo.prepareIdleStep(() => true);
    expect(raw.records.containsKey('sync/business-epoch-v1'), isTrue);
    expect(repo.recoveryWarning, contains('下次打开'));
    final note = await repo.createNotebook('saved after cleanup failure');
    await repo.close();
    final reopened = await LibraryRepository.open(store: raw);
    await reopened.prepareIdleStep(() => true);
    expect(raw.records.containsKey('sync/business-epoch-v1'), isFalse);
    expect(reopened.notebook(note.id)!.title, note.title);
    await reopened.close();
  });

  test(
    'cleanup keeps local snapshot media and backup recovery readable',
    () async {
      final raw = _CleanupStore();
      final blocks = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy(
          interval: const Duration(minutes: 15),
        ),
      );
      final repo = await LibraryRepository.open(store: blocks);
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3, 4]),
        filename: 'local.bin',
      );
      final note = Notebook(
        id: 'local',
        title: 'snapshot original',
        pages: [
          NotePage(
            id: 'page',
            background: PageBackground(
              kind: BackgroundKind.image,
              assetId: asset.id,
            ),
          ),
        ],
      );
      await repo.saveNotebook(note);
      final snapshot = (await repo.noteSnapshots(note.id)).last;
      final backup = await repo.exportBackup();
      await repo.restoreBackup(backup, replace: true);
      await blocks.commit({
        'sync/revisions-v1/old/asset/local': Uint8List.fromList([9]),
        'sync/applied-v1/old': Uint8List.fromList([8]),
      });
      raw.reads.clear();
      final scans = raw.scans;
      while (repo.hasIdleWork) {
        await repo.prepareIdleStep(() => true);
      }
      expect(raw.reads.where((key) => key.startsWith('sync/')), isEmpty);
      expect(raw.scans, scans, reason: 'reuse the block inventory');
      expect(raw.records.keys.where((key) => key.startsWith('sync/')), isEmpty);
      expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
      expect(
        (await repo.noteSnapshotPage(note.id, snapshot.id, 'page')).id,
        'page',
      );
      expect(await repo.noteSnapshotAsset(note.id, snapshot.id, asset.id), [
        1,
        2,
        3,
        4,
      ]);
      await repo.restorePreviousBackup();
      expect((await repo.loadNotebook(note.id)).title, 'snapshot original');
      await repo.close();
    },
  );
}

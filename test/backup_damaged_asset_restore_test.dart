import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Future<AssetRecord> seed(LibraryRepository repo) async {
  final asset = await repo.putAsset(
    Uint8List.fromList([1, 2, 3, 4]),
    filename: 'synthetic.png',
  );
  await repo.saveNotebook(
    Notebook(
      id: 'media-note',
      title: 'backup version',
      pages: [
        NotePage(
          id: 'page',
          objects: [
            NoteObject(id: 'image', type: ObjectType.image, assetId: asset.id),
          ],
        ),
      ],
    ),
  );
  return asset;
}

void main() {
  for (final blocks in [false, true]) {
    for (final damage in ['missing', 'wrong length', 'wrong digest']) {
      test(
        'replace repairs $damage asset, blocks=$blocks, and protects old library',
        () async {
          final raw = MemoryKeyValueStore();
          Future<LibraryRepository> open() async =>
              LibraryRepository.openCatalog(
                store: blocks ? await PageBlockStore.open(raw) : raw,
              );
          var repo = await open();
          final asset = await seed(repo);
          final backup = await repo.exportBackup();
          await repo.renameNotebook('media-note', 'local edits');
          final localOnly = await repo.createNotebook('local only');
          final oldNote = (await repo.loadNotebook('media-note')).toJson();
          await repo.close();
          final key = blocks
              ? '__dn_page_blocks_v1/asset/${asset.sha256}'
              : 'asset/${asset.id}';
          expect(raw.records.containsKey(key), isTrue);
          if (damage == 'missing') {
            raw.records.remove(key);
          } else {
            raw.records[key] = Uint8List.fromList(
              damage == 'wrong length' ? [9] : [9, 8, 7, 6],
            );
          }
          repo = await open();
          await expectLater(repo.exportBackup(), throwsFormatException);
          final epoch = repo.restoreEpoch;
          final before = {
            for (final e in raw.records.entries)
              e.key: Uint8List.fromList(e.value),
          };
          raw.failNextCommit = true;
          final prepared = await repo.prepareBackup(backup);
          await expectLater(
            repo.restorePreparedBackups([prepared], replace: true),
            throwsStateError,
          );
          expect(raw.records, before);
          expect(repo.catalogEntry(localOnly.id), isNotNull);
          expect((await repo.loadNotebook('media-note')).toJson(), oldNote);
          expect(repo.restoreEpoch, epoch);
          expect(repo.hasRecoveryBackup, isFalse);
          await repo.restorePreparedBackups([prepared], replace: true);
          expect(repo.restoreEpoch, epoch + 1);
          expect(repo.catalogEntry(localOnly.id), isNull);
          expect(repo.catalogEntry('media-note')!.title, 'backup version');
          expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
          final protected = const SafeArchiveCodec()
              .decode(raw.records['recovery/backup']!, expectBackup: true)
              .snapshot;
          expect(protected.notebooks.map((n) => n.id), contains(localOnly.id));
          expect(protected.assetBytes[asset.id], [1, 2, 3, 4]);
          await repo.close();
          repo = await open();
          // Rollback also uses its verified recovery archive when current media
          // has become unreadable after replacement.
          raw.records[key] = Uint8List.fromList([7]);
          await repo.restorePreviousBackup();
          expect((await repo.loadNotebook('media-note')).toJson(), oldNote);
          expect(repo.catalogEntry(localOnly.id), isNotNull);
          expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
          await repo.restorePreviousBackup();
          expect(repo.catalogEntry('media-note')!.title, 'backup version');
          expect(repo.catalogEntry(localOnly.id), isNull);
          await repo.close();
        },
      );
    }
  }

  test(
    'unmatched original and invalid input preserve every old record',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: raw);
      final asset = await seed(repo);
      final incoming = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      await incoming.createNotebook('unrelated');
      final backup = await incoming.exportBackup();
      raw.records['asset/${asset.id}'] = Uint8List.fromList([9]);
      final before = {
        for (final e in raw.records.entries) e.key: Uint8List.fromList(e.value),
      };
      await expectLater(
        repo.restoreBackup(backup, replace: true),
        throwsFormatException,
      );
      await expectLater(
        repo.restoreBackup(Uint8List(0), replace: true),
        throwsFormatException,
      );
      expect(raw.records, before);
      expect(repo.catalogEntry('media-note'), isNotNull);
      expect(repo.hasRecoveryBackup, isFalse);
      // Merge remains additive and does not discard the damaged local note.
      await repo.restoreBackup(backup);
      expect(repo.catalogEntries.length, 2);
      expect(repo.catalogEntry('media-note'), isNotNull);
      await incoming.close();
      await repo.close();
    },
  );

  test(
    'protection matches digest across IDs and all selected backups',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: raw);
      final asset = await seed(repo);
      const otherId = 'alternate-resource-id';
      final mediaBackup = const SafeArchiveCodec().encode(
        LibrarySnapshot(
          notebooks: [],
          folders: [],
          settings: {libraryBackgroundSettingKey: otherId},
          assets: {
            otherId: AssetRecord(
              id: otherId,
              filename: 'different-name.bin',
              mimeType: asset.mimeType,
              size: asset.size,
              sha256: asset.sha256,
            ),
          },
          assetBytes: {
            otherId: Uint8List.fromList([1, 2, 3, 4]),
          },
        ),
        backup: true,
      );
      final empty = await LibraryRepository.open(store: MemoryKeyValueStore());
      final emptyBackup = await empty.exportBackup();
      raw.records.remove('asset/${asset.id}');
      await repo.restoreBackupBatch([emptyBackup, mediaBackup], replace: true);
      final protected = const SafeArchiveCodec()
          .decode(raw.records['recovery/backup']!, expectBackup: true)
          .snapshot;
      expect(protected.assetBytes[asset.id], [1, 2, 3, 4]);
      await repo.restorePreviousBackup();
      expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
      expect(repo.catalogEntry('media-note'), isNotNull);
      await repo.close();
      await empty.close();
    },
  );

  test(
    'empty library protects damaged custom background from verified backup',
    () async {
      final raw = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: raw);
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3, 4]),
        filename: 'background.png',
      );
      await repo.saveSettings({libraryBackgroundSettingKey: asset.id});
      final backup = await repo.exportBackup();
      raw.records.remove('asset/${asset.id}');
      await repo.restoreBackup(backup, replace: true);
      expect(repo.catalogEntries, isEmpty);
      expect(repo.settings[libraryBackgroundSettingKey], asset.id);
      expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
      await repo.restorePreviousBackup();
      expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
      await repo.close();
    },
  );

  for (final missing in [false, true]) {
    test(
      'native file store restores ${missing ? 'missing' : 'corrupt'} original and reopens',
      () async {
        await Directory('build').create(recursive: true);
        final directory = await Directory('build')
            .createTemp('damaged-backup-');
        Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            await FileKeyValueStore.open(directory),
          ),
        );
        var repo = await open();
        try {
          final asset = await seed(repo);
          final backup = await repo.exportBackup();
          await repo.renameNotebook('media-note', 'protected local');
          await repo.close();
          final blob = File('${directory.path}/blobs/${asset.sha256}');
          expect(await blob.exists(), isTrue);
          if (missing) {
            await blob.rename('${blob.path}.isolated-missing');
          } else {
            await blob.writeAsBytes([9, 8, 7, 6], flush: true);
          }
          repo = await open();
          await expectLater(repo.exportBackup(), throwsFormatException);
          await repo.restoreBackup(backup, replace: true);
          await repo.close();
          repo = await open();
          expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
          await repo.restorePreviousBackup();
          expect(repo.catalogEntry('media-note')!.title, 'protected local');
          expect(await repo.readAsset(asset.id), [1, 2, 3, 4]);
        } finally {
          await repo.close();
          await directory.delete(recursive: true);
        }
      },
    );
  }
}

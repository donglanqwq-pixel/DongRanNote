import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_business_port.dart';

class _CountingStore extends MemoryKeyValueStore implements BatchKeyValueReader {
  int keyReads = 0;
  final batches = <List<String>>[];

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    final requested = keys.toList();
    batches.add(requested);
    return {for (final key in requested.reversed) key: await read(key)};
  }

  @override
  Future<List<String>> keys() {
    keyReads++;
    return super.keys();
  }
}

Future<
  ({
    Map<String, Map<String, String>> headsByEpoch,
    Set<String> retainedContentIds,
  })
>
_readOnWorker(SendPort port) => Isolate.run(() async {
  final client = await NoteSyncBusinessClient.connect(port);
  try {
    return await client.contentProtectionSnapshot();
  } finally {
    await client.close();
  }
});

void main() {
  test('recents and settings do not wake up full library publication', () async {
    final repo = await LibraryRepository.openCatalog(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final note = await repo.createNotebook('阅读');
    final source = repo.syncSourceRevision;
    final catalog = repo.committedCatalogRevision;
    await repo.markOpened(note.id);
    await repo.saveSettings({'leftHanded': true});
    expect(repo.committedCatalogRevision, greaterThan(catalog));
    expect(repo.syncSourceRevision, source);
    await repo.setFavorite(note.id, true);
    expect(repo.syncSourceRevision, greaterThan(source));
    final favorite = repo.syncSourceRevision;
    await repo.createFolder('新建目录');
    expect(repo.syncSourceRevision, greaterThan(favorite));
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('protection snapshot reads exact retained bodies and heads without writing; RPC borrows original writer', () async {
    final store = _CountingStore();
    final repo = await LibraryRepository.openCatalog(store: store);
    final business = NoteSyncBusiness(
      repository: repo,
      sdk: loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      ),
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    final epoch = await business.currentEpoch();
    final receipts = <NoteSyncCommitReceipt>[];
    for (var i = 1; i <= 2; i++) {
      final projection = NoteSyncProjection.fromSnapshot(
        LibrarySnapshot(
          notebooks: [
            Notebook(
              id: 'note',
              title: '版本$i',
              pages: [
                NotePage(
                  id: 'page',
                  objects: [
                    NoteObject(id: 'text', type: ObjectType.text, text: '正文$i'),
                  ],
                ),
              ],
            ),
          ],
          folders: const [],
          settings: const {},
          assets: const {},
          assetBytes: const {},
        ),
      );
      final key = NoteSyncCommitKey(
        applicationId: 'note-app',
        spaceId: 'space',
        replicaId: 'receiver',
        businessEpoch: epoch,
        sourceReplicaId: 'source',
        batchId: 'batch-$i',
        contentDigest: Uint8List.fromList(List.filled(32, i)),
      );
      await business.apply(
        NoteSyncIncomingBatch(
          key: key,
          sourceDeviceId: 'source-device',
          attachments: const {},
          payload: NoteLibrarySyncMessage(
            transactions: [
              NoteLibraryTransaction(
                id: 'transaction-$i',
                notebooks: [
                  NoteSyncMessage.snapshot(
                    projection: projection,
                    revisionId: 'note-$i',
                    version: {'source': i},
                    parents: [
                      if (i > 1) {'source': i - 1},
                    ],
                  ),
                ],
                folders: [
                  NoteFolderSyncMessage.upsert(
                    folder: NoteFolder(id: 'folder', name: '文件夹$i'),
                    revisionId: 'folder-$i',
                    version: {'source': i},
                    parents: [
                      if (i > 1) {'source': i - 1},
                    ],
                  ),
                ],
              ),
            ],
          ).encode(),
        ),
      );
      receipts.add((await business.lookup(key))!);
    }
    // These are not immutable sync bodies, even when they resemble a key.
    final hex = List.filled(64, 'a').join();
    // A retained head can belong to an earlier business epoch after restore.
    final folderHeadKey = store.records.keys.singleWhere(
      (key) => key.startsWith('sync/folder-heads-v1/'),
    );
    final folderHead = decodeJsonMap(store.records[folderHeadKey]!);
    folderHead['businessEpoch'] = 'earlier-epoch';
    await store.commit({
      folderHeadKey: encodeJson(folderHead),
      'user/original.md': Uint8List.fromList([1]),
      'asset/private-path': Uint8List.fromList([2]),
      'sync/revisions-v1/$hex/asset/private-path': Uint8List.fromList([3]),
      'sync/revisions-v1/short/body': Uint8List.fromList([4]),
      'sync/folder-revisions-v1/$hex/body/extra': Uint8List.fromList([5]),
    });
    final records = {
      for (final e in store.records.entries) e.key: Uint8List.fromList(e.value),
    };
    final revision = repo.committedCatalogRevision;
    final commits = store.commitCount;
    final reads = store.keyReads;
    store.batches.clear();
    final snapshot = await repo.readLibrarySyncProtectionSnapshot();
    expect(store.keyReads, reads + 1);
    expect(store.batches.single, unorderedEquals([
      folderHeadKey,
      records.keys.singleWhere((key) => key.startsWith('sync/heads-v1/')),
    ]));
    expect(snapshot.retainedContentIds, hasLength(4));
    expect(
      snapshot.retainedContentIds,
      containsAll({
        for (final receipt in receipts)
          ...(await business.revisionMetadata(receipt)).keys,
      }),
    );
    expect(snapshot.heads.notebooks['note']!.businessEpoch, epoch);
    expect(snapshot.heads.folders['folder']!.businessEpoch, 'earlier-epoch');
    expect(() => snapshot.retainedContentIds.clear(), throwsUnsupportedError);
    final value = await business.contentProtectionSnapshot();
    expect(value.headsByEpoch, {
      epoch: {'notebook/note': snapshot.heads.notebooks['note']!.contentId},
      'earlier-epoch': {
        'folder/folder': snapshot.heads.folders['folder']!.contentId,
      },
    });
    final port = NoteSyncBusinessPort(business);
    try {
      final remote = await _readOnWorker(port.sendPort);
      expect(remote.headsByEpoch, value.headsByEpoch);
      expect(remote.retainedContentIds, value.retainedContentIds);
    } finally {
      // This succeeds only after the worker released its original client.
      await port.close();
    }
    expect(repo.committedCatalogRevision, revision);
    expect(store.commitCount, commits);
    expect(store.records, records);
    expect((await repo.loadNotebook('note')).title, '版本2');
    for (final receipt in receipts) {
      expect((await business.lookup(receipt.key))!.toJson(), receipt.toJson());
    }
    await repo.close();
  }, skip: !Platform.isWindows);

  test(
    'snapshot validates the same head indexes as the existing head reader',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.openCatalog(store: store);
      try {
        await store.commit({
          'sync/heads-v1/not-the-digest': encodeJson({
            'schemaVersion': 1,
            'noteId': 'note',
            'businessEpoch': 'epoch',
            'contentId': 'note-revision-v1:${List.filled(64, 'a').join()}',
          }),
        });
        await expectLater(repo.readLibrarySyncHeads(), throwsFormatException);
        await expectLater(
          repo.readLibrarySyncProtectionSnapshot(),
          throwsFormatException,
        );
      } finally {
        await repo.close();
      }
    },
  );
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_metadata.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Note business applies snapshots, deltas and tombstones once and retains structured concurrency', () async {
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    final store = MemoryKeyValueStore();
    final receiver = await LibraryRepository.open(store: store);
    addTearDown(source.close);
    addTearDown(receiver.close);
    final asset = await source.putAsset(
      Uint8List.fromList([0, 1, 2, 255]),
      filename: 'fixture.bin',
    );
    final original = Notebook(
      id: 'note',
      title: '原稿',
      pages: [
        NotePage(
          id: 'page',
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.ink,
              points: [const InkPoint(12, 34, pressure: .75)],
            ),
            NoteObject(id: 'text', type: ObjectType.text, text: '第一版'),
            NoteObject(id: 'image', type: ObjectType.image, assetId: asset.id),
          ],
        ),
      ],
    );
    await source.saveNotebook(original);
    final first = NoteSyncProjection.fromSnapshot(
      (await source.readCommittedSyncSnapshot(
        'note',
        shouldContinue: () => true,
      ))!,
    );
    final changed = original.copyWith(
      title: '远端第二版',
      pages: [
        original.pages.single.copyWith(
          objects: [
            original.pages.single.objects[0],
            original.pages.single.objects[1].copyWith(text: '只改变这个文字对象'),
            original.pages.single.objects[2],
          ],
        ),
      ],
    );
    await source.saveNotebook(changed);
    final second = NoteSyncProjection.fromSnapshot(
      (await source.readCommittedSyncSnapshot(
        'note',
        shouldContinue: () => true,
      ))!,
    );
    final business = NoteSyncBusiness(
      repository: receiver,
      sdk: sdk,
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    var counter = 0;
    Future<NoteSyncCommitKey> apply(
      NoteSyncMessage message, {
      String? batchId,
    }) async {
      final key = NoteSyncCommitKey(
        applicationId: 'note-app',
        spaceId: 'space',
        replicaId: 'receiver',
        businessEpoch: await business.currentEpoch(),
        sourceReplicaId: 'source',
        batchId: batchId ?? 'batch-${++counter}',
        contentDigest: Uint8List.fromList(List.filled(32, counter)),
      );
      await business.apply(
        NoteSyncIncomingBatch(
          key: key,
          sourceDeviceId: 'source-device',
          payload: message.encode(),
          attachments: message.outgoingAttachments,
        ),
      );
      return key;
    }

    final r1 = NoteSyncMessage.snapshot(
      projection: first,
      revisionId: 'r1',
      version: {'source': 1},
    );
    final firstKey = await apply(r1);
    expect((await receiver.loadNotebook('note')).toJson(), original.toJson());
    expect(await receiver.readAsset(asset.id), [0, 1, 2, 255]);
    final originalReceipt = (await business.lookup(firstKey))!;
    final committed = store.commitCount;
    await business.apply(
      NoteSyncIncomingBatch(
        key: firstKey,
        sourceDeviceId: 'source-device',
        payload: r1.encode(),
        attachments: first.attachments,
      ),
    );
    expect(store.commitCount, committed);
    final native = nativeNoteSyncReceipt(originalReceipt);
    expect(noteSyncCommitKey(native.key).toJson(), firstKey.toJson());
    expect(native.receipt, originalReceipt.receipt);

    final r2 = NoteSyncMessage.delta(
      base: first,
      next: second,
      baseRevisionId: 'r1',
      baseVersion: {'source': 1},
      revisionId: 'r2',
      version: {'source': 2},
    );
    expect(r2.upserts.keys.any((key) => key.id == 'ink'), isFalse);
    final secondKey = await apply(r2);
    expect((await receiver.loadNotebook('note')).toJson(), changed.toJson());
    final currentObject = receiver.notebook('note');
    final metadataKey = await apply(
      NoteSyncMessage.snapshot(
        projection: second,
        revisionId: 'r2-metadata',
        version: {'source': 3},
        parents: [
          {'source': 2},
        ],
      ),
    );
    expect(
      identical(receiver.notebook('note'), currentObject),
      isTrue,
      reason: 'A metadata-only revision must preserve the active editor state',
    );
    expect(
      (await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'r1'),
      ))!.projection!.toSnapshot().notebooks.single.toJson(),
      original.toJson(),
    );

    final local = changed.copyWith(title: '保留这个本地原稿');
    await receiver.saveNotebook(local);
    final r3 = NoteSyncMessage.snapshot(
      projection: second,
      revisionId: 'r3',
      version: {'source': 4},
      parents: [
        {'source': 3},
      ],
    );
    final conflictKey = await apply(r3);
    final conflict = decodeJsonMap(
      (await business.lookup(conflictKey))!.receipt,
    );
    expect(conflict['outcome'], 'retainedConflict');
    expect((await receiver.loadNotebook('note')).title, '保留这个本地原稿');
    final localHead = (await receiver.syncHead('note'))!;
    final localBody = (await receiver.readSyncRevision(localHead.contentId))!;
    expect(localBody.message.version, {'source': 3, 'receiver': 1});
    expect(
      localBody.projection!.toSnapshot().notebooks.single.title,
      '保留这个本地原稿',
    );
    expect(
      await receiver.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'r3'),
      ),
      isNotNull,
    );
    expect(
      (conflict['revisionContentIds'] as List),
      contains(localHead.contentId),
    );

    final parent = Directory('build/tool-temp/verification/note-sync-business').absolute;
    await parent.create(recursive: true);
    final directory = await parent.createTemp('provider-');
    addTearDown(() async {
      if (directory.parent.path != parent.path) {
        throw StateError('Unexpected test root');
      }
      await directory.delete(recursive: true);
    });
    final custody = await Directory('${directory.path}/attachments').create();
    final options = NativeBatchOptions(
      databasePath: '${directory.path}/sync.sqlite',
      privateAttachmentRoot: custody.path,
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'receiver',
      maxRecordBytes: 8 * 1024 * 1024,
      maxAttachmentBytes: 16 * 1024 * 1024,
    );
    var nativeStore = sdk.openBatchStore(options);
    try {
      var metadata = NoteSyncMetadata(sdk: sdk, store: nativeStore);
      Future<NativeConflictRecord?> reconcile(NoteSyncCommitKey key) async {
        final actual = (await business.lookup(key))!;
        return metadata.reconcileBusinessReceipt(
          result: actual,
          revisions: await business.revisionMetadata(actual),
          catalogId: 'note-conflicts',
          traversalBudget: 64,
        );
      }

      for (final key in [firstKey, secondKey, metadataKey]) {
        expect(await reconcile(key), isNull);
      }
      expect(nativeStore.conflictsList('note-conflicts'), isNull);
      final indexed = (await reconcile(conflictKey))!;
      expect(indexed.metadata.state, NativeConflictState.open);
      expect(indexed.metadata.localRevision, localHead.contentId);
      expect(
        indexed.metadata.remoteRevision,
        NoteSyncRevision.contentIdFor('note', 'r3'),
      );
      expect(
        indexed.metadata.baseRevision,
        NoteSyncRevision.contentIdFor('note', 'r2-metadata'),
      );
      expect(indexed.metadata.sourceDevice, 'source-device');
      final sequence = nativeStore.metadataSequence;
      nativeStore.close();
      nativeStore = sdk.openBatchStore(options);
      metadata = NoteSyncMetadata(sdk: sdk, store: nativeStore);
      expect(
        (await reconcile(conflictKey))!.metadata.conflictId,
        indexed.metadata.conflictId,
      );
      expect(
        nativeStore.metadataSequence,
        sequence,
        reason: 'Receipt replay must not append another conflict',
      );
      expect(nativeStore.conflictsList('note-conflicts')!.conflicts.length, 1);
    } finally {
      nativeStore.close();
    }

    final missingBase = NoteSyncMessage.delta(
      base: first,
      next: second,
      baseRevisionId: 'missing',
      baseVersion: {'source': 9},
      revisionId: 'missing-base-delta',
      version: {'source': 10},
    );
    await expectLater(
      apply(missingBase),
      throwsA(isA<NoteSyncBaseMissingException>()),
    );
    expect((await receiver.syncHead('note'))!.contentId, localHead.contentId);

    final tombstone = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'deleted',
      version: {'source': 5, 'receiver': 1},
      parents: [localBody.message.version, r3.version],
    );
    final deleteKey = await apply(tombstone);
    expect(receiver.catalogEntry('note'), isNull);
    expect(
      decodeJsonMap((await business.lookup(deleteKey))!.receipt)['outcome'],
      'applied',
    );
    final staleKey = await apply(r1);
    expect(
      decodeJsonMap((await business.lookup(staleKey))!.receipt)['outcome'],
      'superseded',
    );
    expect(receiver.catalogEntry('note'), isNull);
    expect(
      (await receiver.readSyncRevision(
        (await receiver.syncHead('note'))!.contentId,
      ))!.deleted,
      isTrue,
    );
    final shared = await receiver.createFolder('本机已有的文件夹');
    final nested = NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [original.copyWith(id: 'new-note', folderId: shared.id)],
        folders: [shared.copyWith(name: '另一个来源的名称')],
        settings: const {},
        assets: first.toSnapshot().assets,
        assetBytes: first.attachments,
      ),
    );
    await expectLater(
      apply(
        NoteSyncMessage.snapshot(
          projection: nested,
          revisionId: 'nested',
          version: {'source': 1},
        ),
      ),
      throwsA(isA<StoreConflictException>()),
    );
    expect(receiver.catalogEntry('new-note'), isNull);
    expect(receiver.folders.single.name, '本机已有的文件夹');
  }, skip: !Platform.isWindows);
}

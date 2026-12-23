import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/folder_sync_revision.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_business_port.dart';

Future<void> _worker(
  (SendPort, SendPort, Uint8List, Uint8List, Map<String, Uint8List>) request,
) async {
  final (owner, events, payload, invalid, attachments) = request;
  final commands = ReceivePort();
  NoteSyncBusinessClient? client;
  NoteSyncEpochPin? pin;
  Object? failure;
  Map<String, Object?>? result;
  try {
    client = await NoteSyncBusinessClient.connect(owner);
    final before = await client.currentEpoch();
    final key = NoteSyncCommitKey(
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'receiver',
      businessEpoch: before,
      sourceReplicaId: 'source',
      batchId: 'original-batch',
      contentDigest: Uint8List(32),
    );
    await client.apply(
      NoteSyncIncomingBatch(
        key: key,
        sourceDeviceId: 'source-device',
        payload: payload,
        attachments: attachments,
      ),
    );
    final original = (await client.lookup(key))!;
    final refs = await client.revisionMetadata(original);
    final byVersion = await client.revisionMetadataForVersion('port-note', {
      'source': 1,
      'zero': 0,
    });
    final folderVersion = await client.revisionMetadataForObjectVersion(
      'folder/port-folder',
      {'source': 1, 'zero': 0},
    );
    final objectVersion = await client.revisionMetadataForObjectVersion(
      'notebook/port-note',
      {'source': 1},
    );
    var missingBase = false;
    try {
      await client.apply(
        NoteSyncIncomingBatch(
          key: NoteSyncCommitKey(
            applicationId: key.applicationId,
            spaceId: key.spaceId,
            replicaId: key.replicaId,
            businessEpoch: before,
            sourceReplicaId: 'source',
            batchId: 'missing-base',
            contentDigest: Uint8List.fromList(List.filled(32, 1)),
          ),
          sourceDeviceId: 'source-device',
          payload: invalid,
          attachments: const {},
        ),
      );
    } on NoteSyncBaseMissingException {
      missingBase = true;
    }
    pin = await client.acquireEpochPin();
    events.send({
      'phase': 'pinned',
      'epoch': pin.epoch,
      'client': client.clientId,
      'commands': commands.sendPort,
    });
    await commands.first;
    await pin.release();
    await pin.release();
    final after = await client.currentEpoch();
    final replay = (await client.lookup(key))!;
    result = {
      'phase': 'done',
      'before': before,
      'after': after,
      'refs': refs.length,
      'exactVersion': byVersion?.keys.single == refs.keys.single,
      'objectVersion': objectVersion?.keys.single == refs.keys.single,
      'folderVersion':
          folderVersion?.values.single.objectId == 'folder/port-folder',
      'missingBaseTyped': missingBase,
      'originalEpoch': replay.key.businessEpoch == before,
      'originalReceipt':
          encodeJson(replay.toJson()).toString() ==
          encodeJson(original.toJson()).toString(),
    };
  } catch (error) {
    failure = error;
  } finally {
    await pin?.release();
    await client?.close();
    commands.close();
  }
  events.send(
    failure == null
        ? result
        : {'phase': 'error', 'message': failure.toString()},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('SDK isolate uses the existing Note writer and releases epoch pins across a queued restore', () async {
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    final receiver = await LibraryRepository.open(store: MemoryKeyValueStore());
    final asset = await source.putAsset(
      Uint8List.fromList([0, 1, 2, 255]),
      filename: 'fixture.bin',
    );
    await source.saveNotebook(
      Notebook(
        id: 'port-note',
        title: '后台执行者的正文',
        pages: [
          NotePage(
            id: 'page',
            objects: [
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
              ),
            ],
          ),
        ],
      ),
    );
    final projection = NoteSyncProjection.fromSnapshot(
      (await source.readCommittedSyncSnapshot(
        'port-note',
        shouldContinue: () => true,
      ))!,
    );
    final payload = NoteSyncMessage.snapshot(
      projection: projection,
      revisionId: 'r1',
      version: {'source': 1},
    ).encode();
    final invalid = NoteSyncMessage.delta(
      base: projection,
      next: projection,
      baseRevisionId: 'missing',
      baseVersion: {'source': 9},
      revisionId: 'r2',
      version: {'source': 10},
    ).encode();
    final backup = await receiver.exportBackup();
    final business = NoteSyncBusiness(
      repository: receiver,
      sdk: sdk,
      replicaId: 'receiver',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    await receiver.saveSyncFolderRevision(
      update: NoteFolderSyncRevisionUpdate(
        revision: NoteFolderSyncRevision.fromMessage(
          NoteFolderSyncMessage.upsert(
            folder: const NoteFolder(id: 'port-folder', name: '历史目录'),
            revisionId: 'folder-r1',
            version: {'source': 1},
          ),
        ),
        expectedHead: null,
        selectHead: false,
      ),
      expectedBusinessEpoch: await business.currentEpoch(),
      expectedRestoreEpoch: receiver.restoreEpoch,
      expectedFolder: null,
    );
    final bridge = NoteSyncBusinessPort(business);
    final events = ReceivePort(), exited = ReceivePort();
    final iterator = StreamIterator<dynamic>(events);
    final worker = await Isolate.spawn(_worker, (
      bridge.sendPort,
      events.sendPort,
      payload,
      invalid,
      projection.attachments,
    ), onExit: exited.sendPort);
    int? client;
    try {
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 10)),
        isTrue,
      );
      final ready = iterator.current as Map;
      expect(ready['phase'], 'pinned', reason: ready.toString());
      client = ready['client'] as int;
      final epoch = ready['epoch'];
      expect(await receiver.readAsset(asset.id), [0, 1, 2, 255]);
      await receiver.saveNotebook(
        (await receiver.loadNotebook('port-note')).copyWith(title: '租约期间仍能保存'),
      );
      await expectLater(bridge.close(), throwsStateError);
      var restored = false;
      final restore = receiver
          .restoreBackup(backup, replace: true)
          .then((_) => restored = true);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(restored, isFalse);
      (ready['commands'] as SendPort).send('release');
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 10)),
        isTrue,
      );
      final done = iterator.current as Map;
      expect(done['phase'], 'done', reason: done.toString());
      await restore;
      expect(done['before'], epoch);
      expect(done['after'], isNot(epoch));
      expect(done['refs'], 1);
      expect(done['exactVersion'], isTrue);
      expect(done['objectVersion'], isTrue);
      expect(done['folderVersion'], isTrue);
      expect(done['missingBaseTyped'], isTrue);
      expect(done['originalEpoch'], isTrue);
      expect(done['originalReceipt'], isTrue);
      expect(receiver.catalogEntry('port-note'), isNull);
      await exited.first.timeout(const Duration(seconds: 10));
    } finally {
      // Only this test's worker is stopped; no native SDK call runs in it.
      worker.kill();
      if (client != null) bridge.releaseExitedWorker(client);
      await iterator.cancel();
      events.close();
      exited.close();
      await bridge.close();
      await receiver.close();
      await source.close();
    }
  }, skip: !Platform.isWindows);
}

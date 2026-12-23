import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_metadata.dart';

Future<Map<String, Object?>> _accept(
  (String, String, NoteSyncPreparedOutgoing) input,
) async {
  final (dll, root, prepared) = input;
  final sdk = loadNoteSyncSdk(packagedLibraryPath: dll);
  final custody = await Directory('$root/custody').create(recursive: true);
  final staging = await Directory('$root/staging').create(recursive: true);
  final store = sdk.openBatchStore(
    NativeBatchOptions(
      databasePath: '$root/sdk.sqlite',
      privateAttachmentRoot: custody.path,
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'sender',
      maxRecordBytes: 8 * 1024 * 1024,
      maxAttachmentBytes: 16 * 1024 * 1024,
    ),
  );
  try {
    final batchId = '${prepared.revision.contentId}:target';
    final alreadyAccepted = store.reconcile(batchId);
    if (!alreadyAccepted) {
      // A prior local body can survive a failed SDK acceptance. Record its
      // reference from the already-owned preparation, without another Note RPC.
      if (prepared.previous case final previous?) {
        store.revisionRecord(
          nativeNoteRevisionMetadata([previous]).values.single,
          expectedSequence: store.metadataSequence,
        );
      }
      final message = prepared.message(targetHasPrevious: false);
      final attachments = <NativeBatchAttachment>[];
      for (final entry in message.outgoingAttachments.entries) {
        final file = File('${staging.path}/${entry.key}');
        await file.writeAsBytes(entry.value, flush: true);
        attachments.add(
          NativeBatchAttachment(
            attachmentId: entry.key,
            absolutePath: file.absolute.path,
            byteLength: entry.value.length,
          ),
        );
      }
      NoteSyncMetadata(sdk: sdk, store: store).submit(
        message: message,
        contentId: prepared.revision.deleted
            ? null
            : prepared.revision.contentId,
        batchId: batchId,
        targetDeviceIds: ['target'],
        attachments: attachments,
        expectedSequence: store.metadataSequence,
      );
      for (final attachment in attachments) {
        await File(attachment.absolutePath).delete();
      }
    }
    final tasks = await NoteSyncMetadata(
      sdk: sdk,
      store: store,
    ).recoverOutbound(scanLimit: 1).toList();
    return {
      'alreadyAccepted': alreadyAccepted,
      'batch': batchId,
      'sequence': store.metadataSequence,
      'stage': store.progress(batchId, 'target')!.stage.name,
      'tasks': tasks.length,
      'missingParents': store
          .revisionMissingParents(NoteSyncMetadata.objectId('note'))
          .length,
    };
  } finally {
    store.close();
  }
}

// A top-level spawn avoids capturing the repository/native library in a closure.
Future<void> _worker(
  (SendPort, String, String, NoteSyncPreparedOutgoing) input,
) async {
  final (reply, dll, root, prepared) = input;
  try {
    reply.send(await _accept((dll, root, prepared)));
  } catch (error) {
    reply.send({'error': error.toString()});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('provider preparation survives failed acceptance and resumes the original native outbox declaration', () async {
    final parent = Directory('build/tool-temp/verification/note-sync-outgoing').absolute;
    await parent.create(recursive: true);
    final root = await parent.createTemp('provider-');
    addTearDown(() async {
      if (root.parent.path != parent.path) {
        throw StateError('Unexpected test root');
      }
      await root.delete(recursive: true);
    });
    final dll = File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
        .absolute
        .path;
    final sdk = loadNoteSyncSdk(packagedLibraryPath: dll);
    Future<LibraryRepository> open() async => LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/note')),
      ),
    );
    var repo = await open();
    NoteSyncBusiness owner() => NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'sender',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    Future<Map> accept(NoteSyncPreparedOutgoing prepared) async {
      final result = ReceivePort(), exit = ReceivePort();
      await Isolate.spawn(_worker, (
        result.sendPort,
        dll,
        root.path,
        prepared,
      ), onExit: exit.sendPort);
      try {
        final value =
            await result.first.timeout(const Duration(seconds: 10)) as Map;
        await exit.first.timeout(const Duration(seconds: 10));
        if (value['error'] != null) throw StateError(value['error'] as String);
        return value;
      } finally {
        result.close();
        exit.close();
      }
    }

    try {
      final asset = await repo.putAsset(
        Uint8List.fromList([0, 128, 255]),
        filename: 'fixture.bin',
      );
      await repo.saveNotebook(
        Notebook(
          id: 'note',
          title: '第一版',
          pages: [
            NotePage(
              id: 'page',
              objects: [
                NoteObject(
                  id: 'ink',
                  type: ObjectType.ink,
                  points: [const InkPoint(10, 20, pressure: .8)],
                ),
                NoteObject(id: 'text', type: ObjectType.text, text: '文字'),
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
      await expectLater(
        owner().withPreparedOutgoing<void>(
          'note',
          (_) async => throw StateError('SDK unavailable'),
        ),
        throwsStateError,
      );
      final first = (await repo.readSyncRevision(
        (await repo.syncHead('note'))!.contentId,
      ))!;
      expect(first.message.version, {'sender': 1});
      await repo.saveNotebook(
        (await repo.loadNotebook('note')).copyWith(title: '第二版'),
      );
      final accepted = await owner().withPreparedOutgoing('note', (
        prepared,
      ) async {
        expect(prepared.revision.message.version, {'sender': 2});
        expect(prepared.previous!.contentId, first.contentId);
        final delta = prepared.message(targetHasPrevious: true);
        expect(delta.kind, NoteSyncMessageKind.delta);
        expect(delta.upserts.keys.any((key) => key.id == 'ink'), isFalse);
        return accept(prepared);
      });
      expect(accepted['alreadyAccepted'], isFalse);
      expect(accepted['stage'], 'queued');
      expect(accepted['missingParents'], 0);
      final head = (await repo.syncHead('note'))!.contentId;
      await repo.close();
      repo = await open();
      expect((await repo.syncHead('note'))!.contentId, head);
      expect(
        (await repo.readSyncRevisionVersion('note', {'sender': 1}))!.contentId,
        first.contentId,
      );
      final resumed = await owner().withPreparedOutgoing('note', accept);
      expect(resumed['alreadyAccepted'], isTrue);
      expect(resumed['batch'], accepted['batch']);
      expect(resumed['sequence'], accepted['sequence']);
      expect(resumed['tasks'], 1);
    } finally {
      await repo.close();
    }
  }, skip: !Platform.isWindows);
}

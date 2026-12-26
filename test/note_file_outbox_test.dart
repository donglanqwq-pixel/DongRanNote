import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_file_delivery.dart';
import 'package:lightweight_notes/platform/note_file_outbox.dart';
import 'package:lightweight_notes/platform/note_sync_content_holds.dart';

void main() {
  late Directory root;
  late GlobalSendNative sdk;
  late NativeBatchStore store;
  late NoteFileOutbox outbox;
  NativeBatchOptions options() => NativeBatchOptions(
    databasePath: '${root.path}/provider.sqlite',
    privateAttachmentRoot: '${root.path}/attachments',
    applicationId: 'note-app',
    spaceId: 'library',
    replicaId: 'note-replica',
    maxRecordBytes: 8 * 1024 * 1024,
    maxAttachmentBytes: 64 * 1024 * 1024,
  );
  NativeDispatchPlan plan({String device = 'target'}) => NativeDispatchPlan(
    instanceId: 'instance',
    groupId: 'group',
    service: 'fileTransfer',
    targets: [
      NativeDispatchTarget(
        deviceId: device,
        applicationId: noteGlobalSendApplicationId,
        installationId: 'gs-install',
        spaceId: nativeFileInboxSpace,
      ),
    ],
  );
  Future<bool> send(
    String id, {
    List<int> bytes = const [1, 2, 3],
    String device = 'target',
  }) => outbox.submit(
    requestId: id,
    bytes: Uint8List.fromList(bytes),
    filename: '导出 笔记.dlnote',
    mimeType: 'application/octet-stream',
    plan: plan(device: device),
  );
  setUp(() async {
    root = await (await Directory(
      'build/tool-temp',
    ).absolute.create(recursive: true)).createTemp('note-files-');
    await Directory('${root.path}/attachments').create();
    sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    expect(sdk.supportsFileTransfer, isTrue);
    store = sdk.openBatchStore(options());
    outbox = NoteFileOutbox(
      store: store,
      stagingDirectory: Directory('${root.path}/staging'),
    );
  });
  tearDown(() async {
    store.close();
    expect(root.parent.path, Directory('build/tool-temp').absolute.path);
    await root.delete(recursive: true);
  });

  test(
    'original library store owns ordinary custody, retries and cold target',
    () async {
      const id = 'note-export_original';
      expect(await send(id), isTrue);
      expect(await outbox.stagingDirectory.list().toList(), isEmpty);
      final first = NoteFileTransfer.fromJson(
        noteFileTransferSnapshot(store, id)!,
      );
      expect(first.stage, NoteFileDeliveryStage.queued);
      expect(first.canCancel, isTrue);
      expect(first.recipient.deviceId, 'target');
      expect(
        store.dispatchPlan(id)!.targets.single.spaceId,
        nativeFileInboxSpace,
      );
      final sequence = store.metadataSequence;
      expect(await send(id), isTrue);
      expect(store.metadataSequence, sequence);
      await expectLater(
        send(id, bytes: [9]),
        throwsA(isA<GlobalSendNativeException>()),
      );
      await expectLater(
        send(id, device: 'other'),
        throwsA(isA<GlobalSendNativeException>()),
      );
      expect(await outbox.stagingDirectory.list().toList(), isEmpty);
      store.close();
      store = sdk.openBatchStore(options());
      final restored = noteFileTransferSnapshots(store).single;
      expect(restored['requestId'], id);
      expect((restored['recipient'] as Map)['deviceId'], 'target');
      expect(
        store.dispatchPlan(id)!.targets.single.installationId,
        'gs-install',
      );
      expect(store.dispatchPlan(id)!.groupId, 'group');
      expect(store.reconcile('note-export_absent'), isFalse);
      store.cancel(id);
      expect(noteFileTransferSnapshot(store, id)!['stage'], 'cancelled');
    },
    skip: !Platform.isWindows,
  );

  test(
    'ordinary files and legacy Note tasks coexist without false body holds',
    () async {
      store.submit(
        batchId: 'note-batch',
        payload: Uint8List.fromList([1]),
        targets: ['target'],
      );
      await send('note-export_independent');
      NoteSyncContentHolds(store).outbound(['note-body']);
      expect(
        store
            .contentHold(NoteSyncContentHolds.taskOwner('note-batch'))
            .contentIds,
        ['note-body'],
      );
      final fileOwner = store.contentHold(
        NoteSyncContentHolds.taskOwner('note-export_independent'),
      );
      expect(fileOwner.revision, 0);
      expect(fileOwner.contentIds, isEmpty);
      final tasks = noteFileTransferSnapshots(store);
      expect(tasks, hasLength(1));
      expect(tasks.single['requestId'], 'note-export_independent');
      expect(noteFileTransferSnapshot(store, 'note-batch'), isNull);
    },
    skip: !Platform.isWindows,
  );

  test(
    'history keeps all active tasks and latest twenty completed originals',
    () async {
      for (var i = 0; i < 22; i++) {
        final id = 'note-export_$i';
        await send(id);
        store.cancel(id);
      }
      await send('note-export_active');
      final tasks = noteFileTransferSnapshots(store);
      expect(tasks, hasLength(21));
      expect(tasks.first['requestId'], 'note-export_active');
      expect(tasks[1]['requestId'], 'note-export_21');
      expect(tasks.last['requestId'], 'note-export_2');
    },
    skip: !Platform.isWindows,
  );
}

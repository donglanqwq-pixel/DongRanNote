import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_file_delivery.dart';
import 'package:lightweight_notes/platform/note_file_outbox.dart';

import 'package:lightweight_notes/platform/note_sync_outbound_index.dart';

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
    'ordinary files and legacy Note tasks are filtered separately',
    () async {
      store.submit(
        batchId: 'note-batch',
        payload: Uint8List.fromList([1]),
        targets: ['target'],
      );
      await send('note-export_independent');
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
      await send('note-export_old-active');
      for (var i = 0; i < 22; i++) {
        if (i == 10) await send('note-export_middle-active');
        final id = 'note-export_$i';
        await send(id);
        store.cancel(id);
      }
      await send('note-export_active');
      // A matching ID prefix alone is not a displayable ordinary file.
      for (var i = 0; i < 3; i++) {
        final id = 'note-export_legacy-$i';
        store.submit(
          batchId: id,
          payload: Uint8List.fromList([1]),
          targets: ['target'],
        );
        store.cancel(id);
      }
      final index = NoteSyncOutboundIndex(store);
      void expectHistory(NoteSyncOutboundIndex current) {
        final tasks = noteFileTransferSnapshots(store, index: current);
        expect(tasks.map((task) => task['requestId']), [
          'note-export_active',
          'note-export_middle-active',
          'note-export_old-active',
          for (var i = 21; i >= 2; i--) 'note-export_$i',
        ]);
        expect(
          tasks.take(3).map((task) => task['stage']),
          everyElement('queued'),
        );
        expect(
          tasks.skip(3).map((task) => task['stage']),
          everyElement('cancelled'),
        );
      }

      expectHistory(index);
      expectHistory(index);
      store.close();
      store = sdk.openBatchStore(options());
      expectHistory(NoteSyncOutboundIndex(store));
    },
    skip: !Platform.isWindows,
  );

  test('history refreshes original cancellation without evicting older pending files', () async {
    await send('note-export_old-active');
    await send('note-export_cancel-later');
    final index = NoteSyncOutboundIndex(store);
    expect(
      noteFileTransferSnapshots(
        store,
        index: index,
      ).map((task) => task['stage']),
      ['queued', 'queued'],
    );
    for (var i = 0; i < 21; i++) {
      final id = 'note-export_completed-$i';
      await send(id);
      store.cancel(id);
    }
    store.cancel('note-export_cancel-later');
    final tasks = noteFileTransferSnapshots(store, index: index);
    expect(tasks.map((task) => task['requestId']), [
      'note-export_old-active',
      for (var i = 20; i >= 1; i--) 'note-export_completed-$i',
    ]);
    expect(tasks.first['stage'], 'queued');
    // The original remains queryable even when outside the history window.
    expect(
      noteFileTransferSnapshot(store, 'note-export_cancel-later')!['stage'],
      'cancelled',
    );
  }, skip: !Platform.isWindows);
}

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_metadata.dart';

Future<Map<String, Object?>> _probe(
  String dll,
  String root,
  List<Uint8List> messages,
) async {
  final sdk = loadNoteSyncSdk(packagedLibraryPath: dll);
  final custody = await Directory('$root/attachments').create();
  // Stable synthetic provider-owned bodies, not a second queue or journal.
  for (var i = 0; i < messages.length; i++) {
    await File('$root/revision-${i + 1}.json')
        .writeAsBytes(messages[i], flush: true);
  }
  final options = NativeBatchOptions(
    databasePath: '$root/provider.sqlite',
    privateAttachmentRoot: custody.path,
    applicationId: 'com.donglan.dongrannote',
    spaceId: 'metadata-fixture',
    replicaId: 'source',
    maxRecordBytes: 8 * 1024 * 1024,
    maxAttachmentBytes: 16 * 1024 * 1024,
  );
  var store = sdk.openBatchStore(options);
  try {
    var metadata = NoteSyncMetadata(sdk: sdk, store: store);
    final first = NoteSyncMessage.decode(messages[0]);
    final second = NoteSyncMessage.decode(messages[1]);
    final firstSequence = store.revisionRecord(
      metadata.revision(first, contentId: 'revision-1'),
      expectedSequence: store.metadataSequence,
    );
    metadata.submit(
      message: second,
      contentId: 'revision-2',
      batchId: 'note-object-delta',
      targetDeviceIds: ['receiver'],
      expectedSequence: store.metadataSequence,
    );
    final acceptedSequence = store.metadataSequence;
    metadata.submit(
      message: second,
      contentId: 'revision-2',
      batchId: 'note-object-delta',
      targetDeviceIds: ['receiver'],
      expectedSequence: 0,
    );
    final retryDidNotAppend = store.metadataSequence == acceptedSequence;
    var staleRejected = false;
    try {
      metadata.submit(
        message: second,
        contentId: 'revision-2',
        batchId: 'stale-new-batch',
        targetDeviceIds: ['receiver'],
        expectedSequence: 0,
      );
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.conflict) rethrow;
      staleRejected = true;
    }
    final staleAbsent = !store.reconcile('stale-new-batch');
    store.close();
    store = sdk.openBatchStore(options);
    metadata = NoteSyncMetadata(sdk: sdk, store: store);
    final recovered = await metadata.recoverOutbound(scanLimit: 1).toList();
    final inbound = await metadata.recoverInbound(scanLimit: 1).toList();
    final firstPage = store.recoveryOutbound(
      throughSequence: store.metadataSequence,
      scanLimit: 1,
    );
    final object = NoteSyncMetadata.objectId(first.noteId);
    final baseline = store.revisionCommonBaseline(
      object,
      first.version,
      second.version,
      traversalBudget: 64,
    );
    var after = 0;
    final revisions = <NativeArchivedRevision>[];
    while (true) {
      final page = store.revisionHistory(
        object,
        afterSequence: after,
        limit: 1,
      );
      revisions.addAll(page.entries.map((entry) => entry.revision));
      if (!page.hasMore) break;
      after = page.nextSequence;
    }
    store.cancel('note-object-delta');
    final pendingAfterCancel = await metadata
        .recoverOutbound(scanLimit: 1)
        .toList();
    final allAfterCancel = await metadata
        .recoverOutbound(scanLimit: 1, pendingOnly: false)
        .toList();
    return {
      'abi': sdk.abiVersion,
      'retryDidNotAppend': retryDidNotAppend,
      'staleRejected': staleRejected,
      'staleAbsent': staleAbsent,
      'history': revisions.map((revision) => revision.contentId).toList(),
      'firstSequence': firstSequence,
      'lookup': store.revisionLookup(object, second.version)?.contentId,
      'baseline': baseline.status.name,
      'baselineBody': baseline.maximalCommonAncestors.single.contentId,
      'missing': store.revisionMissingParents(object).length,
      'recovered': recovered.map((task) => task.batchId).toList(),
      'recoveredTargets': recovered.single.targets
          .map((target) => target.deviceId)
          .toList(),
      'emptyPageAdvances':
          firstPage.entries.isEmpty &&
          firstPage.hasMore &&
          firstPage.nextSequence > 0,
      'inbound': inbound.length,
      'cancelledPending': pendingAfterCancel.length,
      'cancelledAll': allAfterCancel.single.targets.single.cancelled,
    };
  } finally {
    store.close();
  }
}

void main() {
  test('Note object delta atomically enters native revision history and original recovery queue', () async {
    NoteSyncProjection projection(String text) =>
        NoteSyncProjection.fromSnapshot(
          LibrarySnapshot(
            notebooks: [
              Notebook(
                id: 'note-fixture',
                title: '持久对象增量',
                pages: [
                  NotePage(
                    id: 'page',
                    objects: [
                      NoteObject(id: 'text', type: ObjectType.text, text: text),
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
    final base = projection('原稿'), next = projection('只改变一个对象');
    final messages = [
      NoteSyncMessage.snapshot(
        projection: base,
        revisionId: 'r1',
        version: {'source': 1},
      ).encode(),
      NoteSyncMessage.delta(
        base: base,
        next: next,
        baseRevisionId: 'r1',
        baseVersion: {'source': 1},
        revisionId: 'r2',
        version: {'source': 2},
      ).encode(),
    ];
    final parent = Directory('build/tool-temp/verification/note-sync-metadata').absolute;
    await parent.create(recursive: true);
    final directory = await parent.createTemp('provider-');
    addTearDown(() async {
      if (directory.parent.path != parent.path) {
        throw StateError('Unexpected test root');
      }
      await directory.delete(recursive: true);
    });
    final dll = File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
        .absolute
        .path;
    final result = await Isolate.run(
      () => _probe(dll, directory.path, messages),
    );
    expect(result, {
      'abi': 0x0001007c,
      'retryDidNotAppend': true,
      'staleRejected': true,
      'staleAbsent': true,
      'history': ['revision-1', 'revision-2'],
      'firstSequence': 1,
      'lookup': 'revision-2',
      'baseline': 'unique',
      'baselineBody': 'revision-1',
      'missing': 0,
      'recovered': ['note-object-delta'],
      'recoveredTargets': ['receiver'],
      'emptyPageAdvances': true,
      'inbound': 0,
      'cancelledPending': 0,
      'cancelledAll': true,
    });
  }, skip: !Platform.isWindows);
}

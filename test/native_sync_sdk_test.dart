import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';

class _NoReceivedBusiness implements NativeBatchBusinessReplica {
  int lookups = 0, applications = 0;
  @override
  Future<String> currentEpoch() async => 'fixture-epoch';
  @override
  Future<NativeBatchBusinessReceipt?> lookup(
    NativeBatchApplicationKey expected,
  ) async {
    lookups++;
    return null;
  }

  @override
  Future<void> applyOnce(NativeBatchApplication application) async {
    applications++;
    throw StateError('No inbound batch should reach business writes');
  }
}

Future<Map<String, Object?>> _probe(
  String libraryPath,
  String root,
  Uint8List payload,
  Map<String, Uint8List> attachments,
) async {
  final sdk = loadNoteSyncSdk(packagedLibraryPath: libraryPath);
  final custody = await Directory('$root/custody').create();
  final originals = await Directory('$root/originals').create();
  final options = NativeBatchOptions(
    databasePath: '$root/provider.sqlite',
    privateAttachmentRoot: custody.path,
    applicationId: 'com.donglan.dongrannote',
    spaceId: 'synthetic-note-space',
    replicaId: 'synthetic-note-replica',
    maxRecordBytes: 8 * 1024 * 1024,
    maxAttachmentBytes: 16 * 1024 * 1024,
  );
  final descriptors = <NativeBatchAttachment>[];
  for (final entry in attachments.entries) {
    final file = File('${originals.path}/${entry.key}');
    await file.writeAsBytes(entry.value, flush: true);
    descriptors.add(
      NativeBatchAttachment(
        attachmentId: entry.key,
        absolutePath: file.absolute.path,
        byteLength: entry.value.length,
      ),
    );
  }
  const batchId = 'committed-note-fixture';
  const targets = ['desktop-fixture', 'tablet-fixture'];
  var store = sdk.openBatchStore(options);
  try {
    store.submit(
      batchId: batchId,
      payload: payload,
      targets: targets,
      attachments: descriptors,
    );
    // Same attachment bytes at a different local path are the same batch.
    final copied = <NativeBatchAttachment>[];
    for (final descriptor in descriptors) {
      final file = await File(descriptor.absolutePath)
          .copy('${descriptor.absolutePath}-moved');
      copied.add(
        NativeBatchAttachment(
          attachmentId: descriptor.attachmentId,
          absolutePath: file.absolute.path,
          byteLength: descriptor.byteLength,
        ),
      );
    }
    store.submit(
      batchId: batchId,
      payload: payload,
      targets: targets,
      attachments: copied,
    );
    var conflict = false;
    try {
      store.submit(
        batchId: batchId,
        payload: Uint8List.fromList([...payload, 0]),
        targets: targets,
        attachments: copied,
      );
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.conflict) rethrow;
      conflict = true;
    }
    final accepted = store.reconcile(batchId);
    final missing = store.reconcile('absent-batch');
    final business = _NoReceivedBusiness();
    final applied = await store.applyReceivedBatch(
      sourceReplicaId: 'not-a-sender',
      batchId: batchId,
      business: business,
    );
    store.close();
    // Remove only synthetic caller-owned temporary files after SDK acceptance.
    for (final descriptor in [...descriptors, ...copied]) {
      await File(descriptor.absolutePath).delete();
    }
    store = sdk.openBatchStore(options);
    final desktop = store.progress(batchId, targets[0]);
    final tablet = store.progress(batchId, targets[1]);
    final receipt = store.applicationReceipt(batchId, targets[0]);
    store.cancel(batchId, targets: [targets[1]]);
    store.close();
    store = sdk.openBatchStore(options);
    return {
      'abi': sdk.abiVersion,
      'accepted': accepted,
      'missing': missing,
      'conflict': conflict,
      'desktop': desktop?.stage.name,
      'tablet': tablet?.stage.name,
      'receiptAbsent': receipt == null,
      'absentInbound': applied == null,
      'businessLookups': business.lookups,
      'businessApplications': business.applications,
      'tabletCancelled': store.progress(batchId, targets[1])?.cancelled,
      'desktopCancelled': store.progress(batchId, targets[0])?.cancelled,
    };
  } finally {
    store.close();
  }
}

void main() {
  test(
    'real SDK durably accepts a committed Note snapshot with attachments',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 3, 5, 7]),
        filename: 'fixture.bin',
      );
      final note = Notebook(
        id: 'note',
        title: 'SDK compatibility fixture',
        pages: [
          NotePage(
            id: 'page',
            objects: [
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                points: [const InkPoint(10, 20, pressure: .75)],
              ),
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
              ),
            ],
          ),
        ],
      );
      await repo.saveNotebook(note);
      final snapshot = (await repo.readCommittedSyncSnapshot(
        note.id,
        shouldContinue: () => true,
      ))!;
      final projection = NoteSyncProjection.fromSnapshot(snapshot);
      expect(projection.toSnapshot().notebooks.single.toJson(), note.toJson());
      // The established archive is an opaque SDK test payload, not a new sync
      // wire schema or a receiver that imports/remaps business identities.
      final payload = const SafeArchiveCodec().encode(
        projection.toSnapshot(),
        backup: true,
      );
      await repo.close();
      final parent = await Directory('build/tool-temp/verification/native-sync-sdk')
          .create(recursive: true);
      await File('${parent.path}/note-fixture.dlbackup').writeAsBytes(payload);
      final root = (await parent.createTemp('provider-')).absolute.path;
      final library = File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path;
      final result = await Isolate.run(
        () => _probe(library, root, payload, projection.attachments),
      );
      expect(result, {
        'abi': 0x0001007c,
        'accepted': true,
        'missing': false,
        'conflict': true,
        'desktop': 'queued',
        'tablet': 'queued',
        'receiptAbsent': true,
        'absentInbound': true,
        'businessLookups': 0,
        'businessApplications': 0,
        'tabletCancelled': true,
        'desktopCancelled': false,
      });
      // Source files were synthetic and isolated; the original Note was read only.
      expect(snapshot.notebooks.single.toJson(), note.toJson());
    },
    skip: !Platform.isWindows,
  );
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'shared CAS image names do not create new notebook edits after apply',
    () async {
      final root = await Directory('build/tool-temp').absolute
          .create(recursive: true);
      final directory = await root.createTemp('shared-asset-convergence-');
      final sdk = loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      );
      Future<LibraryRepository> open(String name) async =>
          LibraryRepository.openCatalog(
            store: await PageBlockStore.open(
              await FileKeyValueStore.open(
                Directory('${directory.path}/$name'),
              ),
            ),
          );
      NoteSyncBusiness owner(LibraryRepository repository, String replica) =>
          NoteSyncBusiness(
            repository: repository,
            sdk: sdk,
            replicaId: replica,
            applicationId: 'note-app',
            spaceId: 'library',
          );
      var left = await open('left'), right = await open('right');
      try {
        final bytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQ1sAAAAASUVORK5CYII=',
        );
        for (final (repo, id) in [(left, 'left'), (right, 'right')]) {
          final asset = await repo.putAsset(
            bytes,
            filename: '$id.png',
            mimeType: 'image/png',
          );
          await repo.saveNotebook(
            Notebook(
              id: id,
              title: id,
              pages: [
                NotePage(
                  id: '$id-page',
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
        }
        var sending = owner(left, 'left'), receiving = owner(right, 'right');
        final a = await sending.withPreparedLibrary((p) async => p);
        final b = await receiving.withPreparedLibrary((p) async => p);
        Future<NoteSyncIncomingBatch> incoming(
          NoteSyncBusiness target,
          String replica,
          String source,
          String batch,
          NoteLibraryPreparedOutgoing prepared,
        ) async {
          final message = prepared.message(),
              payload = prepared.message().encode();
          return NoteSyncIncomingBatch(
            key: NoteSyncCommitKey(
              applicationId: 'note-app',
              spaceId: 'library',
              replicaId: replica,
              businessEpoch: await target.currentEpoch(),
              sourceReplicaId: source,
              batchId: batch,
              contentDigest: Uint8List.fromList(sha256.convert(payload).bytes),
            ),
            sourceDeviceId: '$source-device',
            payload: payload,
            attachments: prepared.attachments(message),
          );
        }

        final first = await incoming(
          receiving,
          'right',
          'left',
          'left-original',
          a,
        );
        await receiving.apply(first);
        await sending.apply(
          await incoming(sending, 'left', 'right', 'right-original', b),
        );
        final heads = {...a.headContentIds, ...b.headContentIds};
        for (var i = 0; i < 2; i++) {
          expect(
            (await sending.withPreparedLibrary((p) async => p)).headContentIds,
            heads,
          );
          expect(
            (await receiving.withPreparedLibrary((p) async => p))
                .headContentIds,
            heads,
          );
        }
        final original = await receiving.lookup(first.key);
        await receiving.apply(first);
        expect((await receiving.lookup(first.key))!.receipt, original!.receipt);
        final proofKeys = (await right.store.keys()).where(
          (k) => k.startsWith('sync/applied-v1/'),
        );
        expect(proofKeys.length, 1);
        await left.close();
        await right.close();
        left = await open('left');
        right = await open('right');
        sending = owner(left, 'left');
        receiving = owner(right, 'right');
        expect(
          (await sending.withPreparedLibrary((p) async => p)).headContentIds,
          heads,
        );
        expect(
          (await receiving.withPreparedLibrary((p) async => p)).headContentIds,
          heads,
        );
        final note = await left.loadNotebook('left');
        await left.saveNotebook(note.copyWith(title: 'actual edit'));
        expect(
          (await sending.withPreparedLibrary((p) async => p)).headContentIds,
          isNot(heads),
        );
      } finally {
        await left.close();
        await right.close();
        if (directory.parent.path != root.path) {
          throw StateError('Outside fixture root');
        }
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}

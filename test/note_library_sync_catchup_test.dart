import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

// Provider-boundary acceptance only. Inputs enter after transport verification;
// this test does not enroll peers, open listeners or claim TLS/phone coverage.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('stale and new replicas catch up after unseen revisions and source reopen', () async {
    final parent = await Directory('build/tool-temp').absolute
        .create(recursive: true);
    final root = await parent.createTemp('note-catchup-');
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    Future<LibraryRepository> open(String name) async =>
        LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            await FileKeyValueStore.open(Directory('${root.path}/$name')),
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
    LibraryRepository? source, oldPeer, newPeer;
    try {
      source = await open('source');
      oldPeer = await open('old-peer');
      var sending = owner(source, 'source');
      var receiving = owner(oldPeer, 'old-peer');
      final sourceEpoch = await sending.currentEpoch();
      final folder = await source.createFolder('旧目录');
      await source.createFolder('独立空目录');
      final imageBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      );
      final asset = await source.putAsset(
        imageBytes,
        filename: '原图.png',
        mimeType: 'image/png',
      );
      Notebook note(String title, String text) => Notebook(
        id: 'note',
        title: title,
        folderId: folder.id,
        pages: [
          NotePage(
            id: 'page',
            objects: [
              NoteObject(id: 'text', type: ObjectType.text, text: text),
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                points: [
                  const InkPoint(1.25, 8.5, pressure: .73),
                  const InkPoint(9.125, 10.5, pressure: .28),
                ],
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
      await source.saveNotebook(note('第一稿', '原文'));
      await source.saveNotebook(
        Notebook(
          id: 'removed',
          title: '稍后删除',
          folderId: folder.id,
          pages: [NotePage(id: 'removed-page')],
        ),
      );
      // Closing while preparing a background publish must not enqueue
      // a partial snapshot. The normal publish can pick it up on reopen.
      var preparing = true;
      await expectLater(
        sending.withPreparedLibrary<void>(
          (_) async => fail('Interrupted preparation admitted a new batch'),
          saveEditors: false,
          shouldContinue: () {
            final active = preparing;
            preparing = false;
            return active;
          },
        ),
        throwsA(isA<StoreConflictException>()),
      );
      final first = await sending.withPreparedLibrary(
        (prepared) async => prepared,
      );
      Future<NoteSyncCommitReceipt> apply(
        NoteSyncBusiness business,
        String replica,
        NoteLibraryPreparedOutgoing prepared,
        NoteLibrarySyncMessage message,
        String batch,
      ) async {
        final payload = message.encode();
        final key = NoteSyncCommitKey(
          applicationId: 'note-app',
          spaceId: 'library',
          replicaId: replica,
          businessEpoch: await business.currentEpoch(),
          sourceReplicaId: 'source',
          batchId: batch,
          contentDigest: Uint8List.fromList(sha256.convert(payload).bytes),
        );
        await business.apply(
          NoteSyncIncomingBatch(
            key: key,
            sourceDeviceId: 'fixture-source',
            payload: payload,
            attachments: prepared.attachments(message),
          ),
        );
        return (await business.lookup(key))!;
      }

      final firstReceipt = await apply(
        receiving,
        'old-peer',
        first,
        first.message(),
        'first',
      );
      final known = await receiving.revisionMetadata(firstReceipt);
      final oldEpoch = await receiving.currentEpoch();
      await oldPeer.close();
      oldPeer = null;

      // Keep an intermediate retained head that the offline peer never applied.
      await source.saveNotebook(note('第二稿', '离线中间稿'));
      await sending.withPreparedLibrary((prepared) async => prepared);
      await source.saveNotebook(note('第三稿', '追赶后的完整正文'));
      await source.renameFolder(folder.id, '新目录');
      await source.trashLibraryItems(noteIds: ['removed']);
      await source.purgeTrashedItems(noteIds: ['removed']);
      final beforeReopen = await sending.withPreparedLibrary(
        (prepared) async => prepared,
      );
      await source.close();
      source = null;
      source = await open('source');
      sending = owner(source, 'source');
      final current = await sending.withPreparedLibrary(
        (prepared) async => prepared,
      );
      expect(await sending.currentEpoch(), sourceEpoch);
      expect(current.message().encode(), beforeReopen.message().encode());

      oldPeer = await open('old-peer');
      receiving = owner(oldPeer, 'old-peer');
      expect(await receiving.currentEpoch(), oldEpoch);
      expect(
        (await receiving.lookup(firstReceipt.key))!.toJson(),
        firstReceipt.toJson(),
      );
      bool oldHas(String object, Map<String, int> version) => known.values.any(
        (revision) =>
            revision.objectId == object &&
            sdk.compare(revision.version, version) == NativeCausalOrder.equal,
      );
      final catchup = current.message(targetHasVersion: oldHas);
      final catchupNotes = catchup.transactions
          .expand((tx) => tx.notebooks)
          .toList();
      expect(
        catchupNotes.singleWhere((n) => n.noteId == 'note').kind,
        NoteSyncMessageKind.snapshot,
      ); // no guessed delta over unseen second head
      expect(
        catchupNotes.singleWhere((n) => n.noteId == 'removed').kind,
        NoteSyncMessageKind.delete,
      );
      expect(current.attachments(catchup)[asset.id], imageBytes);
      final caughtUpReceipt = await apply(
        receiving,
        'old-peer',
        current,
        catchup,
        'catchup',
      );
      await apply(receiving, 'old-peer', current, catchup, 'catchup');
      expect(
        (await receiving.lookup(caughtUpReceipt.key))!.toJson(),
        caughtUpReceipt.toJson(),
      );

      newPeer = await open('new-peer');
      final freshReceiving = owner(newPeer, 'new-peer');
      final firstForNewPeer = current
          .message(); // another peer's proof supplies no baseline
      expect(
        firstForNewPeer.transactions
            .expand((tx) => tx.notebooks)
            .singleWhere((n) => n.noteId == 'note')
            .kind,
        NoteSyncMessageKind.snapshot,
      );
      await apply(
        freshReceiving,
        'new-peer',
        current,
        firstForNewPeer,
        'new-peer-first',
      );

      final expected = (await source.loadNotebook('note')).toJson();
      Future<void> verify(LibraryRepository peer) async {
        expect((await peer.loadNotebook('note')).toJson(), expected);
        expect(peer.catalogEntry('removed'), isNull);
        expect(peer.catalogEntries, hasLength(1));
        expect(peer.folder(folder.id)!.name, '新目录');
        expect(peer.folders, hasLength(2));
        expect(await peer.readAsset(asset.id), imageBytes);
      }

      await verify(oldPeer);
      await verify(newPeer);
      await oldPeer.close();
      oldPeer = null;
      await newPeer.close();
      newPeer = null;
      oldPeer = await open('old-peer');
      newPeer = await open('new-peer');
      await verify(oldPeer);
      await verify(newPeer);
      expect(
        (await owner(oldPeer, 'old-peer').lookup(caughtUpReceipt.key))!
            .toJson(),
        caughtUpReceipt.toJson(),
      );
    } finally {
      await source?.close();
      await oldPeer?.close();
      await newPeer?.close();
      if (root.absolute.parent.path != parent.path) {
        throw StateError('Unsafe cleanup');
      }
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}

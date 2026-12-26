import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Future<Map<String, Object?>> acceptOnWorker(
  String root,
  NoteLibraryPreparedOutgoing prepared,
) => Isolate.run(() => acceptNative(root, prepared));

Future<Map<String, Object?>> acceptNative(
  String root,
  NoteLibraryPreparedOutgoing prepared,
) async {
  final sdk = loadNoteSyncSdk(
    packagedLibraryPath: File(
      'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
    ).absolute.path,
  );
  final custody = await Directory('$root/custody').create(recursive: true);
  final staging = await Directory('$root/staging').create(recursive: true);
  final store = sdk.openBatchStore(
    NativeBatchOptions(
      databasePath: '$root/sdk.sqlite',
      privateAttachmentRoot: custody.path,
      applicationId: 'note-app',
      spaceId: 'library',
      replicaId: 'source',
      maxRecordBytes: 8 * 1024 * 1024,
      maxAttachmentBytes: 8 * 1024 * 1024,
    ),
  );
  try {
    final message = prepared.message();
    final batch = 'library:${await contentDigest(message.encode())}';
    final existed = store.reconcile(batch);
    final files = <NativeBatchAttachment>[];
    for (final a in prepared.attachments(message).entries) {
      final file = File('${staging.path}/${a.key}');
      await file.writeAsBytes(a.value, flush: true);
      files.add(
        NativeBatchAttachment(
          attachmentId: a.key,
          absolutePath: file.absolute.path,
          byteLength: a.value.length,
        ),
      );
    }
    store.submitDispatched(
      batchId: batch,
      payload: message.encode(),
      targets: ['target-device'],
      attachments: files,
      revisions: prepared.revisionMetadata.values.toList(),
      plan: NativeDispatchPlan(
        instanceId: 'fixture-center',
        groupId: 'fixture-group',
        targets: [
          const NativeDispatchTarget(
            deviceId: 'target-device',
            applicationId: 'note-app',
            installationId: 'target-install',
            spaceId: 'target-library',
          ),
        ],
      ),
      expectedSequence: store.metadataSequence,
    );
    for (final f in files) {
      await File(f.absolutePath).delete();
    }
    final route = store.dispatchPlan(batch)!;
    return {
      'existed': existed,
      'sequence': store.metadataSequence,
      'batch': batch,
      'route': [
        route.instanceId,
        route.groupId,
        route.targets.single.installationId,
        route.targets.single.spaceId,
      ],
      'stage': store.progress(batch, 'target-device')!.stage.name,
    };
  } finally {
    store.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('automatic preparation reads committed notes; default and manual preparation save editors first', () async {
    final parent = Directory('build/tool-temp').absolute;
    await parent.create(recursive: true);
    final root = await parent.createTemp('library-saved-source-');
    final repository = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/source')),
      ),
    );
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final business = NoteSyncBusiness(
      repository: repository,
      sdk: sdk,
      replicaId: 'source',
      applicationId: 'note-app',
      spaceId: 'library',
    );
    final committed = Notebook(
      id: 'note',
      title: '已提交',
      pages: [
        NotePage(
          id: 'page',
          objects: [
            NoteObject(id: 'text', type: ObjectType.text, text: '已提交正文'),
          ],
        ),
      ],
    );
    var draft = committed.copyWith(title: '未提交草稿');
    final events = <String>[];
    final remove = NoteSyncEditorGuard.forRepository(repository)
        .register(committed.id, (apply) async {
          events.add('save');
          await repository.saveNotebook(draft);
          await apply();
          events.add('release');
        });
    Future<Notebook> inspect(NoteLibraryPreparedOutgoing prepared) async {
      events.add('capture');
      final message = prepared.message();
      final note = message.transactions.expand((t) => t.notebooks).single;
      expect(note.kind, NoteSyncMessageKind.snapshot);
      return NoteSyncProjection.fromRecords(
        noteId: note.noteId,
        records: note.upserts,
        attachments: prepared.attachments(message),
      ).toSnapshot().notebooks.single;
    }

    try {
      await repository.saveNotebook(committed);
      final automatic = await business.withPreparedLibrary(
        inspect,
        saveEditors: false,
      );
      expect(events, ['capture']);
      expect(automatic.toJson(), committed.toJson());
      expect(
        (await repository.loadNotebook('note')).toJson(),
        committed.toJson(),
      );

      events.clear();
      final defaultPrepared = await business.withPreparedLibrary(inspect);
      expect(events, ['save', 'release', 'capture']);
      expect(defaultPrepared.toJson(), draft.toJson());
      expect((await repository.loadNotebook('note')).toJson(), draft.toJson());

      events.clear();
      draft = committed.copyWith(title: '手动保存的新草稿');
      final manual = await business.withPreparedLibrary(
        inspect,
        saveEditors: true,
      );
      expect(events, ['save', 'release', 'capture']);
      expect(manual.toJson(), draft.toJson());
      expect((await repository.loadNotebook('note')).toJson(), draft.toJson());
    } finally {
      remove();
      await repository.close();
      if (root.absolute.parent.path != parent.path) {
        throw StateError('Unsafe cleanup');
      }
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
  test('whole library source keeps stable saved revisions, structural groups and exact SDK dispatch plan after restart', () async {
    final parent = Directory('build/tool-temp').absolute;
    await parent.create(recursive: true);
    final root = await parent.createTemp('library-source-');
    Future<LibraryRepository> open(String name) async =>
        LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            await FileKeyValueStore.open(Directory('${root.path}/$name')),
          ),
        );
    var source = await open('source');
    final receiver = await open('receiver');
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    NoteSyncBusiness owner(LibraryRepository repo, String replica) =>
        NoteSyncBusiness(
          repository: repo,
          sdk: sdk,
          replicaId: replica,
          applicationId: 'note-app',
          spaceId: 'library',
        );
    var business = owner(source, 'source');
    final receiving = owner(receiver, 'receiver');
    try {
      final folder = await source.createFolder('资料');
      await source.createFolder('空目录');
      final asset = await source.putAsset(
        Uint8List.fromList([4, 255, 0, 8]),
        filename: '图.bin',
      );
      final note = Notebook(
        id: 'note',
        title: '原稿',
        folderId: folder.id,
        pages: [
          NotePage(
            id: 'p',
            objects: [
              NoteObject(id: 'text', type: ObjectType.text, text: '原文'),
              NoteObject(
                id: 'ink',
                type: ObjectType.ink,
                points: [const InkPoint(1.23, 4.56, pressure: .8)],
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
      await source.saveNotebook(note);
      // SDK unavailable: retained business content must not be re-versioned on retry.
      late NoteLibraryPreparedOutgoing first;
      await expectLater(
        business.withPreparedLibrary<void>((p) async {
          first = p;
          throw StateError('SDK not available yet');
        }),
        throwsStateError,
      );
      final retry = await business.withPreparedLibrary((p) async => p);
      expect(retry.message().encode(), first.message().encode());
      var batch = 0;
      Future<void> deliver(
        NoteLibraryPreparedOutgoing p,
        Map<String, NativeArchivedRevision> known,
      ) async {
        final message = p.message(
          targetHasVersion: (id, version) => known.values.any(
            (r) =>
                r.objectId == id &&
                sdk.compare(r.version, version) == NativeCausalOrder.equal,
          ),
        );
        await receiving.apply(
          NoteSyncIncomingBatch(
            key: NoteSyncCommitKey(
              applicationId: 'note-app',
              spaceId: 'library',
              replicaId: 'receiver',
              businessEpoch: await receiving.currentEpoch(),
              sourceReplicaId: 'source',
              batchId: 'batch${++batch}',
              contentDigest: Uint8List.fromList(List.filled(32, batch)),
            ),
            sourceDeviceId: 'source-device',
            payload: message.encode(),
            attachments: p.attachments(message),
          ),
        );
      }

      await deliver(first, {});
      expect((await receiver.loadNotebook('note')).toJson(), note.toJson());
      expect(receiver.folders, hasLength(2));
      final accepted = await acceptOnWorker('${root.path}/sdk', retry);
      expect(accepted['stage'], 'queued');
      await source.close();
      source = await open('source');
      business = owner(source, 'source');
      final reopened = await business.withPreparedLibrary((p) async => p);
      expect(reopened.message().encode(), first.message().encode());
      final replay = await acceptOnWorker('${root.path}/sdk', reopened);
      expect(replay['existed'], true);
      expect(replay['sequence'], accepted['sequence']);
      expect(replay['route'], [
        'fixture-center',
        'fixture-group',
        'target-install',
        'target-library',
      ]);
      await source.renameFolder(folder.id, '新名称');
      final renamed = await business.withPreparedLibrary((p) async => p);
      bool hasFirst(String id, Map<String, int> v) =>
          first.revisionMetadata.values.any(
            (r) =>
                r.objectId == id &&
                sdk.compare(r.version, v) == NativeCausalOrder.equal,
          );
      final renameMessage = renamed.message(targetHasVersion: hasFirst);
      expect(renameMessage.transactions.expand((t) => t.notebooks), isEmpty);
      expect(
        renameMessage.transactions.expand((t) => t.folders).single.folder!.name,
        '新名称',
      );
      await deliver(renamed, first.revisionMetadata);
      expect(receiver.folder(folder.id)!.name, '新名称');
      await source.saveNotebook(note.copyWith(title: '第二稿'));
      final second = await business.withPreparedLibrary((p) async => p);
      final changed = second.message(
        targetHasVersion: (id, v) => renamed.revisionMetadata.values.any(
          (r) =>
              r.objectId == id &&
              sdk.compare(r.version, v) == NativeCausalOrder.equal,
        ),
      );
      final delta = changed.transactions.expand((t) => t.notebooks).single;
      expect(delta.kind, NoteSyncMessageKind.delta);
      expect(delta.upserts.keys.any((k) => k.id == 'ink'), false);
      expect(second.attachments(changed), isEmpty);
      await deliver(second, renamed.revisionMetadata);
      expect((await receiver.loadNotebook('note')).title, '第二稿');
      await source.trashLibraryItems(folderIds: [folder.id]);
      final trash = await business.withPreparedLibrary((p) async => p);
      final trashMessage = trash.message(
        targetHasVersion: (id, v) => second.revisionMetadata.values.any(
          (r) =>
              r.objectId == id &&
              sdk.compare(r.version, v) == NativeCausalOrder.equal,
        ),
      );
      expect(trashMessage.transactions, hasLength(1));
      expect(trashMessage.transactions.single.notebooks, hasLength(1));
      expect(trashMessage.transactions.single.folders, hasLength(1));
      await deliver(trash, second.revisionMetadata);
      expect(receiver.catalogEntry('note')!.deletedAt, isNotNull);
      await source.purgeTrashedItems(folderIds: [folder.id]);
      final purged = await business.withPreparedLibrary((p) async => p);
      final purgeMessage = purged.message(
        targetHasVersion: (id, v) => trash.revisionMetadata.values.any(
          (r) =>
              r.objectId == id &&
              sdk.compare(r.version, v) == NativeCausalOrder.equal,
        ),
      );
      expect(
        purgeMessage.transactions.single.notebooks.single.kind,
        NoteSyncMessageKind.delete,
      );
      expect(purgeMessage.transactions.single.folders.single.deleted, true);
      await deliver(purged, trash.revisionMetadata);
      expect(receiver.catalogEntry('note'), isNull);
      expect(receiver.folder(folder.id), isNull);
      expect(receiver.folders, hasLength(1));
    } finally {
      await source.close();
      await receiver.close();
      if (root.absolute.parent.path != parent.path) {
        throw StateError('Unsafe cleanup');
      }
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}

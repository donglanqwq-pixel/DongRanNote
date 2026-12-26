import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_auto_merge.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_metadata.dart';
import 'package:lightweight_notes/platform/note_sync_merge_metadata.dart';

NoteSyncProjection projection(String title) => NoteSyncProjection.fromSnapshot(
  LibrarySnapshot(
    notebooks: [
      Notebook(
        id: 'note',
        title: title,
        pages: [
          NotePage(
            id: 'page',
            objects: [
              NoteObject(id: 'text', type: ObjectType.text, text: title),
            ],
          ),
        ],
      ),
    ],
    folders: [],
    settings: {},
    assets: {},
    assetBytes: {},
  ),
);

class Fixture {
  Fixture(this.sdk, this.store, this.repository, this.business);
  final GlobalSendNative sdk;
  final MemoryKeyValueStore store;
  final LibraryRepository repository;
  final NoteSyncBusiness business;
  late NoteSyncCommitReceipt original;
  late Map<String, NativeArchivedRevision> revisions;
  static Future<Fixture> create(
    GlobalSendNative sdk, {
    bool nonConflicting = false,
  }) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final business = NoteSyncBusiness(
      repository: repo,
      sdk: sdk,
      replicaId: 'local',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    final f = Fixture(sdk, store, repo, business);
    final baseNote = projection('remote-1').toSnapshot().notebooks.single;
    Future<NoteSyncCommitReceipt> apply(int count) async {
      final message = NoteSyncMessage.snapshot(
        projection: nonConflicting
            ? NoteSyncProjection.fromSnapshot(
                LibrarySnapshot(
                  notebooks: [
                    count == 1
                        ? baseNote
                        : baseNote.copyWith(
                            pages: [
                              baseNote.pages.single.copyWith(
                                objects: [
                                  baseNote.pages.single.objects.single.copyWith(
                                    text: 'remote-body',
                                  ),
                                ],
                              ),
                            ],
                          ),
                  ],
                  folders: [],
                  settings: {},
                  assets: {},
                  assetBytes: {},
                ),
              )
            : projection('remote-$count'),
        revisionId: 'remote-$count',
        version: {'remote': count},
        parents: count == 1
            ? []
            : [
                {'remote': count - 1},
              ],
      );
      final key = NoteSyncCommitKey(
        applicationId: 'note-app',
        spaceId: 'space',
        replicaId: 'local',
        businessEpoch: await business.currentEpoch(),
        sourceReplicaId: 'remote',
        batchId: 'incoming-$count',
        contentDigest: Uint8List.fromList(List.filled(32, count)),
      );
      await business.apply(
        NoteSyncIncomingBatch(
          key: key,
          sourceDeviceId: 'remote-device',
          payload: message.encode(),
          attachments: {},
        ),
      );
      return (await business.lookup(key))!;
    }

    await apply(1);
    await repo.saveNotebook(
      nonConflicting
          ? baseNote.copyWith(title: 'local-branch')
          : projection('local-branch').toSnapshot().notebooks.single,
    );
    f.original = await apply(2);
    f.revisions = await business.revisionMetadata(f.original);
    return f;
  }

  Future<NoteSyncMergeCommit> merge(NoteSyncProjection expected) =>
      business.commitMerge(
        conflictId: 'conflict',
        objectId: 'notebook/note',
        localRevision:
            decodeJsonMap(original.receipt)['selectedContentId'] as String,
        remoteRevision: revisions.keys.singleWhere(
          (id) =>
              revisions[id]!.version['remote'] == 2 &&
              revisions[id]!.version['local'] == null,
        ),
        expectedLocal: expected,
        merged: projection('merged'),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GlobalSendNative sdk;
  setUpAll(() {
    sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
  });

  test(
    'automatic merge requires an accurate retained base and no manual choices',
    () async {
      final f = await Fixture.create(sdk, nonConflicting: true);
      addTearDown(f.repository.close);
      final proof = decodeJsonMap(f.original.receipt);
      final remoteId = f.revisions.entries
          .singleWhere(
            (entry) =>
                entry.value.version['remote'] == 2 &&
                entry.value.version['local'] == null,
          )
          .key;
      final base = (await f.repository.readSyncRevisionVersion('note', {
        'remote': 1,
      }))!;
      NoteSyncConflict conflict({String? baseline}) => NoteSyncConflict(
        id: 'conflict',
        objectId: 'notebook/note',
        type: 'note-structured',
        localRevision: proof['selectedContentId'] as String,
        remoteRevision: remoteId,
        sourceDevice: 'remote-device',
        timestampMillis: 1,
        baseRevision: baseline,
      );
      final before = f.store.commitCount;
      expect(
        await prepareAutomaticNoteMerge(
          repository: f.repository,
          business: f.business,
          conflict: conflict(),
        ),
        isNull,
      );
      final guard = NoteSyncEditorGuard.forRepository(f.repository);
      var availabilityChanges = 0;
      void onAvailability() => availabilityChanges++;
      guard.addAvailabilityListener(onAvailability);
      final opening = guard.beginOpening('note');
      expect(guard.isOpenOrOpening('note'), isTrue);
      expect(
        await prepareAutomaticNoteMerge(
          repository: f.repository,
          business: f.business,
          conflict: conflict(baseline: base.contentId),
        ),
        isNull,
      );
      final unregister = guard.register(
        'note',
        (_) async => fail('Automatic merge must not enter mounted editor'),
      );
      opening.close();
      expect(guard.isOpenOrOpening('note'), isTrue);
      expect(
        await prepareAutomaticNoteMerge(
          repository: f.repository,
          business: f.business,
          conflict: conflict(baseline: base.contentId),
        ),
        isNull,
      );
      unregister();
      expect(guard.isOpenOrOpening('note'), isFalse);
      expect(availabilityChanges, 4);
      guard.removeAvailabilityListener(onAvailability);
      final prepared = (await prepareAutomaticNoteMerge(
        repository: f.repository,
        business: f.business,
        conflict: conflict(baseline: base.contentId),
      ))!;
      expect(
        f.store.commitCount,
        before,
        reason: 'Preparation never writes original content or head',
      );
      final merged = prepared.merged.toSnapshot().notebooks.single;
      expect(merged.title, 'local-branch');
      expect(merged.pages.single.objects.single.text, 'remote-body');
      final newlyOpened = guard.register(
        'note',
        (_) async => fail(
          'Automatic confirmation must not interrupt a newly opened editor',
        ),
      );
      await expectLater(
        f.business.commitMerge(
          conflictId: 'conflict',
          objectId: 'notebook/note',
          localRevision: proof['selectedContentId'] as String,
          remoteRevision: remoteId,
          expectedLocal: prepared.local,
          merged: prepared.merged,
          deferOpenEditors: true,
        ),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      expect(await f.repository.syncMergeCommit('conflict'), isNull);
      newlyOpened();
      await f.business.commitMerge(
        conflictId: 'conflict',
        objectId: 'notebook/note',
        localRevision: proof['selectedContentId'] as String,
        remoteRevision: remoteId,
        expectedLocal: prepared.local,
        merged: prepared.merged,
        deferOpenEditors: true,
      );
      expect((await f.repository.loadNotebook('note')).title, 'local-branch');
      expect(
        await prepareAutomaticNoteMerge(
          repository: f.repository,
          business: f.business,
          conflict: conflict(baseline: base.contentId),
        ),
        isNull,
      );
      final divergent = await Fixture.create(sdk);
      addTearDown(divergent.repository.close);
      final divergentProof = decodeJsonMap(divergent.original.receipt);
      final divergentRemote = divergent.revisions.entries
          .singleWhere(
            (entry) =>
                entry.value.version['remote'] == 2 &&
                entry.value.version['local'] == null,
          )
          .key;
      final divergentBase = (await divergent.repository.readSyncRevisionVersion(
        'note',
        {'remote': 1},
      ))!;
      expect(
        await prepareAutomaticNoteMerge(
          repository: divergent.repository,
          business: divergent.business,
          conflict: NoteSyncConflict(
            id: 'conflict',
            objectId: 'notebook/note',
            type: 'note-structured',
            localRevision: divergentProof['selectedContentId'] as String,
            remoteRevision: divergentRemote,
            sourceDevice: 'remote-device',
            timestampMillis: 1,
            baseRevision: divergentBase.contentId,
          ),
        ),
        isNull,
      );
      expect(await divergent.repository.syncMergeCommit('conflict'), isNull);
    },
    skip: !Platform.isWindows,
  );

  test('confirmation atomically publishes body, two causal parents and original durable resolution', () async {
    final f = await Fixture.create(sdk);
    addTearDown(f.repository.close);
    // A preview saves mounted edits but does not publish a revision or resolution.
    final unregister = NoteSyncEditorGuard.forRepository(f.repository)
        .register('note', (apply) async {
          await f.repository.saveNotebook(
            projection('fresh-editor').toSnapshot().notebooks.single,
          );
          await apply();
        });
    final beforeHead = await f.repository.syncHead('note');
    final expected = await f.business.readMergeLocal(
      'conflict',
      'notebook/note',
    );
    unregister();
    expect(expected.toSnapshot().notebooks.single.title, 'fresh-editor');
    expect(
      (await f.repository.syncHead('note'))!.contentId,
      beforeHead!.contentId,
    );
    expect(await f.repository.syncMergeCommit('conflict'), isNull);
    final before = f.store.commitCount;
    final result = await f.merge(expected);
    expect(f.store.commitCount - before, 1);
    expect((await f.repository.loadNotebook('note')).title, 'merged');
    final revision = (await f.repository.readSyncRevision(
      result.mergedContentId,
    ))!;
    expect(revision.message.parents, [
      {'local': 2, 'remote': 1},
      {'remote': 2},
    ]);
    expect(revision.message.version, {'local': 3, 'remote': 2});
    final retained = (await f.repository.readSyncRevisionVersion('note', {
      'local': 2,
      'remote': 1,
    }))!;
    expect(
      retained.projection!.toSnapshot().notebooks.single.title,
      'fresh-editor',
    );
    expect(
      (await f.repository.syncHead('note'))!.contentId,
      result.mergedContentId,
    );
    expect(
      (await f.business.lookup(f.original.key))!.receipt,
      f.original.receipt,
    );
    final after = f.store.commitCount;
    expect((await f.merge(expected)).mergedContentId, result.mergedContentId);
    expect(f.store.commitCount, after);
    await f.business.withPreparedLibrary((prepared) async {
      final message = prepared.message();
      expect(
        message.transactions.single.notebooks.single.parents,
        revision.message.parents,
      );
      expect(
        message.transactions.single.notebooks.single.revisionId,
        revision.message.revisionId,
      );
    });
  }, skip: !Platform.isWindows);

  test(
    'new edits and failed storage leave conflict and original head intact',
    () async {
      final f = await Fixture.create(sdk);
      addTearDown(f.repository.close);
      final expected = await f.business.readMergeLocal(
        'conflict',
        'notebook/note',
      );
      final head = await f.repository.syncHead('note');
      await f.repository.saveNotebook(
        projection('newer-edit').toSnapshot().notebooks.single,
      );
      await expectLater(
        f.merge(expected),
        throwsA(isA<StoreConflictException>()),
      );
      expect((await f.repository.loadNotebook('note')).title, 'newer-edit');
      expect(await f.repository.syncMergeCommit('conflict'), isNull);
      final latest = await f.business.readMergeLocal(
        'conflict',
        'notebook/note',
      );
      f.store.failNextCommit = true;
      await expectLater(f.merge(latest), throwsStateError);
      expect((await f.repository.syncHead('note'))!.contentId, head!.contentId);
      expect((await f.repository.loadNotebook('note')).title, 'newer-edit');
      expect(await f.repository.syncMergeCommit('conflict'), isNull);
      await f.merge(latest);
      expect((await f.repository.loadNotebook('note')).title, 'merged');
    },
    skip: !Platform.isWindows,
  );

  test('business epoch replacement rejects an old merge preview', () async {
    final f = await Fixture.create(sdk);
    addTearDown(f.repository.close);
    final expected = await f.business.readMergeLocal(
      'conflict',
      'notebook/note',
    );
    f.store.records['sync/business-epoch-v1'] = encodeJson({
      'version': 1,
      'epoch': 'restored-epoch',
    });
    await expectLater(
      f.merge(expected),
      throwsA(isA<StoreConflictException>()),
    );
    expect(await f.repository.syncMergeCommit('conflict'), isNull);
    expect((await f.repository.loadNotebook('note')).title, 'local-branch');
  }, skip: !Platform.isWindows);

  test('SDK reopen repairs committed merge and old receipt never reopens resolved conflict', () async {
    final f = await Fixture.create(sdk);
    var repositoryClosed = false;
    addTearDown(() async {
      if (!repositoryClosed) await f.repository.close();
    });
    final root = Directory('build/tool-temp/verification/note-sync-merge')
        .absolute;
    await root.create(recursive: true);
    final directory = await root.createTemp('sdk-');
    addTearDown(() => directory.delete(recursive: true));
    final options = NativeBatchOptions(
      databasePath: '${directory.path}/provider.sqlite',
      privateAttachmentRoot: '${directory.path}/attachments',
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'local',
      maxRecordBytes: 8 * 1024 * 1024,
      maxAttachmentBytes: 16 * 1024 * 1024,
    );
    await Directory(options.privateAttachmentRoot).create();
    var native = sdk.openBatchStore(options);
    try {
      var metadata = NoteSyncMetadata(sdk: sdk, store: native);
      final conflict = metadata.reconcileBusinessReceipt(
        result: f.original,
        revisions: f.revisions,
        catalogId: 'catalog',
        traversalBudget: 128,
      )!;
      final expected = await f.business.readMergeLocal(
        'conflict',
        'notebook/note',
      );
      // Use the SDK's real stable conflict identity in the business record.
      await f.business.readMergeLocal(
        conflict.metadata.conflictId,
        'notebook/note',
      );
      final result = await f.business.commitMerge(
        conflictId: conflict.metadata.conflictId,
        objectId: conflict.metadata.objectId,
        localRevision: conflict.metadata.localRevision,
        remoteRevision: conflict.metadata.remoteRevision,
        expectedLocal: expected,
        merged: projection('merged'),
      );
      // The process may exit here, between business commit and SDK publication.
      native.close();
      native = sdk.openBatchStore(options);
      await f.repository.close();
      repositoryClosed = true;
      final reopenedRepository = await LibraryRepository.open(store: f.store);
      addTearDown(reopenedRepository.close);
      final reopenedBusiness = NoteSyncBusiness(
        repository: reopenedRepository,
        sdk: sdk,
        replicaId: 'local',
        applicationId: 'note-app',
        spaceId: 'space',
      );
      final saved = (await reopenedBusiness.mergeCommitMetadata(
        result.conflictId,
      ))!;
      reconcileNoteSyncMerge(
        store: native,
        catalogId: 'catalog',
        record: native.conflictsList('catalog')!.conflicts.single,
        commit: saved.commit,
        revisions: saved.revisions,
      );
      expect(
        native.conflictsList('catalog')!.conflicts.single.metadata.state,
        NativeConflictState.resolved,
      );
      final seq = native.metadataSequence;
      native.close();
      native = sdk.openBatchStore(options);
      metadata = NoteSyncMetadata(sdk: sdk, store: native);
      final replay = metadata.reconcileBusinessReceipt(
        result: f.original,
        revisions: f.revisions,
        catalogId: 'catalog',
        traversalBudget: 128,
      )!;
      expect(replay.metadata.state, NativeConflictState.resolved);
      reconcileNoteSyncMerge(
        store: native,
        catalogId: 'catalog',
        record: replay,
        commit: saved.commit,
        revisions: saved.revisions,
      );
      expect(native.metadataSequence, seq);
      expect(
        (await reopenedBusiness.commitMerge(
          conflictId: result.conflictId,
          objectId: result.objectId,
          localRevision: result.localRevision,
          remoteRevision: result.remoteRevision,
          expectedLocal: expected,
          merged: projection('different-retry'),
        )).mergedContentId,
        result.mergedContentId,
      );
    } finally {
      native.close();
    }
  }, skip: !Platform.isWindows);
}

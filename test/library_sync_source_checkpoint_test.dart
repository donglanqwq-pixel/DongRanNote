import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';

import 'note_sync_application_test.dart' as fixtures;

class _PausedSourceStore extends MemoryKeyValueStore {
  final entered = Completer<void>(), released = Completer<void>();
  bool pause = false;
  int pageReads = 0;

  @override
  Future<Uint8List?> read(String key) async {
    if (key == 'page/note/page') {
      pageReads++;
      if (pause) {
        pause = false;
        entered.complete();
        await released.future;
      }
    }
    return super.read(key);
  }
}

Notebook _note({String? assetId}) => Notebook(
  id: 'note',
  title: '已保存内容',
  pages: [
    NotePage(
      id: 'page',
      objects: [
        if (assetId != null)
          NoteObject(id: 'image', type: ObjectType.image, assetId: assetId),
      ],
    ),
  ],
);

NoteSyncRevision _revision(Notebook note, String revisionId) {
  final projection = NoteSyncProjection.fromSnapshot(
    LibrarySnapshot(
      notebooks: [note],
      folders: const [],
      settings: const {},
      assets: const {},
      assetBytes: const {},
    ),
  );
  return NoteSyncRevision.fromMessage(
    NoteSyncMessage.snapshot(
      projection: projection,
      revisionId: revisionId,
      version: const {'local': 1},
    ),
    projection: projection,
  );
}

LibrarySyncNoteChange _change(
  NoteSyncRevision revision,
  CommittedNoteSyncRead read,
) => LibrarySyncNoteChange(
  update: NoteSyncRevisionUpdate(
    revision: revision,
    expectedHead: null,
    selectHead: true,
  ),
  localRead: read,
  applyToLibrary: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'local preferences do not cancel cold source or attachment reads',
    () async {
      final raw = _PausedSourceStore();
      var repo = await LibraryRepository.open(store: raw);
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2]),
        filename: 'a',
      );
      final note = _note(assetId: asset.id);
      await repo.saveNotebook(note);
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: raw);
      addTearDown(repo.close);
      final sourceRevision = repo.syncSourceRevision;
      final catalogRevision = repo.committedCatalogRevision;
      raw.pause = true;
      final pending = repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      await raw.entered.future;
      await repo.markOpened('note');
      await repo.saveSettings({'theme': 'dark'});
      raw.released.complete();
      final read = (await pending)!;
      expect(read.notebook.toJson(), note.toJson());
      expect(repo.syncSourceRevision, sourceRevision);
      expect(repo.committedCatalogRevision, greaterThan(catalogRevision));
      await repo.markOpened('note');
      expect(
        await repo.readSyncAttachment(
          read,
          asset.id,
          shouldContinue: () => true,
        ),
        [1, 2],
      );
      expect(raw.pageReads, 1);
    },
  );

  test('source retention tolerates preferences; application keeps full guard', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final note = _note();
    await repo.saveNotebook(note);
    final catalog = await repo.captureSyncCatalog();
    final read = (await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    ))!;
    final grouping = await repo.readLibrarySyncGrouping();
    final revision = _revision(note, 'source');
    await repo.markOpened('note');
    await repo.saveSettings({'theme': 'dark'});
    await repo.retainLibrarySyncRevisions(
      checkpoint: catalog,
      workingRevisionIds: {revision.contentId},
      notebooks: [_change(revision, read)],
      folders: const [],
      grouping: grouping,
      groups: const [
        ['notebook/note'],
      ],
    );
    expect((await repo.syncHead('note'))!.contentId, revision.contentId);
    expect(repo.settings['theme'], 'dark');
    expect(repo.recent, contains('note'));
    await expectLater(
      repo.commitLibrarySyncApplication(
        checkpoint: catalog,
        result: fixtures.receipt(catalog.businessEpoch),
        notebooks: const [],
        folders: const [],
      ),
      throwsA(isA<StoreConflictException>()),
    );
    // Single-note revision/application/merge callers retain the full guard too.
    await expectLater(
      repo.saveSyncRevision(
        update: _change(revision, read).update,
        expectedBusinessEpoch: catalog.businessEpoch,
        expectedRestoreEpoch: catalog.restoreEpoch,
        localRead: read,
      ),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      repo.commitSyncApplication(
        noteId: note.id,
        result: fixtures.receipt(catalog.businessEpoch),
        expectedRestoreEpoch: catalog.restoreEpoch,
        localRead: read,
        syncRecords: const {},
      ),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      repo.commitSyncMerge(
        result: NoteSyncMergeCommit(
          conflictId: 'conflict',
          objectId: 'notebook/note',
          localRevision: revision.contentId,
          remoteRevision: revision.contentId,
          businessEpoch: catalog.businessEpoch,
          replicaId: 'local',
          mergedContentId: revision.contentId,
          revisionContentIds: [revision.contentId],
        ),
        update: _change(revision, read).update,
        retainedLocal: null,
        localRead: read,
      ),
      throwsA(isA<StoreConflictException>()),
    );
  });

  test(
    'source-only checkpoint still rejects a changed revision head',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final note = _note();
      await repo.saveNotebook(note);
      final catalog = await repo.captureSyncCatalog();
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      final grouping = await repo.readLibrarySyncGrouping();
      final winner = _revision(note, 'winner');
      final stale = _revision(note, 'stale');
      await repo.saveSyncRevision(
        update: _change(winner, read).update,
        expectedBusinessEpoch: catalog.businessEpoch,
        expectedRestoreEpoch: catalog.restoreEpoch,
        localRead: read,
      );
      await repo.markOpened('note');
      expect(repo.syncSourceRevision, catalog.syncSourceRevision);
      await expectLater(
        repo.retainLibrarySyncRevisions(
          checkpoint: catalog,
          workingRevisionIds: {stale.contentId},
          notebooks: [_change(stale, read)],
          folders: const [],
          grouping: grouping,
          groups: const [
            ['notebook/note'],
          ],
        ),
        throwsA(isA<StoreConflictException>()),
      );
      expect((await repo.syncHead('note'))!.contentId, winner.contentId);
      expect(await repo.readSyncRevision(stale.contentId), isNull);
    },
  );

  for (final mutation in ['save', 'folder', 'asset', 'restore']) {
    test('source retention rejects actual $mutation after capture', () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final note = _note();
      await repo.saveNotebook(note);
      final backup = mutation == 'restore' ? await repo.exportBackup() : null;
      final catalog = await repo.captureSyncCatalog();
      final read = (await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      ))!;
      final grouping = await repo.readLibrarySyncGrouping();
      final revision = _revision(note, 'source');
      switch (mutation) {
        case 'save':
          await repo.saveNotebook(note.copyWith(title: '新内容'));
        case 'folder':
          await repo.createFolder('新文件夹');
        case 'asset':
          await repo.putAsset(Uint8List.fromList([3]), filename: 'new');
        case 'restore':
          await repo.restoreBackup(backup!, replace: true);
      }
      await expectLater(
        repo.retainLibrarySyncRevisions(
          checkpoint: catalog,
          workingRevisionIds: {revision.contentId},
          notebooks: [_change(revision, read)],
          folders: const [],
          grouping: grouping,
          groups: const [
            ['notebook/note'],
          ],
        ),
        throwsA(isA<StoreConflictException>()),
      );
      expect(await repo.syncHead('note'), isNull);
    });
  }

  test(
    'external preference commit still fails physical catalog validation',
    () async {
      final raw = _PausedSourceStore();
      final writer = await LibraryRepository.open(store: raw);
      addTearDown(writer.close);
      await writer.saveNotebook(_note());
      final reader = await LibraryRepository.openCatalog(store: raw);
      addTearDown(reader.close);
      raw.pause = true;
      final pending = reader.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      final rejected = expectLater(
        pending,
        throwsA(isA<StoreConflictException>()),
      );
      await raw.entered.future;
      await writer.markOpened('note');
      raw.released.complete();
      await rejected;
    },
  );

  test(
    'outgoing capture completes once when preferences change during cold read',
    () async {
      final raw = _PausedSourceStore();
      var repo = await LibraryRepository.open(store: raw);
      final note = _note();
      await repo.saveNotebook(note);
      await repo.close();
      repo = await LibraryRepository.openCatalog(store: raw);
      addTearDown(repo.close);
      final business = NoteSyncBusiness(
        repository: repo,
        sdk: loadNoteSyncSdk(
          packagedLibraryPath: File(
            'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
          ).absolute.path,
        ),
        replicaId: 'local',
        applicationId: 'note-app',
        spaceId: 'space',
      );
      raw.pause = true;
      var accepted = 0;
      final pending = business.withPreparedLibrary((prepared) async {
        accepted++;
        return prepared;
      }, saveEditors: false);
      await raw.entered.future;
      await repo.markOpened('note');
      await repo.saveSettings({'theme': 'dark'});
      raw.released.complete();
      final prepared = await pending;
      expect(accepted, 1);
      expect(prepared.headContentIds.keys, ['notebook/note']);
      expect(raw.pageReads, 1);
      final retry = await business.withPreparedLibrary(
        (p) async => p,
        saveEditors: false,
      );
      expect(retry.message().encode(), prepared.message().encode());
      expect(raw.pageReads, 1);
    },
    skip: !Platform.isWindows,
  );
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/folder_sync_revision.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

import 'note_sync_application_test.dart' as fixtures;
import 'note_sync_revision_test.dart' show ObservedStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, directory;
  late LibraryRepository repo;
  late ObservedStore observed;
  Future<void> open() async {
    observed = ObservedStore(
      await PageBlockStore.open(await FileKeyValueStore.open(directory)),
    );
    repo = await LibraryRepository.openCatalog(store: observed);
  }

  setUp(() async {
    root = Directory('build/tool-temp').absolute;
    await root.create(recursive: true);
    directory = await root.createTemp('library-sync-transactions-');
    await open();
  });
  tearDown(() async {
    await repo.close();
    if (directory.absolute.parent.path != root.path) {
      throw StateError('Unsafe cleanup');
    }
    await directory.delete(recursive: true);
  });
  NoteFolderSyncRevision folderRevision(
    NoteFolder? folder, {
    String id = 'f',
  }) => NoteFolderSyncRevision.fromMessage(
    folder == null
        ? NoteFolderSyncMessage.delete(
            folderId: id,
            revisionId: 'folder-r1',
            version: {'remote': 1},
          )
        : NoteFolderSyncMessage.upsert(
            folder: folder,
            revisionId: 'folder-r1',
            version: {'remote': 1},
          ),
  );

  test('related notebook folder heads bodies and original proof publish once across native reopen', () async {
    final local = fixtures.note('before');
    await repo.saveNotebook(local);
    final folder = const NoteFolder(id: 'f', name: '远端目录');
    final next = local.copyWith(title: 'after', folderId: folder.id);
    final projection = NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [next],
        folders: [folder],
        settings: {},
        assets: {},
        assetBytes: {},
      ),
    );
    final revision = NoteSyncRevision.fromMessage(
      NoteSyncMessage.snapshot(
        projection: projection,
        revisionId: 'note-r1',
        version: {'remote': 1},
      ),
      projection: projection,
    );
    final folderBody = folderRevision(folder);
    final checkpoint = await repo.captureSyncCatalog();
    final proof = fixtures.receipt(checkpoint.businessEpoch);
    final read = await repo.readCommittedSyncNote(
      'note',
      shouldContinue: () => true,
    );
    final notes = [
      LibrarySyncNoteChange(
        update: NoteSyncRevisionUpdate(
          revision: revision,
          expectedHead: null,
          selectHead: true,
        ),
        localRead: read,
        applyToLibrary: true,
      ),
    ];
    final folders = [
      LibrarySyncFolderChange(
        update: NoteFolderSyncRevisionUpdate(
          revision: folderBody,
          expectedHead: null,
          selectHead: true,
        ),
        applyToLibrary: true,
      ),
    ];
    // Failure leaves no partial folder, current head, retained body or proof.
    observed.fail = true;
    await expectLater(
      repo.commitLibrarySyncApplication(
        checkpoint: checkpoint,
        result: proof,
        notebooks: notes,
        folders: folders,
      ),
      throwsStateError,
    );
    expect(repo.folder('f'), isNull);
    expect((await repo.loadNotebook('note')).title, 'before');
    expect(await repo.lookupSyncApplication(proof.key), isNull);
    expect(await repo.readSyncRevision(revision.contentId), isNull);
    expect(await repo.readSyncFolderRevision(folderBody.contentId), isNull);
    await repo.commitLibrarySyncApplication(
      checkpoint: checkpoint,
      result: proof,
      notebooks: notes,
      folders: folders,
    );
    expect(observed.lastWrites, containsAll(['catalog', 'notebook/note']));
    expect(
      observed.lastWrites.where((k) => k.startsWith('sync/applied-v1/')),
      hasLength(1),
    );
    await repo.close();
    await open();
    expect((await repo.loadNotebook('note')).folderId, 'f');
    expect(repo.folder('f')!.name, folder.name);
    expect((await repo.syncHead('note'))!.contentId, revision.contentId);
    expect((await repo.syncFolderHead('f'))!.contentId, folderBody.contentId);
    expect(
      (await repo.lookupSyncApplication(proof.key))!.toJson(),
      proof.toJson(),
    );
    // Original proof wins before an obsolete/foreign preparation is inspected.
    final replay = await repo.commitLibrarySyncApplication(
      checkpoint: checkpoint,
      result: fixtures.receipt(checkpoint.businessEpoch, digest: 2),
      notebooks: notes,
      folders: folders,
    );
    expect(replay.toJson(), proof.toJson());
    expect(await repo.readSyncRevision(revision.contentId), isNotNull);
    expect(await repo.readSyncFolderRevision(folderBody.contentId), isNotNull);
  });

  test('deleting a folder cannot orphan a local notebook and branch-only custody does not alter catalog', () async {
    final folder = await repo.createFolder('local');
    final note = fixtures.note('unseen local').copyWith(folderId: folder.id);
    await repo.saveNotebook(note);
    final checkpoint = await repo.captureSyncCatalog();
    final revision = folderRevision(null, id: folder.id);
    final result = fixtures.receipt(checkpoint.businessEpoch);
    await expectLater(
      repo.commitLibrarySyncApplication(
        checkpoint: checkpoint,
        result: result,
        notebooks: [],
        folders: [
          LibrarySyncFolderChange(
            update: NoteFolderSyncRevisionUpdate(
              revision: revision,
              expectedHead: null,
              selectHead: true,
            ),
            applyToLibrary: true,
          ),
        ],
      ),
      throwsA(isA<StoreConflictException>()),
    );
    expect(await repo.readSyncFolderRevision(revision.contentId), isNull);
    expect(await repo.lookupSyncApplication(result.key), isNull);
    await repo.commitLibrarySyncApplication(
      checkpoint: checkpoint,
      result: result,
      notebooks: [],
      folders: [
        LibrarySyncFolderChange(
          update: NoteFolderSyncRevisionUpdate(
            revision: revision,
            expectedHead: null,
            selectHead: false,
          ),
          applyToLibrary: false,
        ),
      ],
    );
    expect(observed.lastWrites, isNot(contains('catalog')));
    expect(identical(await repo.loadNotebook('note'), note), isTrue);
    expect(repo.folder(folder.id), folder);
    expect(await repo.syncFolderHead(folder.id), isNull);
    expect(await repo.readSyncFolderRevision(revision.contentId), isNotNull);
  });

  test(
    'effective folder graph rejects cycle introduced with unchanged local edge',
    () async {
      final a = await repo.createFolder('A');
      final b = await repo.createFolder('B', parentId: a.id);
      final checkpoint = await repo.captureSyncCatalog();
      final revision = folderRevision(a.copyWith(parentId: b.id));
      await expectLater(
        repo.commitLibrarySyncApplication(
          checkpoint: checkpoint,
          result: fixtures.receipt(checkpoint.businessEpoch),
          notebooks: [],
          folders: [
            LibrarySyncFolderChange(
              update: NoteFolderSyncRevisionUpdate(
                revision: revision,
                expectedHead: null,
                selectHead: true,
              ),
              applyToLibrary: true,
            ),
          ],
        ),
        throwsA(isA<StoreConflictException>()),
      );
      expect(repo.folder(a.id)!.parentId, isNull);
      expect(await repo.readSyncFolderRevision(revision.contentId), isNull);
    },
  );

  test('stale entire-library checkpoint rejects preparation after unrelated local move', () async {
    final a = await repo.createFolder('A');
    final b = await repo.createFolder('B');
    final checkpoint = await repo.captureSyncCatalog();
    final revision = folderRevision(a.copyWith(name: 'remote A'));
    await repo.moveFolder(b.id, a.id);
    await expectLater(
      repo.commitLibrarySyncApplication(
        checkpoint: checkpoint,
        result: fixtures.receipt(checkpoint.businessEpoch),
        notebooks: [],
        folders: [
          LibrarySyncFolderChange(
            update: NoteFolderSyncRevisionUpdate(
              revision: revision,
              expectedHead: null,
              selectHead: true,
            ),
            applyToLibrary: true,
          ),
        ],
      ),
      throwsA(isA<StoreConflictException>()),
    );
    expect(repo.folder(a.id)!.name, 'A');
  });
}

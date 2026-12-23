import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/folder_sync_revision.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

NoteFolderSyncRevision revision(
  NoteFolder folder,
  String id, {
  Map<String, int> version = const {'device': 1},
}) => NoteFolderSyncRevision.fromMessage(
  NoteFolderSyncMessage.upsert(
    folder: folder,
    revisionId: id,
    version: version,
  ),
);

Future<void> save(
  LibraryRepository repo,
  NoteFolderSyncRevision value, {
  NoteFolderSyncHead? head,
  bool select = true,
}) async {
  await repo.saveSyncFolderRevision(
    update: NoteFolderSyncRevisionUpdate(
      revision: value,
      expectedHead: head,
      selectHead: select,
    ),
    expectedBusinessEpoch: await repo.syncBusinessEpoch(),
    expectedRestoreEpoch: repo.restoreEpoch,
    expectedFolder: repo.folder(value.folderId),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('native folder revision custody', () {
    late Directory root, directory;
    late LibraryRepository repo;
    Future<void> open() async {
      repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(directory),
        ),
      );
    }

    setUp(() async {
      root = Directory('build/tool-temp').absolute;
      await root.create(recursive: true);
      directory = await root.createTemp('folder-revisions-');
      await open();
    });
    tearDown(() async {
      await repo.close();
      if (directory.absolute.parent.path != root.path) {
        throw StateError('Unsafe cleanup');
      }
      await directory.delete(recursive: true);
    });

    test(
      'body index and old head survive reopen and whole library restore',
      () async {
        final parent = await repo.createFolder('父目录');
        final folder = await repo.createFolder('中文资料', parentId: parent.id);
        final backup = await repo.exportBackup();
        final first = revision(folder, 'first', version: {'z': 0, 'device': 1});
        await save(repo, first);
        final head = (await repo.syncFolderHead(folder.id))!;
        final epoch = await repo.syncBusinessEpoch();
        await repo.close();
        await open();
        expect(
          (await repo.readSyncFolderRevision(first.contentId))!.message
              .toJson(),
          first.message.toJson(),
        );
        expect(
          (await repo.readSyncFolderRevisionVersion(folder.id, {
            'device': 1,
            'other': 0,
          }))!.contentId,
          first.contentId,
        );
        await repo.restoreBackup(backup, replace: true);
        expect(await repo.syncBusinessEpoch(), isNot(epoch));
        expect((await repo.syncFolderHead(folder.id))!.toJson(), head.toJson());
        expect(
          (await repo.readSyncFolderRevision(first.contentId))!.message
              .toJson(),
          first.message.toJson(),
        );
        expect(
          (await repo.readSyncFolderRevisionVersion(folder.id, {
            'device': 1,
          }))!.contentId,
          first.contentId,
        );
      },
    );

    test(
      'branch custody does not change business folder or current head',
      () async {
        final folder = await repo.createFolder('current');
        final first = revision(folder, 'first');
        await save(repo, first);
        final head = (await repo.syncFolderHead(folder.id))!;
        final branch = revision(
          folder.copyWith(name: 'branch'),
          'branch',
          version: {'remote': 1},
        );
        await save(repo, branch, head: head, select: false);
        expect(repo.folder(folder.id)!.toJson(), folder.toJson());
        expect((await repo.syncFolderHead(folder.id))!.toJson(), head.toJson());
        expect(
          (await repo.readSyncFolderRevision(branch.contentId))!
              .message
              .folder!
              .name,
          'branch',
        );
        await expectLater(
          save(repo, branch, head: head),
          throwsA(isA<StoreConflictException>()),
        );
        await expectLater(
          save(repo, first),
          throwsA(isA<StoreConflictException>()),
        );
      },
    );

    test('stale local metadata and epochs cannot publish', () async {
      final folder = await repo.createFolder('before');
      final first = revision(folder, 'first');
      final epoch = await repo.syncBusinessEpoch();
      final restoreEpoch = repo.restoreEpoch;
      await repo.renameFolder(folder.id, 'after');
      Future<void> attempt({
        NoteFolder? expected,
        String? business,
        int? restore,
      }) => repo.saveSyncFolderRevision(
        update: NoteFolderSyncRevisionUpdate(
          revision: first,
          expectedHead: null,
          selectHead: false,
        ),
        expectedBusinessEpoch: business ?? epoch,
        expectedRestoreEpoch: restore ?? restoreEpoch,
        expectedFolder: expected,
      );
      await expectLater(
        attempt(expected: folder),
        throwsA(isA<StoreConflictException>()),
      );
      await expectLater(attempt(), throwsA(isA<StoreConflictException>()));
      await expectLater(
        attempt(expected: repo.folder(folder.id), business: 'stale'),
        throwsA(isA<StoreConflictException>()),
      );
      await expectLater(
        attempt(expected: repo.folder(folder.id), restore: restoreEpoch + 1),
        throwsA(isA<StoreConflictException>()),
      );
      expect(await repo.readSyncFolderRevision(first.contentId), isNull);
    });

    test('same vector different identity and same identity different body are rejected', () async {
      final folder = await repo.createFolder('current');
      final first = revision(folder, 'first');
      await save(repo, first);
      final head = await repo.syncFolderHead(folder.id);
      await save(repo, first, head: head);
      final duplicate = revision(
        folder,
        'other',
        version: {'zero': 0, 'device': 1},
      );
      await expectLater(
        save(repo, duplicate, head: head),
        throwsA(isA<StoreConflictException>()),
      );
      final changed = revision(folder.copyWith(name: 'changed'), 'first');
      await expectLater(
        save(repo, changed, head: head, select: false),
        throwsA(isA<StoreConflictException>()),
      );
      expect(await repo.readSyncFolderRevision(duplicate.contentId), isNull);
      expect(
        (await repo.readSyncFolderRevisionVersion(folder.id, {
          'device': 1,
        }))!.contentId,
        first.contentId,
      );
      expect((await repo.syncFolderHead(folder.id))!.toJson(), head!.toJson());
    });

    test(
      'existing index with missing body is damage, including save retry',
      () async {
        final folder = await repo.createFolder('current');
        final first = revision(folder, 'first');
        await save(repo, first);
        final head = await repo.syncFolderHead(folder.id);
        await repo.store.commit(
          {},
          deletes: {
            'sync/folder-revisions-v1/${first.contentId.split(':').last}/body',
          },
        );
        await expectLater(
          repo.readSyncFolderRevisionVersion(folder.id, {'device': 1}),
          throwsFormatException,
        );
        await expectLater(save(repo, first, head: head), throwsFormatException);
        expect(await repo.readSyncFolderRevision(first.contentId), isNull);
      },
    );

    test('index and body reject mismatched identities and vectors', () async {
      final folder = await repo.createFolder('current');
      final first = revision(folder, 'first');
      await save(repo, first);
      final indexKey = (await repo.store.keys()).singleWhere(
        (key) => key.startsWith('sync/folder-revision-versions-v1/'),
      );
      final index = decodeJsonMap((await repo.store.read(indexKey))!);
      for (final damaged in [
        {...index, 'folderId': 'wrong'},
        {
          ...index,
          'version': {'device': 2},
        },
        {
          ...index,
          'version': {'device': 1, 'zero': 0},
        },
        {...index, 'schemaVersion': 1.0},
        {...index, 'extra': true},
      ]) {
        await repo.store.commit({indexKey: encodeJson(damaged)});
        await expectLater(
          repo.readSyncFolderRevisionVersion(folder.id, {'device': 1}),
          throwsFormatException,
        );
      }
      await repo.store.commit({indexKey: encodeJson(index)});
      final bodyKey =
          'sync/folder-revisions-v1/${first.contentId.split(':').last}/body';
      await repo.store.commit({
        bodyKey: encodeJson({...first.message.toJson(), 'revisionId': 'wrong'}),
      });
      await expectLater(
        repo.readSyncFolderRevision(first.contentId),
        throwsFormatException,
      );
      await expectLater(
        repo.readSyncFolderRevisionVersion(folder.id, {'device': 1}),
        throwsFormatException,
      );
      await repo.store.commit({
        bodyKey: encodeJson({
          ...first.message.toJson(),
          'version': {'device': 2},
        }),
      });
      await expectLater(
        repo.readSyncFolderRevisionVersion(folder.id, {'device': 1}),
        throwsFormatException,
      );
    });

    test(
      'delete custody requires confirmed absence and strict head schema',
      () async {
        final value = NoteFolderSyncRevision.fromMessage(
          NoteFolderSyncMessage.delete(
            folderId: 'gone',
            revisionId: 'delete',
            version: {'device': 1},
          ),
        );
        await save(repo, value);
        expect(
          (await repo.readSyncFolderRevision(value.contentId))!.deleted,
          isTrue,
        );
        final head = (await repo.syncFolderHead('gone'))!;
        expect(
          NoteFolderSyncHead.fromJson(head.toJson()).toJson(),
          head.toJson(),
        );
        for (final json in [
          {...head.toJson(), 'schemaVersion': 2},
          {...head.toJson(), 'schemaVersion': 1.0},
          {...head.toJson(), 'extra': true},
          {...head.toJson(), 'contentId': 'invalid'},
        ]) {
          expect(
            () => NoteFolderSyncHead.fromJson(json),
            throwsFormatException,
          );
        }
        expect(
          await repo.readSyncFolderRevisionVersion('gone', {'device': 2}),
          isNull,
        );
      },
    );
  });

  test('failed memory commit leaves no folder body head or index', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.openCatalog(store: store);
    try {
      final folder = await repo.createFolder('current');
      final first = revision(folder, 'first');
      await repo.syncBusinessEpoch();
      final before = await store.keys();
      store.failNextCommit = true;
      await expectLater(save(repo, first), throwsStateError);
      expect(await store.keys(), before);
      expect(await repo.syncFolderHead(folder.id), isNull);
      expect(await repo.readSyncFolderRevision(first.contentId), isNull);
      expect(
        await repo.readSyncFolderRevisionVersion(folder.id, {'device': 1}),
        isNull,
      );
      expect(repo.folder(folder.id)!.toJson(), folder.toJson());
      await save(repo, first);
      expect(
        (await repo.syncFolderHead(folder.id))!.contentId,
        first.contentId,
      );
    } finally {
      await repo.close();
    }
  });
}

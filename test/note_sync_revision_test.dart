import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

import 'note_sync_application_test.dart' as fixtures;

class ObservedStore implements KeyValueStore {
  ObservedStore(this.inner);
  final KeyValueStore inner;
  bool fail = false;
  Set<String> lastWrites = {};
  @override
  Future<Uint8List?> read(String key) => inner.read(key);
  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> close() => inner.close();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (fail) {
      fail = false;
      throw StateError('Injected failure before real file commit');
    }
    await inner.commit(writes, deletes: deletes);
    lastWrites = writes.keys.toSet();
  }
}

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
    directory = await root.createTemp('note-revisions-');
    await open();
  });
  tearDown(() async {
    await repo.close();
    if (directory.absolute.parent.path != root.path) {
      throw StateError('Unsafe cleanup');
    }
    await directory.delete(recursive: true);
  });
  Future<CommittedNoteSyncRead> read() async =>
      (await repo.readCommittedSyncNote('note', shouldContinue: () => true))!;
  NoteSyncRevision revision(
    Notebook note,
    String id, {
    Map<String, AssetRecord> assets = const {},
    Map<String, Uint8List> bytes = const {},
    Map<String, int> version = const {'device': 1},
  }) {
    final projection = NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [note],
        folders: [],
        settings: {},
        assets: assets,
        assetBytes: bytes,
      ),
    );
    return NoteSyncRevision.fromMessage(
      NoteSyncMessage.snapshot(
        projection: projection,
        revisionId: id,
        version: version,
      ),
      projection: projection,
    );
  }

  Future<void> save(
    NoteSyncRevision value, {
    NoteSyncHead? head,
    bool select = true,
  }) async {
    await repo.saveSyncRevision(
      update: NoteSyncRevisionUpdate(
        revision: value,
        expectedHead: head,
        selectHead: select,
      ),
      expectedBusinessEpoch: await repo.syncBusinessEpoch(),
      expectedRestoreEpoch: repo.restoreEpoch,
      localRead: repo.catalogEntry('note') == null ? null : await read(),
    );
  }

  test(
    'complete ink text and attachments survive native reopen and restore',
    () async {
      final bytes = Uint8List.fromList([1, 7, 255]);
      final asset = await repo.putAsset(bytes, filename: '中文.png');
      final note = fixtures
          .note('原文')
          .copyWith(
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  NoteObject(id: 'text', type: ObjectType.text, text: '完整中文'),
                  NoteObject(
                    id: 'ink',
                    type: ObjectType.ink,
                    points: [
                      const InkPoint(
                        1.23456789,
                        2.5,
                        time: 3,
                        pressure: .7,
                        tilt: .4,
                        orientation: .6,
                      ),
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
      await repo.saveNotebook(note);
      final backup = await repo.exportBackup();
      final value = revision(
        note,
        'r1',
        assets: {asset.id: asset},
        bytes: {asset.id: bytes},
      );
      await save(value);
      final head = (await repo.syncHead('note'))!;
      final epoch = await repo.syncBusinessEpoch();
      await repo.close();
      await open();
      final stored = (await repo.readSyncRevision(value.contentId))!;
      expect(
        stored.projection!.toSnapshot().notebooks.single.toJson(),
        note.toJson(),
      );
      expect(stored.projection!.attachments[asset.id], bytes);
      expect(stored.contentId, NoteSyncRevision.contentIdFor('note', 'r1'));
      await repo.restoreBackup(backup, replace: true);
      expect(await repo.syncBusinessEpoch(), isNot(epoch));
      expect((await repo.syncHead('note'))!.toJson(), head.toJson());
      expect(
        (await repo.readSyncRevision(value.contentId))!.message.encode(),
        value.message.encode(),
      );
    },
  );

  test(
    'business body head and receipt share one commit and failure leaves none',
    () async {
      await repo.saveNotebook(fixtures.note('local'));
      final epoch = await repo.syncBusinessEpoch();
      final local = await read();
      final remote = fixtures.note('remote');
      final value = revision(remote, 'remote-r1');
      final result = fixtures.receipt(epoch);
      Future<void> apply() => repo.commitSyncApplication(
        noteId: 'note',
        result: result,
        expectedRestoreEpoch: repo.restoreEpoch,
        localRead: local,
        syncRecords: {},
        snapshot: fixtures.snapshot(remote),
        revisionUpdate: NoteSyncRevisionUpdate(
          revision: value,
          expectedHead: null,
          selectHead: true,
        ),
      );
      observed.fail = true;
      await expectLater(apply(), throwsStateError);
      expect(await repo.readSyncRevision(value.contentId), isNull);
      expect(
        await repo.readSyncRevisionVersion('note', value.message.version),
        isNull,
      );
      expect(await repo.syncHead('note'), isNull);
      expect(await repo.lookupSyncApplication(result.key), isNull);
      expect((await repo.loadNotebook('note')).title, 'local');
      await apply();
      expect(
        observed.lastWrites,
        containsAll([
          'catalog',
          'notebook/note',
          'page/note/page',
          'sync/revisions-v1/${value.contentId.split(':').last}/body',
        ]),
      );
      expect(
        observed.lastWrites.any((k) => k.startsWith('sync/heads-v1/')),
        isTrue,
      );
      expect(
        observed.lastWrites.any((k) => k.startsWith('sync/applied-v1/')),
        isTrue,
      );
      expect(
        observed.lastWrites.any(
          (k) => k.startsWith('sync/revision-versions-v1/'),
        ),
        isTrue,
      );
      await repo.close();
      await open();
      expect((await repo.loadNotebook('note')).title, 'remote');
      expect(
        (await repo.readSyncRevision(value.contentId))!.contentId,
        value.contentId,
      );
      expect((await repo.syncHead('note'))!.businessEpoch, epoch);
      expect(
        (await repo.lookupSyncApplication(result.key))!.toJson(),
        result.toJson(),
      );
    },
  );

  test(
    'immutable identity, branch custody and head CAS are enforced',
    () async {
      final note = fixtures.note('local');
      await repo.saveNotebook(note);
      final first = revision(note, 'r1');
      await save(first);
      final head = (await repo.syncHead('note'))!;
      await save(first, head: head);
      final other = revision(note.copyWith(title: 'different'), 'r1');
      await expectLater(
        save(other, head: head),
        throwsA(isA<StoreConflictException>()),
      );
      final branch = revision(
        note.copyWith(title: 'branch'),
        'r2',
        version: {'device': 1, 'branch': 1},
      );
      await save(branch, head: head, select: false);
      expect((await repo.syncHead('note'))!.toJson(), head.toJson());
      expect((await repo.loadNotebook('note')).title, 'local');
      expect(
        (await repo.readSyncRevision(branch.contentId))!.projection!
            .toSnapshot()
            .notebooks
            .single
            .title,
        'branch',
      );
      await expectLater(save(branch), throwsA(isA<StoreConflictException>()));
      final stale = await read();
      await repo.renameNotebook('note', 'edited');
      await expectLater(
        repo.saveSyncRevision(
          update: NoteSyncRevisionUpdate(
            revision: branch,
            expectedHead: head,
            selectHead: true,
          ),
          expectedBusinessEpoch: await repo.syncBusinessEpoch(),
          expectedRestoreEpoch: repo.restoreEpoch,
          localRead: stale,
        ),
        throwsA(isA<StoreConflictException>()),
      );
    },
  );

  test(
    'published body with missing attachment fails rather than silently repairs',
    () async {
      final bytes = Uint8List.fromList([11, 22]);
      final asset = await repo.putAsset(bytes, filename: 'a.png');
      final note = fixtures
          .note('image')
          .copyWith(
            pages: [
              NotePage(
                id: 'page',
                objects: [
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
      final value = revision(
        note,
        'r1',
        assets: {asset.id: asset},
        bytes: {asset.id: bytes},
      );
      await save(value);
      final head = await repo.syncHead('note');
      final key = (await repo.store.keys()).singleWhere(
        (k) => k.startsWith('sync/revisions-v1/') && k.contains('/asset/'),
      );
      await repo.store.commit({}, deletes: {key});
      await expectLater(
        repo.readSyncRevision(value.contentId),
        throwsFormatException,
      );
      await expectLater(save(value, head: head), throwsFormatException);
    },
  );

  test('delete custody and head schema preserve explicit semantics', () async {
    final value = NoteSyncRevision.fromMessage(
      NoteSyncMessage.delete(
        noteId: 'note',
        revisionId: 'deleted',
        version: {'device': 1},
      ),
    );
    await save(value);
    expect((await repo.readSyncRevision(value.contentId))!.deleted, isTrue);
    expect((await repo.readSyncRevision(value.contentId))!.projection, isNull);
    final head = (await repo.syncHead('note'))!;
    expect(NoteSyncHead.fromJson(head.toJson()).toJson(), head.toJson());
    expect(
      () => NoteSyncHead.fromJson({...head.toJson(), 'schemaVersion': 2}),
      throwsFormatException,
    );
    expect(
      await repo.readSyncRevision(
        NoteSyncRevision.contentIdFor('note', 'missing'),
      ),
      isNull,
    );
    expect(
      () => NoteSyncRevision.fromMessage(
        NoteSyncMessage.snapshot(
          projection: NoteSyncProjection.fromSnapshot(
            fixtures.snapshot(fixtures.note('x')),
          ),
          revisionId: 'r',
          version: {},
        ),
      ),
      throwsArgumentError,
    );
  });
  test('locally retained A and B reopen by exact normalized version', () async {
    final a = fixtures.note('A');
    await repo.saveNotebook(a);
    final first = revision(a, 'a', version: {'z': 0, 'device': 1});
    await save(first);
    final head = await repo.syncHead('note');
    final b = a.copyWith(title: 'B');
    await repo.saveNotebook(b);
    final second = revision(b, 'b', version: {'device': 2});
    await save(second, head: head);
    await repo.close();
    await open();
    for (final value in [first, second]) {
      final actual = (await repo.readSyncRevisionVersion('note', {
        'unused': 0,
        ...value.message.version,
      }))!;
      expect(actual.contentId, value.contentId);
      expect(actual.message.encode(), value.message.encode());
      expect(
        actual.projection!.toSnapshot().notebooks.single.toJson(),
        value.projection!.toSnapshot().notebooks.single.toJson(),
      );
    }
    expect(await repo.readSyncRevisionVersion('note', {'device': 3}), isNull);
  });
  test(
    'same version with different revision identity cannot alter body or head',
    () async {
      final note = fixtures.note('original');
      await repo.saveNotebook(note);
      final first = revision(note, 'first');
      await save(first);
      final head = (await repo.syncHead('note'))!;
      final reused = revision(
        note.copyWith(title: 'replacement'),
        'reused',
        version: {'unused': 0, 'device': 1},
      );
      await expectLater(
        save(reused, head: head),
        throwsA(isA<StoreConflictException>()),
      );
      expect((await repo.syncHead('note'))!.toJson(), head.toJson());
      expect(await repo.readSyncRevision(reused.contentId), isNull);
      expect(
        (await repo.readSyncRevision(first.contentId))!.message.encode(),
        first.message.encode(),
      );
      expect(
        (await repo.readSyncRevisionVersion('note', {'device': 1}))!.contentId,
        first.contentId,
      );
    },
  );
  test('existing version index without body reports damage', () async {
    final note = fixtures.note('original');
    await repo.saveNotebook(note);
    final value = revision(note, 'first');
    await save(value);
    await repo.store.commit(
      {},
      deletes: {'sync/revisions-v1/${value.contentId.split(':').last}/body'},
    );
    await expectLater(
      repo.readSyncRevisionVersion('note', {'device': 1}),
      throwsFormatException,
    );
  });
}

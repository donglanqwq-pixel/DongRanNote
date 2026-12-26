import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/library_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';

class _CountingStore extends MemoryKeyValueStore {
  final reads = <String, int>{};

  @override
  Future<Uint8List?> read(String key) {
    reads.update(key, (count) => count + 1, ifAbsent: () => 1);
    return super.read(key);
  }
}

Notebook _note(String assetId, {double x = 1}) => Notebook(
  id: 'note',
  title: '笔记',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
  pages: [
    NotePage(
      id: 'page',
      objects: [
        NoteObject(
          id: 'ink',
          type: ObjectType.ink,
          points: [for (var i = 0; i < 6001; i++) InkPoint(x + i, 2)],
        ),
        NoteObject(id: 'image', type: ObjectType.image, assetId: assetId),
      ],
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _CountingStore raw;
  late LibraryRepository repo;
  late NoteSyncBusiness business;
  late String assetId;
  late NoteLibrarySyncMessage original;
  late Map<String, Uint8List> attachments;
  var counter = 0;

  setUp(() async {
    raw = _CountingStore();
    repo = await LibraryRepository.openCatalog(store: raw);
    final asset = await repo.putAsset(
      Uint8List.fromList([1, 2, 3]),
      filename: 'image.bin',
    );
    assetId = asset.id;
    await repo.saveNotebook(_note(assetId));
    await repo.close();
    repo = await LibraryRepository.openCatalog(store: raw);
    business = NoteSyncBusiness(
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
    await business.withPreparedLibrary((prepared) async {
      original = prepared.message();
      attachments = prepared.attachments(original);
    }, saveEditors: false);
    counter = 0;
    raw.reads.clear();
  });
  tearDown(() => repo.close());

  Future<NoteSyncCommitReceipt> applyOriginal() async {
    final key = NoteSyncCommitKey(
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'local',
      businessEpoch: await business.currentEpoch(),
      sourceReplicaId: 'remote',
      batchId: 'incoming-${++counter}',
      contentDigest: Uint8List.fromList(List.filled(32, counter)),
    );
    await business.apply(
      NoteSyncIncomingBatch(
        key: key,
        sourceDeviceId: 'remote-device',
        payload: original.encode(),
        attachments: attachments,
      ),
    );
    return (await business.lookup(key))!;
  }

  test('incoming planner reuses a retained projection but still reads the committed notebook and revision', () async {
    final before = await repo.syncHead('note');
    await applyOriginal();
    expect(raw.reads['asset/$assetId'] ?? 0, 0);
    expect(raw.reads['page/note/page'], greaterThan(0));
    expect(
      raw.reads.keys.any(
        (key) => key.startsWith('sync/revisions-v1/') && key.endsWith('/body'),
      ),
      isTrue,
    );
    expect((await repo.syncHead('note'))!.contentId, before!.contentId);
    expect(repo.notebook('note'), isNull);
  }, skip: !Platform.isWindows);

  test('a retained projection does not hide a causally newer notebook and new attachment', () async {
    final source = await LibraryRepository.openCatalog(
      store: MemoryKeyValueStore(),
    );
    addTearDown(source.close);
    final newBytes = Uint8List.fromList([9, 8, 7, 6]);
    final newAsset = await source.putAsset(newBytes, filename: 'new-image.bin');
    expect(newAsset.id, isNot(assetId));
    await source.saveNotebook(_note(newAsset.id, x: 19));
    final projection = NoteSyncProjection.fromSnapshot(
      (await source.readCommittedSyncSnapshot(
        'note',
        shouldContinue: () => true,
      ))!,
    );
    final previous = original.transactions.single.notebooks.single;
    final incoming = NoteSyncMessage.snapshot(
      projection: projection,
      revisionId: 'remote-newer',
      version: {...previous.version, 'remote': 1},
      parents: [previous.version],
    );
    final envelope = NoteLibrarySyncMessage(
      transactions: [
        NoteLibraryTransaction(id: 'remote-newer', notebooks: [incoming]),
      ],
    );
    final key = NoteSyncCommitKey(
      applicationId: 'note-app',
      spaceId: 'space',
      replicaId: 'local',
      businessEpoch: await business.currentEpoch(),
      sourceReplicaId: 'remote',
      batchId: 'incoming-newer',
      contentDigest: Uint8List.fromList(List.filled(32, 42)),
    );
    raw.reads.clear();
    await business.apply(
      NoteSyncIncomingBatch(
        key: key,
        sourceDeviceId: 'remote-device',
        payload: envelope.encode(),
        attachments: projection.attachments,
      ),
    );

    // Reconstructing the old projection would read its original attachment.
    // The planner must still read the committed pages and validated head.
    expect(raw.reads['asset/$assetId'] ?? 0, 0);
    expect(raw.reads['page/note/page'], greaterThan(0));
    expect(await business.lookup(key), isNotNull);
    expect(
      (await repo.syncHead('note'))!.contentId,
      NoteSyncRevision.contentIdFor('note', 'remote-newer'),
    );
    final saved = await repo.loadNotebook('note');
    expect(saved.pages.single.objects.first.points.first.x, 19);
    expect(saved.pages.single.objects.last.assetId, newAsset.id);
    expect(await repo.readAsset(newAsset.id), orderedEquals(newBytes));
  }, skip: !Platform.isWindows);

  test(
    'a same-metadata local edit invalidates incoming projection reuse',
    () async {
      final before = (await repo.syncHead('note'))!;
      await repo.saveNotebook(_note(assetId, x: 9));
      raw.reads.clear();
      await applyOriginal();
      expect(raw.reads['asset/$assetId'], greaterThan(0));
      final after = (await repo.syncHead('note'))!;
      expect(after.contentId, isNot(before.contentId));
      final selected = (await repo.readSyncRevision(after.contentId))!;
      expect(
        selected.projection!
            .toSnapshot()
            .notebooks
            .single
            .pages
            .single
            .objects
            .first
            .points
            .first
            .x,
        9,
      );
    },
    skip: !Platform.isWindows,
  );

  test(
    'a changed selected head invalidates incoming projection reuse',
    () async {
      final head = (await repo.syncHead('note'))!;
      final old = (await repo.readSyncRevision(head.contentId))!;
      final read = await repo.readCommittedSyncNote(
        'note',
        shouldContinue: () => true,
      );
      final tombstone = NoteSyncRevision.fromMessage(
        NoteSyncMessage.delete(
          noteId: 'note',
          revisionId: 'other-head',
          version: {'local': old.message.version['local']! + 1},
          parents: [old.message.version],
        ),
      );
      await repo.saveSyncRevision(
        update: NoteSyncRevisionUpdate(
          revision: tombstone,
          expectedHead: head,
          selectHead: true,
        ),
        expectedBusinessEpoch: await business.currentEpoch(),
        expectedRestoreEpoch: repo.restoreEpoch,
        localRead: read,
      );
      raw.reads.clear();
      await applyOriginal();
      expect(raw.reads['asset/$assetId'], greaterThan(0));
      final selected = (await repo.readSyncRevision(
        (await repo.syncHead('note'))!.contentId,
      ))!;
      expect(selected.deleted, isFalse);
      expect(selected.contentId, isNot(tombstone.contentId));
    },
    skip: !Platform.isWindows,
  );

  test('replacement restore invalidates incoming projection reuse', () async {
    final backup = await repo.exportBackup();
    await repo.restoreBackup(backup, replace: true);
    raw.reads.clear();
    await applyOriginal();
    expect(raw.reads['asset/$assetId'], greaterThan(0));
  }, skip: !Platform.isWindows);

  test(
    'a retained proof never hides a missing selected revision body',
    () async {
      final head = (await repo.syncHead('note'))!;
      raw.records.remove(
        'sync/revisions-v1/${head.contentId.split(':').last}/body',
      );
      await expectLater(applyOriginal(), throwsFormatException);
    },
    skip: !Platform.isWindows,
  );
}

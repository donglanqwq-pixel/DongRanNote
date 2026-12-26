import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';

class _ReadCountingStore extends MemoryKeyValueStore {
  final reads = <String, int>{};
  void Function(String)? onRead;

  @override
  Future<Uint8List?> read(String key) {
    reads.update(key, (n) => n + 1, ifAbsent: () => 1);
    onRead?.call(key);
    return super.read(key);
  }
}

Notebook _note(String id, {double x = 1, String? assetId}) => Notebook(
  id: id,
  title: '同名笔记',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
  pages: [
    NotePage(
      id: '$id-page',
      objects: [
        NoteObject(
          id: '$id-ink',
          type: ObjectType.ink,
          points: [
            for (var i = 0; i < (id == 'large' ? 6001 : 1); i++)
              InkPoint(x + i, 2),
          ],
        ),
        if (assetId != null)
          NoteObject(id: '$id-image', type: ObjectType.image, assetId: assetId),
      ],
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('auto publication skips admitted independent groups, never a new route or failed admission', () async {
    final raw = _ReadCountingStore();
    final repo = await LibraryRepository.openCatalog(store: raw);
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
    await repo.saveNotebook(_note('a'));
    await repo.saveNotebook(_note('large'));
    Future<Map<String, String>> send(String route, {bool fail = false}) =>
        business.withPreparedLibrary(
          (prepared) async {
            if (fail) throw StateError('not accepted');
            return prepared.headContentIds;
          },
          automaticRoutes: [route],
          saveEditors: false,
        );
    final full = await send('one');
    final body =
        'sync/revisions-v1/${full['notebook/large']!.split(':').last}/body';
    await repo.saveNotebook(_note('a', x: 22));
    raw.reads.clear();
    final edits = await send('one');
    expect(edits.keys, ['notebook/a']);
    expect(edits['notebook/a'], isNot(full['notebook/a']));
    expect(raw.reads[body], isNull);

    // A separate publisher advances the selected head as an inbound commit
    // would. Only that note should cross the isolate boundary on re-publish.
    final other = NoteSyncBusiness(
      repository: repo,
      sdk: loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      ),
      replicaId: 'peer',
      applicationId: 'note-app',
      spaceId: 'space',
    );
    Future<Map<String, String>> advance(double x) async {
      await repo.saveNotebook(_note('a', x: x));
      return other.withPreparedLibrary(
        (prepared) async => prepared.headContentIds,
        saveEditors: false,
      );
    }

    final received = await advance(23);
    raw.reads.clear();
    expect(await send('one'), {'notebook/a': received['notebook/a']});
    expect(raw.reads[body], isNull);
    await advance(24);
    await advance(25);
    expect((await send('one')).keys, containsAll(full.keys));
    expect((await send('two')).keys, contains('notebook/large'));
    expect(raw.reads[body], greaterThan(0));
    await repo.saveNotebook(_note('a', x: 33));
    await expectLater(send('two', fail: true), throwsStateError);
    expect((await send('two')).keys, containsAll(full.keys));
  }, skip: !Platform.isWindows);
  test(
    'a superseded capture stops before reading unrelated large revisions',
    () async {
      final raw = _ReadCountingStore();
      final repo = await LibraryRepository.openCatalog(store: raw);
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
      await repo.saveNotebook(_note('a'));
      await repo.saveNotebook(_note('b'));
      await repo.saveNotebook(_note('large'));
      Future<Map<String, String>> prepare() => business.withPreparedLibrary(
        (prepared) async => prepared.headContentIds,
        saveEditors: false,
      );
      final before = await prepare();
      final largeKey =
          'sync/revisions-v1/${before['notebook/large']!.split(':').last}/body';
      raw.reads.clear();
      Future<void>? saved;
      raw.onRead = (key) {
        if (!key.startsWith('sync/revisions-v1/') || !key.endsWith('/body')) {
          return;
        }
        raw.onRead = null;
        saved = repo.saveNotebook(_note('a', x: 37));
      };
      await expectLater(prepare(), throwsA(isA<StoreConflictException>()));
      await saved!;
      expect(raw.reads[largeKey], isNull);
      final after = await prepare();
      expect(after['notebook/a'], isNot(before['notebook/a']));
      expect(after['notebook/large'], before['notebook/large']);
      expect(raw.reads[largeKey], greaterThan(0));
    },
    skip: !Platform.isWindows,
  );
  test(
    'newly published heads and their parent remain reusable after 36 edits',
    () async {
      final raw = _ReadCountingStore();
      final repo = await LibraryRepository.openCatalog(store: raw);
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
      for (var round = 0; round < 36; round++) {
        await repo.saveNotebook(_note('small', x: round.toDouble()));
        await business.withPreparedLibrary(
          (prepared) async => prepared.headContentIds,
          saveEditors: false,
        );
      }

      final head = (await repo.syncHead('small'))!;
      final current = (await repo.readSyncRevision(head.contentId))!;
      expect(current.message.parents, hasLength(1));
      final parentVersion = current.message.parents.single;
      final parent = (await repo.readSyncRevisionVersion(
        'small',
        parentVersion,
      ))!;
      expect(parent.contentId, isNot(current.contentId));
      String bodyKey(NoteSyncRevision revision) =>
          'sync/revisions-v1/${revision.contentId.split(':').last}/body';

      for (var read = 0; read < 3; read++) {
        raw.reads.clear();
        final rereadCurrent = await repo.readSyncRevision(head.contentId);
        final rereadParent = await repo.readSyncRevisionVersion(
          'small',
          parentVersion,
        );
        expect(
          identical(rereadCurrent, current),
          isTrue,
          reason: 'The current head must displace stale cache entries.',
        );
        expect(
          identical(rereadParent, parent),
          isTrue,
          reason: 'The single parent must stay reusable with the current head.',
        );
        expect(
          raw.reads[bodyKey(current)],
          1,
          reason: 'Object reuse must still reread and validate custody bytes.',
        );
        expect(
          raw.reads[bodyKey(parent)],
          1,
          reason: 'Parent reuse must still reread and validate custody bytes.',
        );
      }
    },
    skip: !Platform.isWindows,
  );
  test('retained catalog identity skips unchanged cold sources without hiding edits, heads, restore or corruption', () async {
    final raw = _ReadCountingStore();
    var repo = await LibraryRepository.openCatalog(store: raw);
    await repo.saveNotebook(_note('large'));
    await repo.saveNotebook(_note('small'));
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
    Future<Map<String, String>> prepare() => business.withPreparedLibrary(
      (p) async => p.headContentIds,
      saveEditors: false,
    );

    final first = await prepare();
    expect(raw.reads['page/large/large-page'], greaterThan(0));
    expect(repo.notebook('large'), isNull);
    final entry = repo.catalogEntry('large');
    raw.reads.clear();
    final second = await prepare();
    expect(second, first);
    expect(raw.reads['page/large/large-page'] ?? 0, 0);
    expect(
      raw.reads.keys.any(
        (k) => k.startsWith('sync/revisions-v1/') && k.endsWith('/body'),
      ),
      isTrue,
    );

    await repo.saveNotebook(_note('small', x: 3));
    raw.reads.clear();
    final editedSmall = await prepare();
    expect(identical(repo.catalogEntry('large'), entry), isTrue);
    expect(editedSmall['notebook/large'], first['notebook/large']);
    expect(editedSmall['notebook/small'], isNot(first['notebook/small']));
    expect(raw.reads['page/large/large-page'] ?? 0, 0);
    expect(repo.notebook('large'), isNull);

    // Equal title and timestamps do not identify saved content.
    await repo.saveNotebook(_note('large', x: 9));
    final editedLarge = await prepare();
    expect(editedLarge['notebook/large'], isNot(first['notebook/large']));
    raw.reads.clear();
    await prepare();
    expect(
      raw.reads.keys.any((k) => k.startsWith('sync/revision-versions-v1/')),
      isTrue,
    );

    final asset = await repo.putAsset(
      Uint8List.fromList([1, 2, 3]),
      filename: '图.bin',
    );
    await repo.saveNotebook(_note('large', x: 9, assetId: asset.id));
    final withAsset = await prepare();
    expect(withAsset['notebook/large'], isNot(editedLarge['notebook/large']));
    raw.reads.clear();
    await prepare();
    expect(raw.reads['asset/${asset.id}'] ?? 0, 0);
    expect(
      raw.reads.keys.any(
        (k) => k.startsWith('sync/revisions-v1/') && k.contains('/asset/'),
      ),
      isTrue,
    );

    // A changed selected head invalidates the proof even if the catalog entry
    // is untouched. Simulate another business operation selecting a tombstone.
    final head = (await repo.syncHead('large'))!;
    final old = (await repo.readSyncRevision(head.contentId))!;
    final read = await repo.readCommittedSyncNote(
      'large',
      shouldContinue: () => true,
    );
    final selected = NoteSyncRevision.fromMessage(
      NoteSyncMessage.delete(
        noteId: 'large',
        revisionId: 'other-head',
        version: {'local': old.message.version['local']! + 1},
        parents: [old.message.version],
      ),
    );
    await repo.saveSyncRevision(
      update: NoteSyncRevisionUpdate(
        revision: selected,
        expectedHead: head,
        selectHead: true,
      ),
      expectedBusinessEpoch: await business.currentEpoch(),
      expectedRestoreEpoch: repo.restoreEpoch,
      localRead: read,
    );
    final afterHeadChange = await prepare();
    expect(afterHeadChange['notebook/large'], isNot(selected.contentId));
    expect(
      (await repo.readSyncRevision(afterHeadChange['notebook/large']!))!
          .deleted,
      isFalse,
    );

    final backup = await repo.exportBackup();
    final epoch = await business.currentEpoch();
    await repo.restoreBackup(backup, replace: true);
    expect(await business.currentEpoch(), isNot(epoch));
    await prepare();

    // Cache hits must continue to reject missing retained bodies.
    final current = (await repo.syncHead('large'))!;
    raw.records.remove(
      'sync/revisions-v1/${current.contentId.split(':').last}/body',
    );
    await expectLater(prepare(), throwsFormatException);
  }, skip: !Platform.isWindows);
}

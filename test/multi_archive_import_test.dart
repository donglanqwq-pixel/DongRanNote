import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Uint8List archive({
  bool backup = false,
  int content = 1,
  String assetId = 'asset',
  Map<String, dynamic> settings = const {},
}) {
  final bytes = Uint8List.fromList([content, 2, 3]);
  return const SafeArchiveCodec().encode(
    LibrarySnapshot(
      notebooks: [
        Notebook(
          id: 'note',
          title: '同名',
          folderId: backup ? 'folder' : null,
          pages: [
            NotePage(
              id: 'page',
              background: PageBackground(
                kind: BackgroundKind.image,
                assetId: assetId,
              ),
            ),
          ],
        ),
      ],
      folders: backup ? [const NoteFolder(id: 'folder', name: '目录')] : [],
      settings: settings,
      assets: {
        assetId: AssetRecord(
          id: assetId,
          filename: 'synthetic.png',
          mimeType: 'image/png',
          size: bytes.length,
          sha256: sha256.convert(bytes).toString(),
        ),
      },
      assetBytes: {assetId: bytes},
    ),
    backup: backup,
  );
}

class _RecordingStore extends MemoryKeyValueStore {
  int inventories = 0;
  Set<String> lastWrites = {};
  @override
  Future<List<String>> keys() {
    inventories++;
    return super.keys();
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    lastWrites = writes.keys.toSet();
    return super.commit(writes, deletes: deletes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'merging does not inventory the library or resubmit unchanged notes',
    () async {
      final store = _RecordingStore();
      final repo = await LibraryRepository.open(store: store);
      final old = await repo.createNotebook('保留');
      final before = store.inventories;
      final imported = await repo.importNative(archive());
      expect(store.inventories, before);
      expect(store.lastWrites.where((k) => k.startsWith('notebook/')), [
        'notebook/${imported.id}',
      ]);
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook(old.id)!.title, old.title);
      expect((await reopened.checkIntegrity()).isValid, isTrue);
      await reopened.close();
      await repo.close();
    },
  );

  for (final backup in [false, true]) {
    for (final replace in backup ? [false, true] : [false]) {
      test(
        'batch queue order includes decode and flush backup=$backup replace=$replace',
        () async {
          final store = MemoryKeyValueStore();
          final repo = await LibraryRepository.open(store: store);
          final old = await repo.createNotebook('原库');
          final before = store.commitCount;
          final files = [
            archive(backup: backup),
            archive(backup: backup, content: 4),
          ];
          final events = <String>[];
          final Future<Object> batch = backup
              ? repo.restoreBackupBatch(files, replace: replace)
              : repo.importNativeBatch(files);
          final imported = batch.then((_) => events.add('batch'));
          final flushed = repo.flush().then((_) {
            expect(store.commitCount, before + 1);
            expect(repo.notebooks.length, replace ? 2 : 3);
            events.add('flush');
          });
          final subsequent = repo.saveSettings({'queuedAfterBatch': true}).then(
            (_) {
              expect(events, unorderedEquals(['batch', 'flush']));
              events.add('write');
            },
          );
          await imported;
          await flushed;
          await subsequent;
          expect(events.last, 'write');
          expect(events.take(2), unorderedEquals(['batch', 'flush']));
          expect(store.commitCount, before + 2);
          expect(repo.settings['queuedAfterBatch'], true);
          expect(repo.notebooks.length, replace ? 2 : 3);
          if (replace) {
            final recovery = const SafeArchiveCodec().decode(
              (await store.read('recovery/backup'))!,
              expectBackup: true,
            );
            expect(recovery.snapshot.notebooks.single.id, old.id);
          }
          await repo.close();
        },
      );

      test(
        'batch queue order preserves failure boundary backup=$backup replace=$replace',
        () async {
          final store = MemoryKeyValueStore();
          final repo = await LibraryRepository.open(store: store);
          final old = await repo.createNotebook('原库');
          final before = store.commitCount;
          final files = [
            archive(backup: backup),
            Uint8List.fromList([0]),
          ];
          final events = <String>[];
          final Future<Object> batch = backup
              ? repo.restoreBackupBatch(files, replace: replace)
              : repo.importNativeBatch(files);
          final failed = batch.then<void>(
            (_) => fail('invalid batch must fail'),
            onError: (Object error) {
              expect(error, isFormatException);
              events.add('failed');
            },
          );
          final flushed = repo.flush().then((_) {
            expect(store.commitCount, before);
            expect(repo.notebooks.single.id, old.id);
            expect(repo.restoreEpoch, 0);
            events.add('flush');
          });
          final subsequent = repo.createNotebook('后发写入').then((_) {
            expect(events, unorderedEquals(['failed', 'flush']));
            events.add('write');
          });
          await failed;
          await flushed;
          await subsequent;
          expect(events.last, 'write');
          expect(events.take(2), unorderedEquals(['failed', 'flush']));
          expect(store.commitCount, before + 1);
          expect(repo.notebooks.length, 2);
          await repo.close();
        },
      );
    }
  }

  test('native batch isolates IDs, preserves new bytes and deduplicates across files in one commit', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final folder = await repo.createFolder('目标');
    final before = store.commitCount;
    final notes = await repo.importNativeBatch([
      archive(),
      archive(content: 4),
      archive(assetId: 'other'),
    ], folderId: folder.id);
    expect(store.commitCount, before + 1);
    expect(notes.length, 3);
    expect(notes.map((n) => n.id).toSet().length, 3);
    expect(
      notes.every((n) => n.title == '同名' && n.folderId == folder.id),
      isTrue,
    );
    expect(repo.assets.length, 2);
    final ids = notes.map((n) => n.pages.single.background.assetId!).toList();
    expect(ids[0], ids[2]);
    expect(ids[0], isNot(ids[1]));
    expect(await repo.readAsset(ids[0]), [1, 2, 3]);
    expect(await repo.readAsset(ids[1]), [4, 2, 3]);
    await repo.close();
    final reopened = await LibraryRepository.open(store: store);
    expect((await reopened.checkIntegrity()).errors, isEmpty);
    await reopened.close();
  });

  test('dense repeated imports keep every object and group independently addressable', () async {
    final original = Notebook(
      id: 'book',
      title: '组内笔迹',
      pages: [
        for (var page = 0; page < 2; page++)
          NotePage(
            id: 'page_$page',
            objects: [
              for (var i = 0; i < 900; i++)
                NoteObject(
                  id: 'original_${page}_$i',
                  type: ObjectType.ink,
                  groupId: i.isEven ? 'shared' : 'alternate',
                  points: [InkPoint(i.toDouble(), page.toDouble())],
                ),
            ],
          ),
      ],
    );
    final bytes = const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [original],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
        recent: {},
      ),
      backup: false,
    );
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final preserved = await repo.createNotebook('原库');
    final imports = await repo.importNativeBatch([bytes, bytes]);
    final later = await repo.importNative(bytes);
    final all = [...imports, later];
    expect(repo.notebook(preserved.id)!.title, '原库');
    final consumedIds = <String>{
      original.id,
      for (final page in original.pages) page.id,
      for (final page in original.pages) ...page.objects.map((o) => o.id),
    };
    for (final note in all) {
      expect(consumedIds.add(note.id), isTrue);
      final groups = <String>{};
      for (final page in note.pages) {
        expect(consumedIds.add(page.id), isTrue);
        expect(page.objects, hasLength(900));
        for (final object in page.objects) {
          expect(consumedIds.add(object.id), isTrue);
          groups.add(object.groupId!);
        }
      }
      expect(groups, hasLength(2));
      expect(groups.every(consumedIds.add), isTrue);
      expect(
        note.pages[0].objects[0].groupId,
        note.pages[1].objects[0].groupId,
      );
      expect(
        note.pages[0].objects[1].groupId,
        note.pages[1].objects[1].groupId,
      );
    }
    final roundtrip = const SafeArchiveCodec().decode(
      await repo.exportNative(later.id),
      expectBackup: false,
    );
    expect(roundtrip.snapshot.notebooks.single.toJson(), later.toJson());
    await repo.close();
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.notebook(later.id)!.toJson(), later.toJson());
    await reopened.close();
  });

  for (final backup in [false, true]) {
    for (final replace in backup ? [false, true] : [false]) {
      test(
        'invalid second file and failed commit preserve library backup=$backup replace=$replace',
        () async {
          final store = MemoryKeyValueStore();
          final repo = await LibraryRepository.open(store: store);
          final old = await repo.createNotebook('原库');
          final records = Map<String, Uint8List>.of(store.records);
          final before = store.commitCount;
          Future<Object> run(List<Uint8List> files) => backup
              ? repo.restoreBackupBatch(files, replace: replace)
              : repo.importNativeBatch(files);
          await expectLater(
            run([
              archive(backup: backup),
              Uint8List.fromList([0]),
            ]),
            throwsFormatException,
          );
          expect(store.commitCount, before);
          expect(store.records, records);
          store.failNextCommit = true;
          await expectLater(
            run([archive(backup: backup), archive(backup: backup, content: 4)]),
            throwsStateError,
          );
          expect(store.records, records);
          expect(repo.notebooks.single.id, old.id);
          expect(repo.restoreEpoch, 0);
          expect(repo.hasRecoveryBackup, isFalse);
          await repo.close();
        },
      );
    }
  }

  for (final replace in [false, true]) {
    test(
      'backup batch combines all files, summaries and recovery replace=$replace',
      () async {
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        final old = await repo.createNotebook('原库');
        await repo.saveSettings({'existing': true, 'priority': 'current'});
        final files = [
          archive(backup: true, settings: {'priority': 'first'}),
          archive(
            backup: true,
            content: 4,
            settings: {'priority': 'second', 'extra': true},
          ),
        ];
        final summaries = files
            .map((f) => repo.inspectArchive(f, expectBackup: true))
            .toList();
        final before = store.commitCount;
        final result = await repo.restoreBackupBatch(files, replace: replace);
        expect(store.commitCount, before + 1);
        expect(repo.notebooks.length, replace ? 2 : 3);
        expect(repo.notebooks.map((n) => n.id).toSet().length, replace ? 2 : 3);
        expect(repo.folders.length, 2);
        expect(repo.assets.length, 2);
        expect(repo.settings['priority'], replace ? 'first' : 'current');
        expect(repo.settings['extra'], true);
        expect(result.noteCount, 2);
        expect(result.pageCount, 2);
        expect(result.folderCount, 2);
        expect(result.assetCount, 2);
        expect(
          result.totalBytes,
          summaries.fold<int>(0, (n, s) => n + s.totalBytes),
        );
        expect(result.createdAt, summaries.first.createdAt);
        expect(result.kind, 'backup');
        expect(repo.restoreEpoch, replace ? 1 : 0);
        if (replace) {
          expect(repo.notebook('note'), isNotNull);
          final recovery = const SafeArchiveCodec().decode(
            (await store.read('recovery/backup'))!,
            expectBackup: true,
          );
          expect(recovery.snapshot.notebooks.single.id, old.id);
          await expectLater(
            repo.saveNotebook(old, expectedRestoreEpoch: 0),
            throwsStateError,
          );
          await repo.restorePreviousBackup();
          expect(repo.notebooks.single.id, old.id);
        } else {
          expect(repo.notebook(old.id), isNotNull);
          expect(await store.read('recovery/backup'), isNull);
        }
        await repo.close();
      },
    );
  }

  test(
    'confirmed restore uses verified input and merges the current catalog',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final bytes = archive(backup: true);
      final prepared = await repo.prepareBackup(bytes);
      bytes.fillRange(0, bytes.length, 0);
      final added = await repo.createNotebook('during confirmation');
      final result = await repo.restorePreparedBackups([prepared]);
      expect(result.noteCount, prepared.summary.noteCount);
      expect(repo.notebook(added.id), isNotNull);
      expect(repo.notebooks, hasLength(2));
      await expectLater(repo.restorePreparedBackups([]), throwsArgumentError);
      await repo.close();
    },
  );

  test('single backup replacement preserves identities and summary; empty batches fail', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final bytes = archive(backup: true);
    final expected = repo.inspectArchive(bytes, expectBackup: true);
    final summary = await repo.restoreBackup(bytes, replace: true);
    expect(repo.notebooks.single.id, 'note');
    expect(repo.notebooks.single.pages.single.id, 'page');
    expect(repo.folders.single.id, 'folder');
    expect(summary.totalBytes, expected.totalBytes);
    expect(summary.createdAt, expected.createdAt);
    await expectLater(repo.importNativeBatch([]), throwsArgumentError);
    await expectLater(repo.restoreBackupBatch([]), throwsArgumentError);
    await repo.close();
  });
}

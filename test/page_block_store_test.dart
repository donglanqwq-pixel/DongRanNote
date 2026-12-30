import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

class _ObservedPoint extends InkPoint {
  _ObservedPoint(double x)
    : super(x, 2, time: x * 2, pressure: .75, tilt: .12, orientation: -.34);
  int encodes = 0;
  @override
  List<double> toJson() {
    encodes++;
    return super.toJson();
  }
}

class _ObservedStore extends MemoryKeyValueStore {
  Set<String> written = {};
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    written = writes.keys.toSet();
    return super.commit(writes, deletes: deletes);
  }
}

NoteObject _stroke(String id, [List<InkPoint>? points]) => NoteObject(
  id: id,
  type: ObjectType.ink,
  points:
      points ??
      List.generate(100, (i) => InkPoint(i.toDouble(), 2, time: i * 2)),
);

Notebook _note() => Notebook(
  id: 'n',
  title: '原始内容',
  pages: [
    NotePage(id: 'p', objects: [_stroke('o')]),
    NotePage(id: 'q'),
  ],
);

void main() {
  test('production blocks: append and metadata transform never reencode old points', () async {
    final raw = _ObservedStore();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    final points = List.generate(1025, (i) => _ObservedPoint(i.toDouble()));
    final old = _stroke('old', points);
    var note = _note().copyWith(
      pages: [
        NotePage(id: 'p', objects: [old]),
      ],
    );
    await repo.saveNotebook(note);
    expect(raw.records.containsKey('page/n/p'), isFalse);
    expect(decodeJsonMap(raw.records['catalog']!)['version'], 3001);
    expect(points.every((p) => p.encodes == 1), isTrue);
    final added = _stroke('new');
    note = note.copyWith(
      pages: [
        note.pages.first.copyWith(objects: [old, added]),
      ],
    );
    await repo.saveNotebook(note);
    expect(points.every((p) => p.encodes == 1), isTrue);
    expect(raw.written.where((k) => k.contains('/points/')), hasLength(5));
    expect(raw.written.where((k) => k.contains('/object/')), hasLength(1));
    final moved = old.copyWith(rotation: .5);
    note = note.copyWith(
      pages: [
        note.pages.first.copyWith(objects: [moved, added]),
      ],
    );
    await repo.saveNotebook(note);
    expect(points.every((p) => p.encodes == 1), isTrue);
    expect(raw.written.where((k) => k.contains('/points/')), isEmpty);
    expect(raw.written.where((k) => k.contains('/object/')), hasLength(1));
    await repo.saveNotebook(note.copyWith(title: '仅元数据'));
    expect(
      raw.written.where((k) => k.startsWith(PageBlockCodec.prefix)),
      isEmpty,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
    final reloaded = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    final saved = reloaded.notebook('n')!;
    expect(saved.pages.first.toJson(), note.pages.first.toJson());
    final first = saved.pages.first;
    await reloaded.saveNotebook(
      saved.copyWith(
        pages: [
          first.copyWith(objects: [...first.objects, _stroke('third')]),
        ],
      ),
    );
    expect(
      raw.written.where((k) => k.contains('/points/')),
      hasLength(0),
      reason: 'identical content deduplicates even for a different object ID',
    );
    expect(raw.written.where((k) => k.contains('/object/')), hasLength(1));
  });

  test('legacy pages open without rewriting; failed conversion and retry preserve data', () async {
    final raw = _ObservedStore();
    final legacy = await LibraryRepository.open(store: raw);
    final note = _note();
    await legacy.saveNotebook(note);
    final oldP = Uint8List.fromList(raw.records['page/n/p']!);
    final oldQ = Uint8List.fromList(raw.records['page/n/q']!);
    final commits = raw.commitCount;
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    expect(raw.commitCount, commits);
    expect(repo.notebook('n')!.toJson(), note.toJson());
    final loaded = repo.notebook('n')!;
    final changed = loaded.copyWith(
      pages: [
        loaded.pages.first.copyWith(label: '改变'),
        loaded.pages.last,
      ],
    );
    raw.failNextCommit = true;
    await expectLater(repo.saveNotebook(changed), throwsStateError);
    expect(raw.records['page/n/p'], oldP);
    expect(
      raw.records.keys.where((k) => k.startsWith(PageBlockCodec.prefix)),
      isEmpty,
    );
    expect(repo.notebook('n')!.pages.first.label, '');
    await repo.saveNotebook(changed);
    expect(raw.records.containsKey('page/n/p'), isFalse);
    expect(raw.records['page/n/q'], oldQ);
    expect(
      (await store.keys()).where((k) => k.startsWith(PageBlockCodec.prefix)),
      isEmpty,
    );
    final reload = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    expect(reload.notebook('n')!.pages.first.label, '改变');
    expect(reload.notebook('n')!.pages.last.toJson(), note.pages.last.toJson());
  });

  test('typed failed commit cannot advance cached block identity', () async {
    final raw = _ObservedStore();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    final note = _note();
    await repo.saveNotebook(note);
    final before = Uint8List.fromList(raw.records['catalog']!);
    final point = _ObservedPoint(400);
    final changed = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            _stroke('replacement', [point]),
          ],
        ),
      ],
    );
    raw.failNextCommit = true;
    await expectLater(repo.saveNotebook(changed), throwsStateError);
    expect(raw.records['catalog'], before);
    expect(repo.notebook('n'), same(note));
    await repo.saveNotebook(changed);
    expect(point.encodes, 2, reason: 'failed state is not adopted');
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test('corrupt blocks are rejected by integrity and reopen, never silently repaired', () async {
    final raw = _ObservedStore();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    await repo.saveNotebook(_note());
    final key = raw.records.keys.firstWhere((k) => k.contains('/points/'));
    raw.records[key]![0] ^= 1;
    expect((await repo.checkIntegrity()).isValid, isFalse);
    await expectLater(
      LibraryRepository.open(store: await PageBlockStore.open(raw)),
      throwsFormatException,
    );
  });

  test('compaction keeps the full live graph and rejects damaged roots before deleting', () async {
    final raw = _ObservedStore();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    final note = _note();
    await repo.saveNotebook(note);
    await repo.saveNotebook(
      note.copyWith(
        pages: [
          NotePage(id: 'p', objects: [_stroke('replacement')]),
        ],
      ),
    );
    expect(await store.compact(), greaterThan(0));
    expect((await repo.checkIntegrity()).isValid, isTrue);
    final garbage = '${PageBlockCodec.prefix}points/${'a' * 64}';
    raw.records[garbage] = Uint8List(48);
    final live = raw.records.keys.firstWhere((k) => k.contains('/object/'));
    raw.records.remove(live);
    await expectLater(store.compact(), throwsFormatException);
    expect(raw.records.containsKey(garbage), isTrue);
  });

  test('archive replacement, old editor rejection and originals survive chunk storage', () async {
    final raw = _ObservedStore();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    final bytes = Uint8List.fromList([1, 4, 9, 16]);
    final asset = await repo.putAsset(bytes, filename: 'original.bin');
    final note = _note().copyWith(
      pages: [
        NotePage(
          id: 'p',
          objects: [
            NoteObject(id: 'img', type: ObjectType.image, assetId: asset.id),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    final archive = await repo.exportBackup();
    final epoch = repo.restoreEpoch;
    await repo.restoreBackup(archive, replace: true);
    expect(repo.notebook('n')!.pages.first.toJson(), note.pages.first.toJson());
    expect(await repo.readAsset(asset.id), bytes);
    await expectLater(
      repo.saveNotebook(note, expectedRestoreEpoch: epoch),
      throwsStateError,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
  });

  test(
    'empty library diagnostics still work before the first catalog',
    () async {
      final raw = _ObservedStore();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      await repo.saveEraseTestBook(Uint8List.fromList([3, 2, 1]));
      expect(await repo.readEraseTestBook(), [3, 2, 1]);
      await repo.saveNotebook(_note());
      expect(await repo.readEraseTestBook(), [3, 2, 1]);
    },
  );

  test(
    'physical catalog format guards reject unknown versions without writes',
    () async {
      for (final version in [2, 1001, 1002, 2001, 3002]) {
        final raw = _ObservedStore();
        raw.records['catalog'] = encodeJson({'version': version});
        await expectLater(PageBlockStore.open(raw), throwsFormatException);
        await expectLater(
          LibraryRepository.open(store: raw),
          throwsFormatException,
        );
        expect(decodeJsonMap(raw.records['catalog']!)['version'], version);
        expect(raw.commitCount, 0);
      }
    },
  );

  test('IndexedDB stale writer and mixed initial read cannot overwrite a newer root', () async {
    final factory = newIdbFactoryMemory();
    Future<IndexedDbKeyValueStore> backend() async => IndexedDbKeyValueStore(
      await factory.open(
        'page-block-cas',
        version: 1,
        onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
      ),
    );
    final first = await LibraryRepository.open(
      store: await PageBlockStore.open(await backend()),
    );
    await first.saveNotebook(_note());
    final staleStore = await PageBlockStore.open(await backend());
    final stale = await LibraryRepository.open(store: staleStore);
    final mixed = await PageBlockStore.open(await backend());
    await first.rememberNotebookPage('n', 'q');
    await first.saveNotebookTextDrafts('n', {'text': 'keep'});
    expect((first.store as PageBlockStore).changedPageKeys, isEmpty);
    await mixed.validateRead();
    await first.saveNotebook(first.notebook('n')!.copyWith(title: '新根'));
    await expectLater(
      stale.saveNotebookTextDrafts('n', {'text': 'stale'}),
      throwsA(isA<StoreConflictException>()),
    );
    expect(await first.readNotebookTextDrafts('n'), {'text': 'keep'});
    await expectLater(
      stale.saveNotebook(stale.notebook('n')!.copyWith(title: '旧实例')),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      mixed.validateRead(),
      throwsA(isA<StoreConflictException>()),
    );
    await expectLater(
      mixed.commit({
        'catalog': encodeJson({'version': 1}),
      }),
      throwsA(isA<StoreConflictException>()),
    );
    final latest = await LibraryRepository.open(
      store: await PageBlockStore.open(await backend()),
    );
    expect(latest.notebook('n')!.title, '新根');
    await first.close();
    await stale.close();
    await mixed.close();
    await latest.close();
  });

  test(
    'verified native replacement repairs corrupt and missing content blobs',
    () async {
      for (final missing in [false, true]) {
        final parent = await Directory('build/tool-temp/verification/page-block-store')
            .create(recursive: true);
        final dir = await parent.createTemp(missing ? 'missing-' : 'corrupt-');
        final repo = await LibraryRepository.open(
          store: await PageBlockStore.open(await FileKeyValueStore.open(dir)),
        );
        await repo.saveNotebook(_note());
        final backup = await repo.exportBackup();
        final envelope = jsonDecode(
          await File('${dir.path}/index.json').readAsString(),
        ) as Map;
        final index = (jsonDecode(envelope['payload'] as String) as Map)
            .cast<String, String>();
        final key = index.keys.firstWhere((k) => k.contains('/points/'));
        final blob = File('${dir.path}/blobs/${index[key]}');
        if (missing) {
          await blob.delete();
        } else {
          final bytes = await blob.readAsBytes();
          bytes[0] ^= 1;
          await blob.writeAsBytes(bytes);
        }
        expect((await repo.checkIntegrity()).isValid, isFalse);
        await repo.restoreBackup(backup, replace: true);
        expect((await repo.checkIntegrity()).isValid, isTrue);
        await repo.close();
        final reopened = await LibraryRepository.open(
          store: await PageBlockStore.open(await FileKeyValueStore.open(dir)),
        );
        expect(
          reopened.notebook('n')!.pages.first.toJson(),
          _note().pages.first.toJson(),
        );
        expect((await reopened.checkIntegrity()).isValid, isTrue);
        await reopened.close();
      }
    },
  );

  test(
    'native file generations reopen and recover a complete prior chunk graph',
    () async {
      final parent = await Directory('build/tool-temp/verification/page-block-store')
          .create(recursive: true);
      final dir = await parent.createTemp('native-');
      final first = await LibraryRepository.open(
        store: await PageBlockStore.open(await FileKeyValueStore.open(dir)),
      );
      final note = _note();
      await first.saveNotebook(note);
      await first.saveNotebook(
        note.copyWith(
          pages: [
            note.pages.first.copyWith(label: '后一个版本'),
            note.pages.last,
          ],
        ),
      );
      await first.close();
      await File('${dir.path}/index.json').writeAsString('{broken');
      final recovered = await LibraryRepository.open(
        store: await PageBlockStore.open(await FileKeyValueStore.open(dir)),
      );
      expect(recovered.recoveryWarning, isNotNull);
      expect(recovered.notebook('n')!.pages.first.label, '');
      expect((await recovered.checkIntegrity()).isValid, isTrue);
      await recovered.saveNotebook(
        recovered.notebook('n')!.copyWith(title: '恢复后可保存'),
      );
      await recovered.close();
      // Keep the isolated native fixture as failure/recovery evidence.
    },
  );
}

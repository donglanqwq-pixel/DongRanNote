import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _Cache implements DerivedCache {
  final entries = <String, (String, Uint8List)>{};
  final gets = <String>[];
  final checked = <String>[];
  final removed = <String>[];
  int puts = 0;
  bool full = false;

  @override
  Future<Uint8List?> get(String key, String version) async {
    gets.add(key);
    final entry = entries[key];
    return entry?.$1 == version ? Uint8List.fromList(entry!.$2) : null;
  }

  @override
  Future<bool> containsVersion(String key, String version) async {
    checked.add(key);
    return entries[key]?.$1 == version;
  }

  @override
  Future<void> put(String key, String version, Uint8List data) async {
    if (full && stopPrefetchBeforeEviction()) return;
    puts++;
    entries[key] = (version, Uint8List.fromList(data));
  }

  @override
  Future<void> remove(String key) async {
    removed.add(key);
    entries.remove(key);
  }

  @override
  Future<void> retainKeys(Set<String> keys) async {
    entries.removeWhere((key, _) => !keys.contains(key));
  }

  @override
  Future<void> close() async {}
}

class _Store extends MemoryKeyValueStore
    implements DerivedCacheProvider, BatchKeyValueReader {
  @override
  final _Cache derivedCache = _Cache();
  final reads = <String>[];
  final deletesByCommit = <Set<String>>[];
  Future<void> Function()? onBatch;
  int closes = 0;

  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    await onBatch?.call();
    return {for (final key in keys) key: await read(key)};
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await super.commit(writes, deletes: deletes);
    if (deletes.isNotEmpty) deletesByCommit.add(Set.of(deletes));
  }

  @override
  Future<void> close() async {
    closes++;
  }
}

Notebook _note(String id) => Notebook(
  id: id,
  title: id,
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 2),
  pages: [
    NotePage(
      id: '$id-page',
      objects: [
        NoteObject(
          id: '$id-ink',
          type: ObjectType.ink,
          points: List.generate(40, (i) => InkPoint(i.toDouble(), 2)),
        ),
      ],
    ),
  ],
);

Future<LibraryRepository> _open(_Store raw) async =>
    LibraryRepository.openCatalog(store: await PageBlockStore.open(raw));

Future<void> _seed(_Store raw) async {
  final repo = await _open(raw);
  await repo.saveNotebook(_note('a'));
  await repo.saveNotebook(_note('b'));
  await repo.close();
}

Future<void> _drain(LibraryRepository repo) async {
  var steps = 0;
  while (repo.hasIdleWork) {
    expect(++steps, lessThan(30), reason: 'idle work must finish');
    await repo.prepareIdleStep(() => true);
  }
}

Map<String, dynamic> _backupNotes(Uint8List bytes) => {
  for (final note
      in const SafeArchiveCodec()
          .decode(bytes, expectBackup: true)
          .snapshot
          .notebooks)
    note.id: note.toJson(),
};

void main() {
  test('cache pressure stops cold scanning but keeps newer edits', () async {
    final raw = _Store();
    await _seed(raw);
    final repo = await _open(raw);
    addTearDown(repo.close);
    final cache = raw.derivedCache;
    await repo.prepareIdleStep(() => true);
    expect(cache.checked, ['p/page/a/a-page']);
    cache.full = true;
    await repo.renameNotebook('b', 'edited');
    await _drain(repo);
    expect(cache.checked, ['p/page/a/a-page', 'n/a', 'n/b']);
    expect(cache.entries.keys, unorderedEquals(['p/page/a/a-page', 'n/b']));
    final restored = _backupNotes(await repo.exportBackup());
    expect(restored.keys, unorderedEquals(['a', 'b']));
    expect(restored['b']['title'], 'edited');
  });

  test(
    'oversized backup misses stay quiet until notebook content changes',
    () async {
      final raw = _Store();
      final repo = await _open(raw);
      addTearDown(repo.close);
      var seed = 7;
      final text = String.fromCharCodes(
        List.generate(64 * 1024, (_) {
          seed = (seed * 1664525 + 1013904223) & 0xffffffff;
          return 33 + ((seed >> 16) % 90);
        }),
      );
      final large = Notebook(
        id: 'large',
        title: 'large',
        pages: [
          NotePage(
            id: 'large-page',
            objects: [
              for (var i = 0; i < 520; i++)
                NoteObject(id: 'text-$i', type: ObjectType.text, text: text),
            ],
          ),
        ],
      );
      await repo.saveNotebook(large);
      await _drain(repo);
      expect(raw.derivedCache.entries.containsKey('n/large'), isFalse);
      raw.derivedCache.checked.clear();
      for (var i = 0; i < 2; i++) {
        final backup = await repo.exportBackup();
        expect(backup, isNotEmpty);
        expect(repo.hasIdleWork, isFalse);
        await _drain(repo);
      }
      expect(raw.derivedCache.checked, isEmpty);

      final small = large.copyWith(pages: [NotePage(id: 'large-page')]);
      await repo.saveNotebook(small);
      await _drain(repo);
      expect(raw.derivedCache.entries.containsKey('n/large'), isTrue);
      expect(_backupNotes(await repo.exportBackup())['large'], small.toJson());
    },
  );

  test(
    'idle pruning retains OCR for live pages and removes orphan results',
    () async {
      final raw = _Store();
      await _seed(raw);
      final live = Uint8List.fromList([1, 2]);
      raw.derivedCache.entries['ocr/page/a/a-page'] = ('fixture', live);
      raw.derivedCache.entries['ocr/page/missing/gone'] = ('fixture', live);
      final repo = await _open(raw);
      await _drain(repo);
      expect(raw.derivedCache.entries['ocr/page/a/a-page']?.$2, live);
      expect(
        raw.derivedCache.entries.containsKey('ocr/page/missing/gone'),
        isFalse,
      );
      await repo.close();
    },
  );
  const marker = 'maintenance/trash-reclamation';
  Future<PageBlockStore> deferredStore(_Store raw) =>
      PageBlockStore.open(raw, idleTrashReclamation: true);

  test('trash purge returns before reclaim and resumes after close in bounded batches', () async {
    final raw = _Store(), discarded = _note('discard');
    final store = await deferredStore(raw);
    final repo = await LibraryRepository.openCatalog(store: store);
    await repo.saveNotebook(_note('keep'));
    await repo.saveNotebook(
      discarded.copyWith(
        pages: [
          discarded.pages.single.copyWith(
            objects: [
              for (var i = 0; i < 150; i++)
                NoteObject(
                  id: 'discard-$i',
                  type: ObjectType.ink,
                  points: [
                    InkPoint(i.toDouble(), 1),
                    InkPoint(i.toDouble() + 1, 2),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
    final discardedRoot = store.pageRootFor('page/discard/discard-page')!;
    await repo.trashNotebooks(['discard']);
    await repo.purgeTrashedItems(noteIds: ['discard']);
    expect(repo.catalogEntry('discard'), isNull);
    expect(raw.records.containsKey(discardedRoot), isTrue);
    expect(raw.records.containsKey(marker), isTrue);
    expect(repo.hasIdleWork, isTrue);
    final catalog = raw.records['catalog']!.toList();
    await repo.close();

    final reopened = await LibraryRepository.openCatalog(
      store: await deferredStore(raw),
    );
    raw.deletesByCommit.clear();
    await _drain(reopened);
    expect(raw.records.containsKey(marker), isFalse);
    expect(raw.records.containsKey(discardedRoot), isFalse);
    expect(raw.records['catalog'], orderedEquals(catalog));
    expect(raw.deletesByCommit.length, greaterThan(1));
    expect(
      raw.deletesByCommit,
      everyElement(hasLength(lessThanOrEqualTo(129))),
    );
    expect(
      (await reopened.loadNotebook('keep')).pages.single.objects,
      hasLength(1),
    );
    await reopened.close();
  });

  test(
    'foreground catalog writes are not held by an idle reclamation read',
    () async {
      final raw = _Store();
      final store = await deferredStore(raw);
      final repo = await LibraryRepository.openCatalog(store: store);
      await repo.saveNotebook(_note('keep'));
      await repo.saveNotebook(_note('discard'));
      final discardedRoot = store.pageRootFor('page/discard/discard-page')!;
      await repo.trashNotebooks(['discard']);
      await repo.emptyTrash();
      final entered = Completer<void>(), release = Completer<void>();
      raw.onBatch = () async {
        raw.onBatch = null;
        entered.complete();
        await release.future;
      };
      final idle = repo.prepareIdleStep(() => true);
      await entered.future.timeout(const Duration(seconds: 3));
      try {
        await repo
            .renameNotebook('keep', '新标题')
            .timeout(const Duration(seconds: 3));
        expect(raw.records.containsKey(discardedRoot), isTrue);
      } finally {
        release.complete();
      }
      await idle;
      expect(raw.records.containsKey(discardedRoot), isTrue);
      expect(raw.records.containsKey(marker), isTrue);
      await _drain(repo);
      expect(raw.records.containsKey(marker), isFalse);
      expect(raw.records.containsKey(discardedRoot), isFalse);
      expect((await repo.loadNotebook('keep')).title, '新标题');
      await repo.close();
    },
  );

  test(
    'a reopened catalog reads the rendered cover with no page reads',
    () async {
      final raw = _Store();
      final writer = await _open(raw);
      final note = _note('a').copyWith(
        pages: [
          _note('a').pages.single,
          NotePage(id: 'second'),
        ],
      );
      await writer.saveNotebook(note);
      final coverVersion = writer.notebookCoverVersion(note.id)!;
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
      );
      await writer.storeNotebookCoverRaster(
        note.id,
        coverVersion,
        writer.restoreEpoch,
        note.pages.first,
        png,
      );
      await writer.renameNotebook(note.id, '仅改标题');
      expect(writer.notebookCoverVersion(note.id), coverVersion);
      await writer.saveNotebook(
        note.copyWith(
          pages: [
            note.pages.first,
            note.pages.last.copyWith(label: '改第二页'),
          ],
        ),
      );
      expect(writer.notebookCoverVersion(note.id), coverVersion);
      await writer.close();
      final cold = await _open(raw);
      raw.reads.clear();
      final cached = await cold.loadNotebookCoverRaster(note.id, coverVersion);
      expect(
        cached?.aspectRatio,
        note.pages.first.width / note.pages.first.height,
      );
      expect(cached?.png, png);
      expect(raw.reads, isEmpty);
      expect(cold.notebooks, isEmpty);
      expect(cold.cachedNotebookCover(note.id), isNull);
      await _drain(cold);
      expect(raw.derivedCache.entries, contains('c/a'));
      await cold.saveNotebook(
        note.copyWith(
          pages: [
            note.pages.first.copyWith(label: '改首页'),
            note.pages.last,
          ],
        ),
      );
      final changed = cold.notebookCoverVersion(note.id)!;
      expect(changed, isNot(coverVersion));
      expect(await cold.loadNotebookCoverRaster(note.id, changed), isNull);
      await cold.storeNotebookCoverRaster(
        note.id,
        coverVersion,
        cold.restoreEpoch,
        note.pages.first,
        png,
      );
      expect(await cold.loadNotebookCoverRaster(note.id, coverVersion), isNull);
      await raw.derivedCache.put('c/a', changed, Uint8List.fromList([1, 2, 3]));
      expect(await cold.loadNotebookCoverRaster(note.id, changed), isNull);
      expect((await cold.loadNotebookCover(note.id))?.label, '改首页');
      await cold.close();
    },
  );

  test(
    'cold preparation and reopened backup hits never hydrate models',
    () async {
      final raw = _Store();
      await _seed(raw);
      final worker = await _open(raw);
      final commits = raw.commitCount;
      expect(worker.supportsIdleMaintenance, isTrue);
      await _drain(worker);
      expect(worker.notebooks, isEmpty);
      expect(raw.commitCount, commits);
      expect(
        raw.derivedCache.entries.keys,
        unorderedEquals(['p/page/a/a-page', 'n/a', 'p/page/b/b-page', 'n/b']),
      );
      await worker.close();

      final cold = await _open(raw);
      raw.reads.clear();
      raw.derivedCache.gets.clear();
      final backup = await cold.exportBackup();
      expect(_backupNotes(backup), {
        'a': _note('a').toJson(),
        'b': _note('b').toJson(),
      });
      expect(cold.notebooks, isEmpty);
      expect(raw.derivedCache.gets, ['n/a', 'n/b']);
      expect(
        raw.reads.where(
          (key) =>
              key.contains('/object/') ||
              key.contains('/points/') ||
              key.contains('/page/'),
        ),
        isEmpty,
      );
      expect(raw.commitCount, commits);
      await cold.close();
    },
  );

  test(
    'metadata and page edits invalidate the prepared notebook version',
    () async {
      final raw = _Store();
      await _seed(raw);
      final worker = await _open(raw);
      await _drain(worker);
      final oldVersion = raw.derivedCache.entries['n/a']!.$1;
      await worker.renameNotebook('a', 'renamed');
      expect(worker.notebooks, isEmpty);
      final renamedBackup = _backupNotes(await worker.exportBackup());
      expect((renamedBackup['a'] as Map)['title'], 'renamed');
      expect(worker.notebook('b'), isNull);
      await _drain(worker);
      expect(raw.derivedCache.entries['n/a']!.$1, isNot(oldVersion));
      final renamedVersion = raw.derivedCache.entries['n/a']!.$1;
      final a = await worker.loadNotebook('a');
      final edited = a.copyWith(
        pages: [a.pages.single.copyWith(label: 'edited page')],
      );
      await worker.saveNotebook(edited, expectedPrevious: a);
      await worker.close();

      final cold = await _open(raw);
      expect(_backupNotes(await cold.exportBackup())['a'], edited.toJson());
      expect(cold.notebook('b'), isNull);
      await _drain(cold);
      expect(raw.derivedCache.entries['n/a']!.$1, isNot(renamedVersion));
      await cold.close();
    },
  );

  test(
    'initialized queue visits only the edited page and its notebook',
    () async {
      final raw = _Store();
      final repo = await _open(raw);
      final a = _note('a').copyWith(
        pages: [
          _note('a').pages.single,
          NotePage(id: 'a-second'),
          NotePage(id: 'a-third'),
        ],
      );
      await repo.saveNotebook(a);
      await repo.saveNotebook(_note('b'));
      await _drain(repo);
      raw.derivedCache.checked.clear();
      final edited = a.copyWith(
        pages: [
          a.pages[0],
          a.pages[1].copyWith(label: 'changed'),
          a.pages[2],
        ],
      );
      await repo.saveNotebook(edited);
      await _drain(repo);
      expect(raw.derivedCache.checked, ['p/page/a/a-second', 'n/a']);
      expect(_backupNotes(await repo.exportBackup())['a'], edited.toJson());

      raw.derivedCache.checked.clear();
      await repo.saveSettings({'theme': 'dark'});
      await repo.markOpened('b');
      await repo.createFolder('folder');
      expect(repo.hasIdleWork, isFalse);
      expect(raw.derivedCache.checked, isEmpty);

      final reordered = edited.copyWith(pages: edited.pages.reversed.toList());
      await repo.saveNotebook(reordered);
      await _drain(repo);
      expect(raw.derivedCache.checked, ['n/a']);
      raw.derivedCache.checked.clear();
      final added = reordered.copyWith(
        pages: [
          ...reordered.pages,
          NotePage(id: 'new'),
        ],
      );
      await repo.saveNotebook(added);
      await _drain(repo);
      expect(raw.derivedCache.checked, ['p/page/a/new', 'n/a']);
      raw.derivedCache.checked.clear();
      await repo.saveNotebook(reordered);
      await _drain(repo);
      expect(raw.derivedCache.checked, ['n/a']);
      expect(
        raw.derivedCache.entries.containsKey('p/page/a/new'),
        isTrue,
        reason: 'a stale disposable entry cannot schedule deleted page work',
      );
      expect(_backupNotes(await repo.exportBackup())['a'], reordered.toJson());

      raw.derivedCache.checked.clear();
      raw.failNextCommit = true;
      await expectLater(
        repo.renameNotebook('b', 'not committed'),
        throwsStateError,
      );
      expect(repo.hasIdleWork, isFalse);
      await repo.renameNotebook('a', 'renamed');
      await _drain(repo);
      expect(raw.derivedCache.checked, ['n/a']);
      await repo.close();
    },
  );

  test(
    'local missing and corrupt entries requeue only observed cache work',
    () async {
      final raw = _Store();
      await _seed(raw);
      final repo = await _open(raw);
      await _drain(repo);
      final pack = raw.derivedCache.entries['p/page/a/a-page']!;
      raw.derivedCache.entries['p/page/a/a-page'] = (pack.$1, Uint8List(0));
      raw.derivedCache.entries.remove('n/b');
      await repo.loadNotebook('a');
      await repo.exportBackup();
      raw.derivedCache.checked.clear();
      await _drain(repo);
      expect(raw.derivedCache.checked, ['p/page/a/a-page', 'n/b']);
      final entry = raw.derivedCache.entries['n/b']!;
      raw.derivedCache.entries['n/b'] = (entry.$1, Uint8List(3));
      await repo.exportBackup();
      raw.derivedCache.checked.clear();
      await _drain(repo);
      expect(raw.derivedCache.checked, ['n/b']);
      await repo.close();
    },
  );

  test('replacement and deletion discard obsolete queued tasks', () async {
    final raw = _Store();
    await _seed(raw);
    final repo = await _open(raw);
    await _drain(repo);
    final backup = await repo.exportBackup();
    await repo.saveNotebook(_note('c'));
    await repo.restoreBackup(backup, replace: true);
    raw.derivedCache.checked.clear();
    await _drain(repo);
    expect(raw.derivedCache.checked, ['n/a', 'n/b']);
    expect(
      raw.derivedCache.entries.keys.any((key) => key.contains('/c')),
      isFalse,
    );
    await repo.renameNotebook('b', 'deleted before idle');
    await repo.trashNotebooks(['b']);
    await repo.emptyTrash();
    raw.derivedCache.checked.clear();
    await _drain(repo);
    expect(raw.derivedCache.checked, isEmpty);
    expect(_backupNotes(await repo.exportBackup()).keys, ['a']);
    await repo.close();
  });

  for (final mode in ['ready', 'stale', 'corrupt']) {
    test('replacement protection with $mode prepared entries', () async {
      final raw = _Store();
      await _seed(raw);
      final worker = await _open(raw);
      await _drain(worker);
      if (mode == 'stale') await worker.renameNotebook('b', 'current title');
      final expectedB = (await worker.loadNotebook('b')).toJson();
      await worker.close();
      if (mode == 'corrupt') {
        final entry = raw.derivedCache.entries['n/b']!;
        raw.derivedCache.entries['n/b'] = (entry.$1, Uint8List(3));
      }
      if (mode != 'ready') raw.derivedCache.entries.remove('p/page/b/b-page');

      final incoming = const SafeArchiveCodec().encode(
        LibrarySnapshot(
          notebooks: [_note('replacement')],
          folders: [],
          settings: {},
          assets: {},
          assetBytes: {},
        ),
        backup: true,
      );
      final repo = await _open(raw);
      try {
        final blocks = repo.store as PageBlockStore;
        final aRoot = blocks.pageRootFor('page/a/a-page')!;
        final bRoot = blocks.pageRootFor('page/b/b-page')!;
        final prepared = await repo.prepareBackup(incoming);
        if (mode == 'ready') {
          raw.failNextCommit = true;
          await expectLater(
            repo.restorePreparedBackups([prepared], replace: true),
            throwsStateError,
          );
          expect(repo.catalogEntries.map((entry) => entry.id), ['a', 'b']);
          expect(await raw.read('recovery/backup'), isNull);
        }
        raw.derivedCache.gets.clear();
        raw.reads.clear();
        await repo.restorePreparedBackups([prepared], replace: true);
        expect(raw.derivedCache.gets.take(2), ['n/a', 'n/b']);
        expect(raw.reads, isNot(contains(aRoot)));
        expect(raw.reads.contains(bRoot), mode != 'ready');
        expect(_backupNotes((await raw.read('recovery/backup'))!), {
          'a': _note('a').toJson(),
          'b': expectedB,
        });
        if (mode == 'corrupt') {
          expect(raw.derivedCache.removed, contains('n/b'));
        }

        await _drain(repo);
        raw.derivedCache.gets.clear();
        await repo.restorePreviousBackup();
        expect(raw.derivedCache.gets, contains('n/replacement'));
        expect((await repo.loadNotebook('b')).toJson(), expectedB);
        expect(_backupNotes((await raw.read('recovery/backup'))!), {
          'replacement': _note('replacement').toJson(),
        });
      } finally {
        await repo.close();
      }
    });
  }

  for (final corrupt in [false, true]) {
    test(
      '${corrupt ? 'corrupt' : 'missing'} partial entry falls back only for that notebook',
      () async {
        final raw = _Store();
        await _seed(raw);
        final worker = await _open(raw);
        await _drain(worker);
        await worker.close();
        if (corrupt) {
          final old = raw.derivedCache.entries['n/b']!;
          raw.derivedCache.entries['n/b'] = (
            old.$1,
            Uint8List.fromList([0, 1, 2]),
          );
        } else {
          raw.derivedCache.entries.remove('n/b');
        }
        // A notebook fallback must work even when its page pack is absent.
        raw.derivedCache.entries.remove('p/page/b/b-page');
        final cold = await _open(raw);
        raw.reads.clear();
        expect(_backupNotes(await cold.exportBackup()), {
          'a': _note('a').toJson(),
          'b': _note('b').toJson(),
        });
        expect(cold.notebook('a'), isNull);
        expect(cold.notebook('b'), isNotNull);
        expect(raw.reads.any((key) => key.contains('/points/')), isTrue);
        if (corrupt) expect(raw.derivedCache.removed, contains('n/b'));
        await cold.close();
      },
    );
  }

  test(
    'read-only catalog inspections do not restart cache preparation',
    () async {
      final raw = _Store();
      await _seed(raw);
      final cold = await _open(raw);
      expect(await cold.store.read('catalog'), isNotNull);
      var polls = 0;
      raw.onBatch = () async {
        polls++;
        expect(await cold.store.read('catalog'), isNotNull);
      };
      await _drain(cold);
      expect(polls, greaterThan(0));
      expect(raw.derivedCache.entries, hasLength(4));
      await cold.close();
    },
  );

  test(
    'loss of idle status cancels the page and retries without publication',
    () async {
      final raw = _Store();
      await _seed(raw);
      final cold = await _open(raw);
      var idle = true;
      raw.onBatch = () async {
        idle = false;
      };
      expect(await cold.prepareIdleStep(() => idle), isTrue);
      expect(raw.derivedCache.puts, 0);
      expect(cold.notebooks, isEmpty);
      raw.onBatch = null;
      await _drain(cold);
      expect(raw.derivedCache.entries, hasLength(4));
      await cold.close();
    },
  );

  test(
    'foreground save revokes a blocked worker without joining its queue',
    () async {
      final raw = _Store();
      await _seed(raw);
      final cold = await _open(raw);
      final entered = Completer<void>(), release = Completer<void>();
      raw.onBatch = () async {
        entered.complete();
        await release.future;
      };
      final pending = cold.prepareIdleStep(() => true);
      await entered.future;
      try {
        await cold
            .saveSettings({'theme': 'dark'})
            .timeout(const Duration(seconds: 5));
        expect(cold.settings['theme'], 'dark');
        expect(raw.derivedCache.puts, 0);
      } finally {
        release.complete();
        await pending;
      }
      expect(raw.derivedCache.puts, 0);
      raw.onBatch = null;
      await _drain(cold);
      expect(cold.notebooks, isEmpty);
      await cold.close();
    },
  );

  test(
    'in-flight cancellation preserves coalesced latest page and note tasks',
    () async {
      final raw = _Store();
      await _seed(raw);
      final repo = await _open(raw);
      await _drain(repo);
      final original = await repo.loadNotebook('a');
      final edited = original.copyWith(
        pages: [original.pages.single.copyWith(label: 'one')],
      );
      await repo.saveNotebook(edited);
      raw.derivedCache.checked.clear();
      final entered = Completer<void>(), release = Completer<void>();
      var first = true;
      raw.onBatch = () async {
        if (!first) return;
        first = false;
        entered.complete();
        await release.future;
      };
      final pending = repo.prepareIdleStep(() => true);
      await entered.future;
      // Concurrent idle callers share the same task, rather than consuming another key.
      final duplicate = repo.prepareIdleStep(() => true);
      final latest = edited.copyWith(
        pages: [edited.pages.single.copyWith(label: 'latest')],
      );
      await repo.saveNotebook(latest).timeout(const Duration(seconds: 5));
      await repo.saveNotebook(latest.copyWith(title: 'latest title'));
      release.complete();
      await Future.wait([pending, duplicate]);
      raw.onBatch = null;
      raw.derivedCache.checked.clear();
      await _drain(repo);
      expect(raw.derivedCache.checked, ['p/page/a/a-page', 'n/a']);
      final backup = _backupNotes(await repo.exportBackup());
      expect((backup['a'] as Map)['title'], 'latest title');
      expect(((backup['a'] as Map)['pages'] as List).single['label'], 'latest');
      await repo.close();
    },
  );

  test(
    'close cancels and awaits an in-flight worker before closing the store',
    () async {
      final raw = _Store();
      await _seed(raw);
      final cold = await _open(raw);
      final entered = Completer<void>(), release = Completer<void>();
      raw.onBatch = () async {
        entered.complete();
        await release.future;
      };
      final pending = cold.prepareIdleStep(() => true);
      await entered.future;
      final closes = raw.closes;
      var closed = false;
      final closing = cold.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      expect(raw.closes, closes);
      release.complete();
      await pending;
      await closing;
      expect(raw.closes, closes + 1);
      expect(raw.derivedCache.puts, 0);
      expect(cold.hasIdleWork, isFalse);
      expect(await cold.prepareIdleStep(() => true), isFalse);
    },
  );
}

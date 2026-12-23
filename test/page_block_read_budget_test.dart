import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_blocks.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _Reads extends MemoryKeyValueStore {
  final reads = <String>[];
  int inventories = 0;
  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    return super.read(key);
  }

  @override
  Future<List<String>> keys() {
    inventories++;
    return super.keys();
  }
}

class _BatchReads extends _Reads implements BatchKeyValueReader {
  final batches = <Set<String>>[];

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    final requested = keys.toSet();
    batches.add(requested);
    return {for (final key in requested) key: records[key]};
  }
}

NoteObject _stroke(String id) => NoteObject(
  id: id,
  type: ObjectType.ink,
  points: List.generate(
    32,
    (i) => InkPoint(
      i * .25,
      i * .5,
      time: i * 3,
      pressure: .75,
      tilt: .1,
      orientation: .2,
    ),
  ),
);

void main() {
  const codec = PageBlockCodec();
  test('compaction verifies retained blocks in batches without retaining orphaned blocks', () async {
    final raw = _BatchReads();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    final note = Notebook(
      id: 'kept',
      title: '保留',
      pages: [
        NotePage(id: 'p', objects: [_stroke('previous')]),
      ],
    );
    await repo.saveNotebook(note);
    await repo.saveNotebook(
      note.copyWith(
        pages: [
          NotePage(id: 'p', objects: [_stroke('current')]),
        ],
      ),
    );
    final current = store.pageRootFor('page/kept/p');
    raw.reads.clear();
    raw.batches.clear();
    expect(await store.compact(), greaterThanOrEqualTo(2));
    expect(raw.records.containsKey(current), isTrue);
    expect(raw.batches.expand((keys) => keys), isNotEmpty);
    expect(
      raw.reads.where(
        (key) =>
            key.startsWith('${PageBlockCodec.prefix}object/') ||
            key.startsWith('${PageBlockCodec.prefix}points/'),
      ),
      isEmpty,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
    await repo.close();
  });
  test(
    'cold purge does not read discarded ink or hydrate the retained note',
    () async {
      final raw = _Reads();
      final policy = AutomaticSnapshotPolicy.standard;
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw, snapshots: policy),
      );
      await repo.saveNotebook(
        Notebook(
          id: 'retain',
          title: '保留',
          pages: [
            NotePage(id: 'keep-page', objects: [_stroke('keep-ink')]),
          ],
        ),
      );
      await repo.saveNotebook(
        Notebook(
          id: 'discard',
          title: '删除',
          pages: [
            NotePage(id: 'purge-page', objects: [_stroke('purge-ink')]),
          ],
        ),
      );
      await repo.rememberNotebookPage('discard', 'purge-page');
      await repo.saveNotebookTextDrafts('discard', {'new': '草稿'});
      await repo.trashNotebooks(['discard']);
      await repo.close();

      final store = await PageBlockStore.open(raw, snapshots: policy);
      final discardedRoot = store.pageRootFor('page/discard/purge-page');
      expect(discardedRoot, isNotNull);
      final cold = await LibraryRepository.openCatalog(store: store);
      expect(await cold.readNotebookTextDrafts('discard'), {'new': '草稿'});
      raw.reads.clear();
      await cold.purgeTrashedItems(noteIds: ['discard']);

      final rootReads = raw.reads
          .where((key) => key.startsWith('${PageBlockCodec.prefix}page/'))
          .toList();
      expect(rootReads, hasLength(1));
      expect(rootReads.single, isNot(endsWith(discardedRoot!)));
      expect(cold.notebook('retain'), isNull);
      expect(cold.catalogEntries.single.id, 'retain');
      expect(raw.records['navigation/last-page/discard'], isNull);
      expect(raw.records['navigation/text-drafts/discard'], isNull);
      expect(await cold.noteSnapshots('discard'), isEmpty);
      expect(await cold.noteSnapshots('retain'), hasLength(1));
      expect((await cold.checkIntegrity()).isValid, isTrue);
      await cold.close();
    },
  );

  test('emptying trash verifies a retained page shared by live and snapshot roots once', () async {
    final raw = _Reads();
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy.standard,
    );
    final repo = await LibraryRepository.open(store: store);
    await repo.saveNotebook(
      Notebook(
        id: 'keep',
        title: '保留',
        pages: [
          NotePage(id: 'paper', objects: [_stroke('ink')]),
        ],
      ),
    );
    expect(await repo.noteSnapshots('keep'), hasLength(1));
    final discarded = await repo.createNotebook('删除');
    await repo.trashNotebooks([discarded.id]);
    raw.reads.clear();
    await repo.emptyTrash();
    expect(
      raw.reads.where((key) => key.startsWith('${PageBlockCodec.prefix}page/')),
      hasLength(1),
    );
    expect(repo.notebook(discarded.id), isNull);
    expect((await repo.checkIntegrity()).isValid, isTrue);
    await repo.close();
  });

  test('compaction removes deleted records from the write inventory', () async {
    final raw = _Reads();
    final store = await PageBlockStore.open(raw);
    final repo = await LibraryRepository.open(store: store);
    final a = Notebook(
      id: 'n',
      title: '原稿',
      pages: [
        NotePage(id: 'p', objects: [_stroke('a')]),
      ],
    );
    await repo.saveNotebook(a);
    await repo.saveNotebook(
      a.copyWith(
        pages: [
          NotePage(id: 'p', objects: [_stroke('b')]),
        ],
      ),
    );
    await store.compact();
    final keys = raw.records.keys.toSet();
    raw.reads.clear();
    await repo.saveNotebook(a);
    expect(
      raw.reads.where(
        (k) => k.startsWith(PageBlockCodec.prefix) && !keys.contains(k),
      ),
      isEmpty,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
    await repo.close();
  });

  test('failed commits do not add staged keys to the inventory', () async {
    final raw = _Reads();
    final repo = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    final a = Notebook(
      id: 'n',
      title: '原稿',
      pages: [
        NotePage(id: 'p', objects: [_stroke('a')]),
      ],
    );
    await repo.saveNotebook(a);
    final b = a.copyWith(
      pages: [
        NotePage(id: 'p', objects: [_stroke('b')]),
      ],
    );
    final keys = raw.records.keys.toSet();
    raw.failNextCommit = true;
    await expectLater(repo.saveNotebook(b), throwsStateError);
    expect(raw.records.keys.toSet(), keys);
    raw.reads.clear();
    await repo.saveNotebook(b);
    expect(
      raw.reads.where(
        (k) => k.startsWith(PageBlockCodec.prefix) && !keys.contains(k),
      ),
      isEmpty,
    );
    expect((await repo.checkIntegrity()).isValid, isTrue);
    await repo.close();
  });

  test('repeated validated columns are read once per decode', () async {
    final page = NotePage(
      id: 'p',
      objects: List.generate(150, (i) => _stroke('$i')),
    );
    final encoded = codec.encode(page);
    final reads = <String, int>{};
    final decoded = await codec.decode(encoded.manifest, (key) async {
      reads.update(key, (n) => n + 1, ifAbsent: () => 1);
      return encoded.records[key];
    });
    expect(decoded.page.toJson(), page.toJson());
    expect(reads.length, encoded.records.length);
    expect(reads.values.every((n) => n == 1), isTrue);
  });

  test(
    'point cache owns buffers and does not survive another decode',
    () async {
      final page = NotePage(id: 'p', objects: [_stroke('o'), _stroke('q')]);
      final encoded = codec.encode(page);
      final scratch = Uint8List(32 * 8);
      final decoded = await codec.decode(encoded.manifest, (key) async {
        final bytes = encoded.records[key]!;
        if (!key.contains('/points/')) return bytes;
        scratch.setAll(0, bytes);
        return scratch;
      });
      expect(decoded.page.toJson(), page.toJson());
      final corrupted = Map<String, Uint8List>.of(encoded.records);
      final key = corrupted.keys.firstWhere((k) => k.contains('/points/'));
      corrupted[key] = Uint8List(32 * 8);
      await expectLater(
        codec.decode(encoded.manifest, (key) async => corrupted[key]),
        throwsFormatException,
      );
    },
  );

  test(
    'new blocks skip absent reads without scanning inventory each save',
    () async {
      final raw = _Reads();
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.open(store: store);
      final note = Notebook(
        id: 'n',
        title: '读预算',
        pages: [
          NotePage(id: 'p', objects: [_stroke('a')]),
          NotePage(id: 'q', objects: [_stroke('a')]),
        ],
      );
      await repo.saveNotebook(note);
      expect(
        raw.reads.where((k) => k.startsWith(PageBlockCodec.prefix)),
        isEmpty,
      );
      final inventories = raw.inventories;
      raw.reads.clear();
      final next = note.copyWith(
        pages: [
          note.pages.first.copyWith(
            objects: [...note.pages.first.objects, _stroke('b')],
          ),
          note.pages.last,
        ],
      );
      await repo.saveNotebook(next);
      expect(raw.inventories, inventories);
      final blockReads = raw.reads
          .where((k) => k.startsWith(PageBlockCodec.prefix))
          .toList();
      expect(blockReads.every((k) => k.contains('/points/')), isTrue);
      expect(blockReads.toSet().length, blockReads.length);
      expect((await repo.checkIntegrity()).isValid, isTrue);
      await repo.close();
    },
  );

  test(
    'existing corrupt blocks still get repaired on an explicit new write',
    () async {
      final raw = _Reads();
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final first = Notebook(
        id: 'n',
        title: '原稿',
        pages: [
          NotePage(id: 'p', objects: [_stroke('a')]),
        ],
      );
      await repo.saveNotebook(first);
      final key = raw.records.keys.firstWhere((k) => k.contains('/points/'));
      final expected = Uint8List.fromList(raw.records[key]!);
      raw.records[key] = Uint8List(expected.length);
      final next = first.copyWith(
        pages: [
          first.pages.first.copyWith(objects: [_stroke('a'), _stroke('b')]),
        ],
      );
      await repo.saveNotebook(next);
      expect(raw.records[key], expected);
      expect((await repo.checkIntegrity()).isValid, isTrue);
      await repo.close();
    },
  );
}

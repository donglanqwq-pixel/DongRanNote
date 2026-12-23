import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_model_store.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class _StartupStore extends MemoryKeyValueStore
    implements BatchKeyValueReader, StoreReadValidation, StoreKeyLookup {
  final reads = <String>[];
  final batches = <List<String>>[];
  int keyScans = 0;
  bool failValidation = false;
  bool failBatch = false;
  bool closed = false;
  void Function()? afterBatch;

  @override
  Future<bool> containsKey(String key) async => records.containsKey(key);

  @override
  Future<Uint8List?> read(String key) async {
    reads.add(key);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    final requested = keys.toList();
    batches.add(requested);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    if (failBatch) throw StateError('injected batch failure');
    final values = {for (final key in requested) key: await super.read(key)};
    afterBatch?.call();
    return values;
  }

  @override
  Future<List<String>> keys() async {
    keyScans++;
    return super.keys();
  }

  @override
  Future<void> validateRead() async {
    if (failValidation) throw const StoreConflictException();
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void _seed(MemoryKeyValueStore store, int count, {bool legacy = false}) {
  final ids = List.generate(count, (i) => 'note-$i');
  store.records['catalog'] = encodeJson({
    'version': 1,
    'revision': 7,
    'folders': <dynamic>[],
    'notebooks': ids,
    'assets': <dynamic>[],
    'settings': {'theme': 'dark'},
    'recent': <String, String>{},
  });
  for (final id in ids) {
    final page = NotePage(id: '$id-page');
    final note = Notebook(id: id, title: id, pages: [page]);
    store.records['notebook/$id'] = encodeJson({
      ...note.toJson()..remove('pages'),
      'pageIds': [page.id],
      if (!legacy) 'visiblePageCount': 1,
    });
    store.records['page/$id/${page.id}'] = encodeJson(page.toJson());
  }
}

void main() {
  test('synthetic catalog startup metadata read budget', () async {
    final store = _StartupStore();
    _seed(store, 300);
    // Large stores may have far more physical page/sample keys than notebooks.
    for (var i = 0; i < 10000; i++) {
      store.records['unrelated/$i'] = Uint8List(0);
    }
    final watch = Stopwatch()..start();
    final repo = await LibraryRepository.openCatalog(store: store);
    watch.stop();
    print(
      'startup notes=300 elapsedMs=${watch.elapsedMilliseconds} '
      'reads=${store.reads.length} batches=${store.batches.length} '
      'keyScans=${store.keyScans}',
    );
    expect(repo.catalogEntries.length, 300);
    expect(repo.notebooks, isEmpty);
    expect(repo.settings['theme'], 'dark');
    expect(repo.hasRecoveryBackup, isFalse);
    expect(store.reads, ['catalog']);
    expect(store.batches.map((batch) => batch.length), [128, 128, 44]);
    expect(store.keyScans, 0);
    await repo.close();
  });

  test(
    'wrapped startup batches metadata and does not read recovery bytes',
    () async {
      final store = _StartupStore();
      _seed(store, 129);
      store.records['recovery/backup'] = Uint8List(1024 * 1024);
      final repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(store),
      );
      expect(repo.catalogEntries.length, 129);
      expect(repo.hasRecoveryBackup, isTrue);
      expect(store.batches.map((batch) => batch.length), [128, 1]);
      expect(store.reads, ['catalog', 'catalog']);
      expect(store.keyScans, 0);
      await repo.close();
    },
  );

  test('legacy metadata and non-batch stores remain readable', () async {
    final store = MemoryKeyValueStore();
    _seed(store, 3, legacy: true);
    final repo = await LibraryRepository.openCatalog(store: store);
    expect(repo.catalogEntries.map((entry) => entry.visiblePageCount), [
      1,
      1,
      1,
    ]);
    expect(repo.notebooks, isEmpty);
    await repo.close();
  });

  test(
    'wrapped startup rejects a catalog generation changed during batch',
    () async {
      final raw = _StartupStore();
      _seed(raw, 2);
      final store = await PageBlockStore.open(raw);
      raw.afterBatch = () {
        final catalog = decodeJsonMap(raw.records['catalog']!);
        catalog['revision'] = 8;
        raw.records['catalog'] = encodeJson(catalog);
      };
      await expectLater(
        LibraryRepository.openCatalog(store: store),
        throwsA(isA<StoreConflictException>()),
      );
      expect(raw.closed, isTrue);
    },
  );

  for (final fault in ['missing', 'mismatch', 'batch', 'validation']) {
    test('startup rejects $fault and closes the failed store', () async {
      final store = _StartupStore();
      _seed(store, 130);
      if (fault == 'missing') store.records.remove('notebook/note-129');
      if (fault == 'mismatch') {
        final metadata = decodeJsonMap(store.records['notebook/note-129']!);
        metadata['id'] = 'wrong';
        store.records['notebook/note-129'] = encodeJson(metadata);
      }
      store.failBatch = fault == 'batch';
      store.failValidation = fault == 'validation';
      await expectLater(
        LibraryRepository.openCatalog(store: store),
        fault == 'batch'
            ? throwsStateError
            : fault == 'validation'
            ? throwsA(isA<StoreConflictException>())
            : throwsFormatException,
      );
      expect(store.closed, isTrue);
    });
  }

  test(
    'wrapped batch read preserves logical records and private-key boundary',
    () async {
      final raw = _StartupStore();
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(
        Notebook(
          id: 'n',
          title: 'n',
          pages: [NotePage(id: 'p')],
        ),
      );
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2, 3]),
        filename: 'a',
      );
      raw.batches.clear();
      final values = await store.readMany([
        'catalog',
        'notebook/n',
        'page/n/p',
        'asset/${asset.id}',
        'missing',
      ]);
      expect(decodeJsonMap(values['catalog']!)['version'], 1);
      expect(decodeJsonMap(values['page/n/p']!)['id'], 'p');
      expect(values['asset/${asset.id}'], [1, 2, 3]);
      expect(values['missing'], isNull);
      expect(raw.batches.first, ['notebook/n', 'missing']);
      expect(await store.containsKey('catalog'), isTrue);
      expect(await store.containsKey('page/n/p'), isTrue);
      expect(await store.containsKey('asset/${asset.id}'), isTrue);
      expect(await store.containsKey('missing'), isFalse);
      await expectLater(
        store.readMany(['${PageBlockCodec.prefix}private']),
        throwsArgumentError,
      );
      await expectLater(
        store.containsKey('${PageBlockCodec.prefix}private'),
        throwsArgumentError,
      );
      await repo.close();
      await expectLater(store.containsKey('catalog'), throwsStateError);
      await expectLater(store.readMany([]), throwsStateError);
    },
  );
}

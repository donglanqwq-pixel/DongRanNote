import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/key_value_store.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_read_pack.dart';

class _Cache implements DerivedCache {
  final entries = <String, (String, Uint8List)>{};
  int gets = 0, puts = 0;
  @override
  Future<Uint8List?> get(String key, String version) async {
    gets++;
    final entry = entries[key];
    return entry?.$1 == version ? Uint8List.fromList(entry!.$2) : null;
  }

  @override
  Future<bool> containsVersion(String key, String version) async =>
      entries[key]?.$1 == version;
  @override
  Future<void> put(String key, String version, Uint8List data) async {
    puts++;
    entries[key] = (version, Uint8List.fromList(data));
  }

  @override
  Future<void> remove(String key) async {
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
  int reads = 0, batches = 0;
  Future<void> Function()? onBatch;
  @override
  Future<Uint8List?> read(String key) {
    reads++;
    return super.read(key);
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    batches++;
    await onBatch?.call();
    return {for (final key in keys) key: await super.read(key)};
  }
}

NotePage _page([String label = 'original']) => NotePage(
  id: 'p',
  label: label,
  objects: List.generate(
    40,
    (j) => NoteObject(
      id: 'o$j',
      type: ObjectType.ink,
      points: List.generate(
        30,
        (i) => InkPoint(
          i + j.toDouble(),
          i.toDouble(),
          time: i.toDouble(),
          pressure: .75,
          tilt: .3,
          orientation: -.2,
        ),
      ),
    ),
  ),
);

Future<PageBlockStore> _seed(_Store raw) async {
  final store = await PageBlockStore.open(raw);
  await store.commitPages(
    {'page/n/p': _page()},
    records: {
      'catalog': encodeJson({
        'version': 1,
        'notebooks': <String>[],
        'assets': [],
      }),
    },
  );
  return store;
}

void main() {
  test('cold same-root hit needs one cache read and no authoritative reads; state remains incremental', () async {
    final raw = _Store();
    final store = await _seed(raw);
    final commits = raw.commitCount;
    await store.preparePagePack('page/n/p', shouldContinue: () => true);
    expect(raw.derivedCache.puts, 1);
    expect(raw.commitCount, commits);
    final cold = await PageBlockStore.open(raw);
    raw.reads = 0;
    raw.batches = 0;
    final page = (await cold.readPage('page/n/p'))!;
    expect(page.toJson(), _page().toJson());
    expect(raw.reads, 0);
    expect(raw.batches, 0);
    expect(raw.derivedCache.gets, 1);
    final before = raw.records.keys
        .where((k) => k.contains('/points/'))
        .toSet();
    await cold.commitPages({'page/n/p': page.copyWith(label: 'changed')});
    expect(
      raw.records.keys.where((k) => k.contains('/points/')).toSet(),
      before,
    );
    final edited = await PageBlockStore.open(raw);
    expect((await edited.readPage('page/n/p'))!.label, 'changed');
    expect(raw.reads, greaterThan(0));
  });

  test(
    'bad read pack falls back; authority audit never trusts good pack',
    () async {
      final raw = _Store();
      final store = await _seed(raw);
      await store.preparePagePack('page/n/p', shouldContinue: () => true);
      final entry = raw.derivedCache.entries['p/page/n/p']!;
      raw.derivedCache.entries['p/page/n/p'] = (
        entry.$1,
        Uint8List.fromList(entry.$2)..[0] = 0,
      );
      final cold = await PageBlockStore.open(raw);
      raw.reads = 0;
      expect((await cold.readPage('page/n/p'))!.toJson(), _page().toJson());
      expect(raw.reads, greaterThan(0));
      expect(raw.derivedCache.entries, isEmpty);
      await store.preparePagePack('page/n/p', shouldContinue: () => true);
      final brokenKey = raw.records.keys.firstWhere(
        (k) => k.contains('/points/'),
      );
      raw.records[brokenKey] = Uint8List(1);
      final cachedCold = await PageBlockStore.open(raw);
      expect(await cachedCold.readPage('page/n/p'), isNotNull);
      await expectLater(cachedCold.read('page/n/p'), throwsFormatException);
    },
  );

  test(
    'cancelled or changed-root preparation never publishes partial package',
    () async {
      final raw = _Store();
      final store = await _seed(raw);
      var active = true;
      raw.onBatch = () async {
        active = false;
      };
      await store.preparePagePack('page/n/p', shouldContinue: () => active);
      expect(raw.derivedCache.puts, 0);
      expect(raw.batches, 1);
      raw.onBatch = null;
      await store.preparePagePack('page/n/p', shouldContinue: () => true);
      expect(raw.derivedCache.puts, 1);
      final reads = raw.reads, batches = raw.batches;
      await store.preparePagePack('page/n/p', shouldContinue: () => true);
      expect(raw.reads, reads);
      expect(raw.batches, batches);
      expect(raw.derivedCache.puts, 1);
    },
  );

  test('root change during prepare discards former generation', () async {
    final raw = _Store();
    final store = await _seed(raw);
    final root = store.pageRootFor('page/n/p');
    raw.onBatch = () async {
      raw.onBatch = null;
      await store.commitPages({'page/n/p': _page('new generation')});
    };
    await store.preparePagePack('page/n/p', shouldContinue: () => true);
    expect(store.pageRootFor('page/n/p'), isNot(root));
    expect(raw.derivedCache.puts, 0);
    await store.preparePagePack('page/n/p', shouldContinue: () => true);
    expect(raw.derivedCache.puts, 1);
    final cold = await PageBlockStore.open(raw);
    expect((await cold.readPage('page/n/p'))!.label, 'new generation');
  });

  test('authority maintenance cancellation ends at batch boundary', () async {
    final raw = _Store();
    await _seed(raw);
    final cold = await PageBlockStore.open(raw);
    var active = true;
    raw.onBatch = () async {
      active = false;
    };
    raw.batches = 0;
    expect(
      await cold.readPageForMaintenance(
        'page/n/p',
        shouldContinue: () => active,
      ),
      isNull,
    );
    expect(raw.batches, 1);
  });

  test('maintenance reads do not populate identity cache and cancellation returns null', () async {
    final raw = _Store();
    final store = await _seed(raw);
    await store.preparePagePack('page/n/p', shouldContinue: () => true);
    final cold = await PageBlockStore.open(raw);
    expect(
      await cold.readPageForMaintenance(
        'page/n/p',
        shouldContinue: () => false,
      ),
      isNull,
    );
    expect(
      (await cold.readPageForMaintenance(
        'page/n/p',
        shouldContinue: () => true,
      ))!.toJson(),
      _page().toJson(),
    );
    final gets = raw.derivedCache.gets;
    await cold.readPage('page/n/p');
    expect(raw.derivedCache.gets, gets + 1);
    var checks = 0;
    final cancelled = await PageBlockStore.open(raw);
    expect(
      await cancelled.readPageForMaintenance(
        'page/n/p',
        shouldContinue: () => ++checks < 5,
      ),
      isNull,
    );
  });

  test(
    'binary pack has strict size, duplicate and trailing-byte guards',
    () async {
      final records = {
        'a': Uint8List.fromList([1, 2, 3]),
      };
      final encoded = await PageReadPack.encode(records, () => true);
      expect((await PageReadPack.decode(encoded))['a'], [1, 2, 3]);
      final duplicate = Uint8List.fromList([...encoded, ...encoded.sublist(9)]);
      ByteData.sublistView(duplicate).setUint32(5, 2);
      await expectLater(PageReadPack.decode(duplicate), throwsFormatException);
      await expectLater(
        PageReadPack.decode(
          Uint8List.sublistView(encoded, 0, encoded.length - 1),
        ),
        throwsFormatException,
      );
      await expectLater(
        PageReadPack.decode(Uint8List.fromList([...encoded, 0])),
        throwsFormatException,
      );
      await expectLater(
        PageReadPack.encode({
          'x': Uint8List(PageReadPack.maxBytes),
        }, () => true),
        throwsA(isA<PageReadPackTooLarge>()),
      );
      await expectLater(
        PageReadPack.encode(records, () => false),
        throwsA(isA<PageReadPackCancelled>()),
      );
    },
  );
}

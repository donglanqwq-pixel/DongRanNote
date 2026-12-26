import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_shim.dart';

import 'package:lightweight_notes/data/derived_cache_indexed_db.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/platform/derived_cache_io.dart';

import 'support/derived_cache_cases.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory('build/tool-temp/derived-cache-tests')
        .create(recursive: true);
    root = await root.createTemp('case-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  test(
    'formal providers are lazy, isolated and do not affect authoritative saves',
    () async {
      final store = await FileKeyValueStore.open(
        Directory('${root.path}/formal'),
      );
      final cache = store.derivedCache;
      expect(
        await Directory('${store.directory.path}/derived-cache-v1').exists(),
        isFalse,
      );
      await cache.put('cache', 'v', Uint8List.fromList([8]));
      await store.commit({
        'authoritative': Uint8List.fromList([9]),
      });
      await cache.retainKeys({});
      expect(await store.read('authoritative'), [9]);
      final sizes = await Directory('${store.directory.path}/derived-cache-v1')
          .list()
          .toList();
      var total = 0;
      for (final file in sizes.whereType<File>()) {
        total += await file.length();
      }
      expect(total, lessThanOrEqualTo(derivedCacheMaxBytes));
      await store.close();
      final factory = newIdbFactoryMemory();
      final db = await factory.open(
        'formal',
        version: 1,
        onUpgradeNeeded: (e) {
          e.database.createObjectStore('records');
        },
      );
      final idb = IndexedDbKeyValueStore(db);
      await idb.derivedCache.put('cache', 'v', Uint8List.fromList([8]));
      await idb.commit({
        'authoritative': Uint8List.fromList([9]),
      });
      await idb.derivedCache.retainKeys({});
      expect(db.version, 1);
      expect(db.objectStoreNames, ['records']);
      expect(await idb.keys(), ['authoritative']);
      expect(await idb.read('authoritative'), [9]);
      await idb.close();
    },
  );
  group('file', () {
    derivedCacheCases(
      (name) async =>
          FileDerivedCache(Directory('${root.path}/$name/derived-cache-v1')),
    );
    test(
      'speculative writes leave a full cache alone, normal writes evict',
      () async {
        final dir = await Directory('${root.path}/full').create();
        final cache = FileDerivedCache(dir);
        addTearDown(cache.close);
        final occupied = File('${dir.path}/occupied.entry');
        final handle = await occupied.open(mode: FileMode.write);
        await handle.truncate(derivedCacheMaxBytes);
        await handle.close();
        await withIdlePagePriority(
          () => cache.put('page', 'v', Uint8List(1)),
          () => true,
          stopPrefetch: () => true,
        );
        expect(await occupied.exists(), isTrue);
        expect(await cache.containsVersion('page', 'v'), isFalse);
        await cache.put('page', 'v', Uint8List(1));
        expect(await occupied.exists(), isFalse);
        expect(await cache.get('page', 'v'), [0]);
      },
    );
    test('corruption and unavailable cache become misses', () async {
      final dir = Directory('${root.path}/bad');
      final cache = FileDerivedCache(dir);
      await cache.put('key', 'v', Uint8List.fromList([1, 2, 3]));
      final file = (await dir.list().toList()).whereType<File>().firstWhere(
        (e) => e.path.endsWith('.entry'),
      );
      final bytes = await file.readAsBytes();
      bytes[bytes.length - 1] ^= 1;
      await file.writeAsBytes(bytes);
      expect(await cache.get('key', 'v'), isNull);
      await file.writeAsBytes([255]);
      expect(await cache.containsVersion('key', 'v'), isFalse);
      expect(await cache.get('key', 'v'), isNull);
      await cache.close();
      final obstacle = File('${root.path}/not-directory');
      await obstacle.writeAsString('x');
      final unavailable = FileDerivedCache(Directory(obstacle.path));
      await unavailable.put('key', 'v', Uint8List(1));
      expect(await unavailable.get('key', 'v'), isNull);
      await unavailable.close();
    });
  });
  group('indexeddb memory exact transaction implementation', () {
    late IdbFactory factory;
    setUp(() {
      factory = newIdbFactoryMemory();
    });
    derivedCacheCases((name) async => IndexedDbDerivedCache(factory, name));
    test(
      'large values roundtrip by bounded pieces and leave no orphan on shrink',
      () async {
        final cache = IndexedDbDerivedCache(factory, 'pieces');
        final data = Uint8List(512 * 1024 + 11);
        for (var i = 0; i < data.length; i++) {
          data[i] = (i + (i >> 15)) & 255;
        }
        await cache.put('p/test', 'a', data);
        final db = await factory.open('pieces::derived-cache-v1');
        Future<int> count() async {
          final tx = db.transaction('values', idbModeReadOnly);
          final n = await tx.objectStore('values').count();
          await tx.completed;
          return n;
        }

        expect(await count(), greaterThan(1));
        expect(await cache.get('p/test', 'a'), orderedEquals(data));
        await cache.put('p/test', 'b', Uint8List.fromList([77]));
        expect(await count(), 1);
        expect(await cache.get('p/test', 'a'), isNull);
        expect(await cache.get('p/test', 'b'), [77]);
        await cache.retainKeys({});
        expect(await count(), 0);
        await cache.close();
        db.close();
      },
    );
    test('corrupt value and digest fail closed', () async {
      final cache = IndexedDbDerivedCache(factory, 'corrupt');
      await cache.put('k', 'v', Uint8List.fromList([1]));
      final db = await factory.open('corrupt::derived-cache-v1');
      final tx = db.transaction('values', idbModeReadWrite);
      await tx.objectStore('values').put(Uint8List.fromList([1]), 'k');
      await tx.completed;
      expect(await cache.get('k', 'v'), isNull);
      await cache.close();
      db.close();
    });
  });
}

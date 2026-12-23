import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/page_blocks.dart';
import 'package:lightweight_notes/data/store_contract.dart';
import 'package:lightweight_notes/platform/file_blob_packs.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  late Directory root;
  setUp(() async {
    final parent = await Directory(
      'build/tool-temp/verification/ipad-inking-20261117/pack-tests',
    ).create(recursive: true);
    root = await parent.createTemp('synthetic-');
  });
  tearDown(() async {
    final parent = await Directory(
      'artifacts/reports/verification/ipad-inking-20261117/pack-tests',
    ).resolveSymbolicLinks();
    final resolved = await root.resolveSymbolicLinks();
    if (!resolved.startsWith('$parent${Platform.pathSeparator}synthetic-')) {
      throw StateError('unexpected path');
    }
    await root.delete(recursive: true);
  });
  Map<String, Uint8List> records({int seed = 0, int size = 1200}) {
    final result = <String, Uint8List>{};
    for (var i = 0; i < 300; i++) {
      final bytes = Uint8List(size)
        ..[0] = (i + seed) & 255
        ..[1] = (i + seed) >> 8;
      result['${PageBlockCodec.prefix}points/${sha256.convert(bytes)}'] = bytes;
    }
    return result;
  }

  test(
    'packed index references require exact digest, decimal widths and extent',
    () {
      final h = 'ab' * 32;
      final key = '${PageBlockCodec.prefix}points/$h';
      validateFileRef('catalog', h, 1);
      validateFileRef(key, '$h:245760:16384', 2);
      expect(parseRange('$h:000000:00001'), (blob: h, offset: 0, length: 1));
      for (final ref in [
        '$h::1',
        '$h:0:',
        '$h:0:0',
        '$h:1:16385',
        '$h:245761:16384',
        '$h:0000000:1',
        '$h:0:000001',
        '$h:+1:1',
        '$h:0:1x',
        '$h:0:1:1',
        '${h.toUpperCase()}:0:1',
        '${h.substring(1)}:00:1',
      ]) {
        expect(() => validateFileRef(key, ref, 3), throwsFormatException);
      }
      for (final badKey in ['asset/$h', '${key}0', key.toUpperCase()]) {
        expect(
          () => validateFileRef(badKey, '$h:0:1', 2),
          throwsFormatException,
        );
      }
      expect(() => validateFileRef(key, '$h:0:1', 1), throwsFormatException);
    },
  );

  test(
    'page-scoped reader verifies logical digest for loose and packed data',
    () async {
      final w = await FileKeyValueStore.open(root);
      final source = records();
      final keys = source.keys.toList();
      final wrong = '${PageBlockCodec.prefix}points/${'0' * 64}';
      await w.commit({
        ...source,
        wrong: Uint8List.fromList([9]),
      });
      final read = w.newVerifiedPageReader();
      final first = await read(keys.take(2));
      first[keys.first]![0] ^= 255;
      expect((await read([keys.first]))[keys.first], source[keys.first]);
      expect(await read(['missing']), {'missing': null});
      await expectLater(read([wrong]), throwsFormatException);
      await w.close();
      await expectLater(read([keys.first]), throwsStateError);
    },
  );

  Future<Map<String, dynamic>> envelope([String name = 'index.json']) async =>
      jsonDecode(await File('${root.path}/$name').readAsString())
          as Map<String, dynamic>;
  test(
    'packs survive cold open, mixed loose writes, retirement and stale pins',
    () async {
      final w = await FileKeyValueStore.open(root);
      await w.commit({
        'catalog': Uint8List.fromList([1]),
      });
      final data = records();
      await w.commit(data);
      final index = await envelope();
      expect(index['version'], 2);
      final locations = jsonDecode(index['payload'] as String) as Map;
      final packs = data.keys
          .map((k) => physicalBlob(locations[k] as String))
          .toSet();
      expect(packs.length, 2);
      final r = await FileKeyValueStore.open(root);
      try {
        expect(await r.keys(), ['catalog', ...data.keys]);
        final loaded = await r.readMany([...data.keys, 'missing', 'catalog']);
        expect(loaded['missing'], isNull);
        expect(loaded['catalog'], [1]);
        for (final key in data.keys) {
          expect(loaded[key], orderedEquals(data[key]!));
        }
        final first = data.keys.first;
        loaded[first]![0] ^= 123;
        expect(await r.read(first), data[first]);
        await w.commit({
          'catalog': Uint8List.fromList([2]),
        }, deletes: data.keys.toSet());
        await w.commit({
          'catalog': Uint8List.fromList([3]),
        });
        await w.compact();
        expect(await r.read(first), data[first]);
        await expectLater(
          r.commit({'catalog': Uint8List(0)}),
          throwsA(isA<StoreConflictException>()),
        );
      } finally {
        await r.close();
      }
      await w.compact();
      for (final id in packs) {
        expect(await File('${root.path}/blobs/$id').exists(), isFalse);
      }
      await w.close();
    },
  );
  test('published pack slices detect truncation/corruption; explicit writes repair', () async {
    final w = await FileKeyValueStore.open(root);
    final data = records();
    try {
      await w.commit(data);
      final payload =
          jsonDecode((await envelope())['payload'] as String) as Map;
      final keys = data.keys.take(2).toList();
      final r = parseRange(payload[keys.first] as String);
      final f = File('${root.path}/blobs/${r.blob}');
      final bytes = await f.readAsBytes()
        ..[r.offset] ^= 127;
      await f.writeAsBytes(bytes);
      await expectLater(w.read(keys.first), throwsFormatException);
      await expectLater(w.readMany(keys), throwsFormatException);
      await w.commit(data);
      expect(await w.read(keys.first), data[keys.first]);
      await f.writeAsBytes([0]);
      await expectLater(w.readMany(keys), throwsFormatException);
      await w.commit({keys.first: data[keys.first]!});
      expect(await w.read(keys.first), data[keys.first]);
    } finally {
      await w.close();
    }
  });
  test(
    'upgrading fences both generations; a future format cannot fall back',
    () async {
      final writer = await FileKeyValueStore.open(root);
      await writer.commit({
        'seed': Uint8List.fromList([1]),
      });
      final seed = await envelope();
      await writer.commit(records());
      final previous = await envelope('index.previous.json');
      expect(previous['version'], 2);
      expect(previous['generation'], seed['generation']);
      expect(previous['payload'], seed['payload']);
      await writer.close();
      final future = await envelope()
        ..['version'] = 4;
      final path = File('${root.path}/index.json');
      await path.writeAsString(jsonEncode(future));
      await expectLater(FileKeyValueStore.open(root), throwsFormatException);
      expect(await envelope(), future);
    },
  );

  test(
    'recovered v1 can retry publication after fencing its only good index',
    () async {
      final seed = await FileKeyValueStore.open(root);
      await seed.commit({
        'seed': Uint8List.fromList([1]),
      });
      await seed.commit({
        'other': Uint8List.fromList([2]),
      });
      await seed.close();
      await File('${root.path}/index.json').delete();
      final recovered = await FileKeyValueStore.open(root);
      try {
        final obstruction = await Directory('${root.path}/index.json.pending')
            .create();
        final data = records();
        await expectLater(
          recovered.commit(data),
          throwsA(isA<FileSystemException>()),
        );
        expect(await recovered.keys(), ['seed']);
        await obstruction.delete();
        await recovered.commit(data);
        expect(await recovered.read(data.keys.first), data.values.first);
      } finally {
        await recovered.close();
      }
    },
  );

  test('failed bulk publication preserves v1; previous index recovers packed generation', () async {
    final w = await FileKeyValueStore.open(root);
    final head = File('${root.path}/index.json');
    final data = records();
    try {
      await w.commit({
        'catalog': Uint8List.fromList([1]),
      });
      final before = await head.readAsBytes();
      final obstruction = await Directory('${root.path}/index.json.pending')
          .create();
      await expectLater(w.commit(data), throwsA(isA<FileSystemException>()));
      expect(await head.readAsBytes(), before);
      expect(await w.keys(), ['catalog']);
      await obstruction.delete();
      await w.commit(data);
      await w.commit({
        'catalog': Uint8List.fromList([2]),
      });
      await head.writeAsString('damaged');
      final rescue = await FileKeyValueStore.open(root);
      try {
        expect(rescue.recoveredPreviousIndex, isTrue);
        expect(await rescue.read('catalog'), [1]);
        expect(await rescue.read(data.keys.last), data.values.last);
      } finally {
        await rescue.close();
      }
    } finally {
      await w.close();
    }
  });
}

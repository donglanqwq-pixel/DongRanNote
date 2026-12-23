import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  late Directory directory;
  setUp(() async {
    final parent = await Directory('build/tool-temp/verification/native-blob-write-tests')
        .create(recursive: true);
    directory = await parent.createTemp('store-');
  });
  tearDown(() async {
    final workspace = await Directory.current.resolveSymbolicLinks();
    final target = await directory.resolveSymbolicLinks();
    if (!target.startsWith(
      '$workspace${Platform.pathSeparator}build${Platform.pathSeparator}',
    )) {
      throw StateError(
        'Refusing cleanup outside the workspace build directory',
      );
    }
    await directory.delete(recursive: true);
  });

  test('batch read uses the pinned generation and rejects missing or damaged blobs', () async {
    final store = await FileKeyValueStore.open(directory);
    final first = Uint8List.fromList([6, 2, 1]);
    await store.commit({
      'a': first,
      'alias': first,
      'b': Uint8List.fromList([3]),
    });
    final stale = await FileKeyValueStore.open(directory);
    await store.commit({
      'a': Uint8List.fromList([7]),
    });
    try {
      final values = await stale.readMany(['b', 'missing', 'a', 'alias', 'a']);
      expect(values.keys, ['b', 'missing', 'a', 'alias']);
      expect(values['missing'], isNull);
      expect(values['a'], first);
      values['a']![0] = 0;
      expect(values['alias'], first);
      expect((await store.readMany(['a']))['a'], [7]);
      final blob = File('${directory.path}/blobs/${sha256.convert(first)}');
      await blob.writeAsBytes([9]);
      await expectLater(stale.readMany(['b', 'a']), throwsFormatException);
      await blob.delete();
      await expectLater(stale.readMany(['b', 'a']), throwsFormatException);
    } finally {
      await stale.close();
      await store.close();
    }
    await expectLater(store.readMany([]), throwsStateError);
  });
  test('large originals retain exact content across batch writes', () async {
    final store = await FileKeyValueStore.open(directory);
    try {
      final a = Uint8List(1024 * 1024 + 1)..fillRange(0, 1024 * 1024 + 1, 7);
      final b = Uint8List.fromList(a)..[0] = 8;
      await store.commit({
        'large-a': a,
        'small': Uint8List.fromList([1]),
        'large-b': b,
        'large-copy': a,
      });
      expect(await store.keys(), ['large-a', 'small', 'large-b', 'large-copy']);
      expect(await store.read('large-a'), a);
      expect(await store.read('large-b'), b);
      expect(await store.read('large-copy'), a);
      expect(
        (await Directory('${directory.path}/blobs').list().toList()).length,
        3,
      );
    } finally {
      await store.close();
    }
  });

  test(
    'bulk blob preparation preserves key order and shares duplicate content',
    () async {
      final store = await FileKeyValueStore.open(directory);
      try {
        final writes = {
          for (var i = 0; i < 64; i++) 'key-$i': Uint8List.fromList([i, 2, 3]),
          for (var i = 0; i < 64; i++)
            'duplicate-$i': Uint8List.fromList([250, 2, 3]),
        };
        await store.commit(writes);
        expect(await store.keys(), writes.keys.toList());
        expect(
          (await Directory('${directory.path}/blobs').list().toList()).length,
          65,
        );
        for (final entry in writes.entries) {
          expect(await store.read(entry.key), entry.value);
        }
      } finally {
        await store.close();
      }
    },
  );

  test('failed blob preparation drains workers and never publishes a partial index', () async {
    final store = await FileKeyValueStore.open(directory);
    try {
      await store.commit({
        'original': Uint8List.fromList([1]),
      });
      final before = await File('${directory.path}/index.json').readAsBytes();
      final bad = Uint8List.fromList([250, 251, 252]);
      final hash = sha256.convert(bad).toString();
      final obstruction = await Directory(
        '${directory.path}/blobs/$hash.pending',
      ).create();
      final writes = {
        for (var i = 0; i < 48; i++) 'key-$i': Uint8List.fromList([i, 4, 5]),
        'blocked': bad,
      };
      await expectLater(
        store.commit(writes),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File('${directory.path}/index.json').readAsBytes(), before);
      expect(await store.keys(), ['original']);
      expect(await store.read('original'), [1]);
      final paths = (await Directory(
        '${directory.path}/blobs',
      ).list().toList()).map((f) => f.path).toSet();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        (await Directory(
          '${directory.path}/blobs',
        ).list().toList()).map((f) => f.path).toSet(),
        paths,
        reason: 'all preparers must finish before the failed commit returns',
      );
      await obstruction.delete();
      await store.commit(writes);
      for (final entry in writes.entries) {
        expect(await store.read(entry.key), entry.value);
      }
    } finally {
      await store.close();
    }
  });

  test('queued batch writes still own invocation bytes', () async {
    final store = await FileKeyValueStore.open(directory);
    try {
      final bytes = Uint8List.fromList([2, 3, 4]);
      final committing = store.commit({
        for (var i = 0; i < 24; i++) 'shared-$i': bytes,
      });
      bytes.fillRange(0, bytes.length, 9);
      await committing;
      for (var i = 0; i < 24; i++) {
        expect(await store.read('shared-$i'), [2, 3, 4]);
      }
    } finally {
      await store.close();
    }
  });
}

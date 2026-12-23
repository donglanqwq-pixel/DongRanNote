import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  late Directory dir;
  setUp(() async {
    final parent = await Directory(
      'build/tool-temp/verification/ipad-inking-20261117/index-tests',
    ).create(recursive: true);
    dir = await parent.createTemp('synthetic-');
  });
  tearDown(() async {
    final expected = await Directory(
      'artifacts/reports/verification/ipad-inking-20261117/index-tests',
    ).resolveSymbolicLinks();
    if (!(await dir.resolveSymbolicLinks()).startsWith(
      '$expected${Platform.pathSeparator}synthetic-',
    )) {
      throw StateError('unsafe cleanup');
    }
    await dir.delete(recursive: true);
  });
  final seed = {
    for (var i = 0; i < 4200; i++) 'k$i': Uint8List.fromList([i % 3]),
  };
  Future<Map> body([String p = 'index.json']) async => jsonDecode(
    jsonDecode(await File('${dir.path}/$p').readAsString())['payload']
        as String,
  ) as Map;
  Future<int> baseFiles() => Directory('${dir.path}/index-bases').list().length;
  test('large map commits bounded deltas, preserves reinsertion order and retires old bases', () async {
    final w = await FileKeyValueStore.open(dir);
    await w.commit(seed);
    final r = await FileKeyValueStore.open(dir);
    try {
      final initial = (await body())['base'];
      expect(initial, isA<String>());
      expect(await baseFiles(), 2);
      await w.commit(
        {
          'extra': Uint8List.fromList([9]),
        },
        deletes: {'k1'},
      );
      await w.commit({
        'k1': Uint8List.fromList([6]),
      });
      expect((await body())['base'], initial);
      expect((await body())['steps'], hasLength(2));
      expect(await File('${dir.path}/index.json').length(), lessThan(1024));
      final reopened = await FileKeyValueStore.open(dir);
      try {
        expect((await reopened.keys()).reversed.take(2), ['k1', 'extra']);
        expect(await reopened.read('k1'), [6]);
      } finally {
        await reopened.close();
      }
      await w.commit({
        for (var i = 0; i < 600; i++) 'k$i': Uint8List.fromList([3]),
      });
      expect((await body())['base'], isNot(initial));
      expect((await body('index.previous.json'))['base'], initial);
      expect(await baseFiles(), 4);
      await w.commit({
        'extra': Uint8List.fromList([7]),
      });
      expect(await baseFiles(), 2);
      await w.compact();
      expect(await r.read('k1'), [1]);
      expect(await r.read('extra'), null);
    } finally {
      await r.close();
      await w.close();
    }
  });
  test('intact mirror recovers current delta, not old content; next save rebuilds base', () async {
    final w = await FileKeyValueStore.open(dir);
    await w.commit(seed);
    await w.commit({
      'hot': Uint8List.fromList([81]),
    });
    await w.close();
    final hash = (await body())['base'];
    final base = File('${dir.path}/index-bases/$hash.primary');
    await base.writeAsString('broken');
    final rescued = await FileKeyValueStore.open(dir);
    try {
      expect(rescued.recoveryWarning, isNotNull);
      expect(rescued.recoveredPreviousIndex, isFalse);
      expect(await rescued.read('hot'), [81]);
      await rescued.commit({
        'new': Uint8List.fromList([82]),
      });
      expect(rescued.recoveryWarning, isNull);
    } finally {
      await rescued.close();
    }
    final primary = File('${dir.path}/index.json');
    await primary.writeAsString('bad');
    final previous = await FileKeyValueStore.open(dir);
    try {
      expect(previous.recoveredPreviousIndex, isTrue);
      expect(await previous.read('hot'), [81]);
      expect(await previous.read('new'), null);
    } finally {
      await previous.close();
    }
  });
  test(
    'full rebase that cannot publish leaves old root usable and retryable',
    () async {
      final w = await FileKeyValueStore.open(dir);
      await w.commit(seed);
      final head = File('${dir.path}/index.json');
      final before = await head.readAsBytes();
      final ob = await Directory('${dir.path}/index.json.pending').create();
      final changes = {
        for (var i = 0; i < 600; i++) 'k$i': Uint8List.fromList([8]),
      };
      try {
        await expectLater(
          w.commit(changes),
          throwsA(isA<FileSystemException>()),
        );
        expect(await head.readAsBytes(), before);
        final opened = await FileKeyValueStore.open(dir);
        try {
          expect(await opened.read('k0'), [0]);
        } finally {
          await opened.close();
        }
        await ob.delete();
        await w.commit(changes);
        expect(await w.read('k0'), [8]);
      } finally {
        await w.close();
      }
    },
  );
  test(
    'large index fences both generations and missing bases cannot publish a new root',
    () async {
      final w = await FileKeyValueStore.open(dir);
      try {
        await w.commit({
          'catalog': Uint8List.fromList([1]),
        });
        await w.commit(seed);
        Future<Map> root(String name) async =>
            jsonDecode(await File('${dir.path}/$name').readAsString()) as Map;
        expect((await root('index.json'))['version'], 3);
        expect((await root('index.previous.json'))['version'], 3);
        final digest = (await body())['base'];
        final primary = File('${dir.path}/index-bases/$digest.primary');
        final previous = File('${dir.path}/index-bases/$digest.previous');
        final good = await primary.readAsBytes();
        final head = File('${dir.path}/index.json'),
            before = await head.readAsBytes();
        await primary.delete();
        await previous.delete();
        await expectLater(
          w.commit({
            'extra': Uint8List.fromList([9]),
          }),
          throwsFormatException,
        );
        expect(await head.readAsBytes(), before);
        expect(await w.read('extra'), isNull);
        await previous.writeAsBytes(good);
        await w.commit({
          'extra': Uint8List.fromList([9]),
        });
        expect(await primary.readAsBytes(), good);
        final cold = await FileKeyValueStore.open(dir);
        try {
          expect(await cold.read('extra'), [9]);
        } finally {
          await cold.close();
        }
      } finally {
        await w.close();
      }
    },
  );
}

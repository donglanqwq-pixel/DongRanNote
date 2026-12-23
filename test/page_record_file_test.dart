import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_record_codec.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

import 'support/page_record_fixture.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory('build').create(recursive: true);
    directory = await directory.createTemp('page-record-');
  });
  tearDown(() async => directory.delete(recursive: true));

  test(
    'compressed previous generation recovers after interrupted index',
    () async {
      final store = await FileKeyValueStore.open(directory);
      await store.commit({
        'page/test/1': envelope(encodeJson({'generation': 1})),
      });
      await store.commit({
        'page/test/1': encodeJson({'generation': 2}),
      });
      await File('${directory.path}/index.json').writeAsString('{partial');
      final recovered = await FileKeyValueStore.open(directory);
      expect(recovered.recoveredPreviousIndex, isTrue);
      expect(
        await decodePageRecordAsync((await recovered.read('page/test/1'))!),
        {'generation': 1},
      );
    },
  );

  test('failed raw write preserves previous compressed generation', () async {
    final store = await FileKeyValueStore.open(directory);
    await store.commit({
      'page/test/1': envelope(encodeJson({'generation': 1})),
    });
    await Directory('${directory.path}/index.json.pending').create();
    await expectLater(
      store.commit({
        'page/test/1': encodeJson({'generation': 2}),
      }),
      throwsA(isA<FileSystemException>()),
    );
    final reopened = await FileKeyValueStore.open(directory);
    expect(await decodePageRecordAsync((await reopened.read('page/test/1'))!), {
      'generation': 1,
    });
  });
  test(
    'two-page interrupted publication preserves one complete generation',
    () async {
      final store = await FileKeyValueStore.open(directory);
      await store.commit({
        'page/n/a': envelope(encodeJson({'page': 'a', 'generation': 1})),
        'page/n/b': envelope(encodeJson({'page': 'b', 'generation': 1})),
      });
      final blocker = await Directory('${directory.path}/index.json.pending')
          .create();
      await expectLater(
        store.commit({
          'page/n/a': encodeJson({'page': 'a', 'generation': 2}),
          'page/n/b': encodeJson({'page': 'b', 'generation': 2}),
        }),
        throwsA(isA<FileSystemException>()),
      );
      final reopened = await FileKeyValueStore.open(directory);
      for (final page in ['a', 'b']) {
        expect(
          (await decodePageRecordAsync(
            (await reopened.read('page/n/$page'))!,
          ))['generation'],
          1,
        );
      }
      await blocker.delete();
      await reopened.commit({
        'page/n/a': encodeJson({'page': 'a', 'generation': 2}),
        'page/n/b': encodeJson({'page': 'b', 'generation': 2}),
      });
      final updated = await FileKeyValueStore.open(directory);
      for (final page in ['a', 'b']) {
        expect(
          (await decodePageRecordAsync(
            (await updated.read('page/n/$page'))!,
          ))['generation'],
          2,
        );
      }
    },
  );

  test('asynchronous reads do not rewrite committed envelope bytes', () async {
    final store = await FileKeyValueStore.open(directory);
    final bytes = envelope(encodeJson({'text': 'abc' * 100000}));
    await store.commit({'page/n/a': bytes});
    final beforeIndex = await File('${directory.path}/index.json')
        .readAsBytes();
    expect(
      (await decodePageRecordAsync((await store.read('page/n/a'))!))['text'],
      'abc' * 100000,
    );
    expect(await store.read('page/n/a'), bytes);
    expect(
      await File('${directory.path}/index.json').readAsBytes(),
      beforeIndex,
    );
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory('build').create(recursive: true);
    directory = await directory.createTemp('atomic-storage-');
  });
  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('interrupted pending files never become committed records', () async {
    final store = await FileKeyValueStore.open(directory);
    await store.commit({
      'note': Uint8List.fromList([1, 2, 3]),
    });
    await File('${directory.path}/index.json.pending')
        .writeAsString('{partial');
    await File('${directory.path}/blobs/unreachable.pending')
        .writeAsString('incomplete');
    final reopened = await FileKeyValueStore.open(directory);
    expect(await reopened.read('note'), orderedEquals([1, 2, 3]));
    expect(await reopened.keys(), ['note']);
  });

  test(
    'damaged index recovers previous complete generation and can save',
    () async {
      final store = await FileKeyValueStore.open(directory);
      await store.commit({
        'note': Uint8List.fromList([1]),
      });
      await store.commit({
        'note': Uint8List.fromList([2]),
      });
      await File('${directory.path}/index.json').writeAsString('{partial');
      final recovered = await FileKeyValueStore.open(directory);
      expect(recovered.recoveredPreviousIndex, isTrue);
      expect(await recovered.read('note'), orderedEquals([1]));
      await recovered.commit({
        'note': Uint8List.fromList([3]),
      });
      final reopened = await FileKeyValueStore.open(directory);
      expect(await reopened.read('note'), orderedEquals([3]));
    },
  );

  test('filesystem failure after staging blobs cannot publish a partial transaction', () async {
    final store = await FileKeyValueStore.open(directory);
    await store.commit({
      'note': Uint8List.fromList([1]),
    });
    // A directory at the temporary index path causes a real filesystem write
    // failure after immutable blobs have been staged but before publication.
    final obstruction = await Directory('${directory.path}/index.json.pending')
        .create();
    await expectLater(
      store.commit({
        'note': Uint8List.fromList([2]),
      }),
      throwsA(isA<FileSystemException>()),
    );
    final reopened = await FileKeyValueStore.open(directory);
    expect(await reopened.read('note'), orderedEquals([1]));
    await obstruction.delete();
    await reopened.commit({
      'note': Uint8List.fromList([3]),
    });
    expect(await reopened.read('note'), orderedEquals([3]));
  });

  test(
    'content hash detects bit rot without silently losing the record',
    () async {
      final store = await FileKeyValueStore.open(directory);
      await store.commit({
        'note': Uint8List.fromList([1, 2, 3]),
      });
      final blob =
          (await Directory('${directory.path}/blobs').list().toList()).single
              as File;
      await blob.writeAsBytes([7, 8, 9]);
      await expectLater(store.read('note'), throwsFormatException);
      // Restoring known-good bytes must repair the existing hash-named file,
      // not mistake its mere existence for verified content.
      await store.commit({
        'note': Uint8List.fromList([1, 2, 3]),
      });
      expect(await store.read('note'), orderedEquals([1, 2, 3]));
    },
  );

  test('garbage collection retains both committed generations', () async {
    final store = await FileKeyValueStore.open(directory);
    await store.commit({
      'note': Uint8List.fromList([1]),
    });
    await store.commit({
      'note': Uint8List.fromList([2]),
    });
    await File('${directory.path}/blobs/orphan').writeAsString('unused');
    expect(await store.compact(), 1);
    expect(await Directory('${directory.path}/blobs').list().length, 2);
  });
}

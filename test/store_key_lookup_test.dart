import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  test('IndexedDB lookup counts keys without loading stored values', () async {
    final factory = newIdbFactoryMemory();
    final db = await factory.open(
      'lookup',
      version: 1,
      onUpgradeNeeded: (event) => event.database.createObjectStore('records'),
    );
    final transaction = db.transaction('records', idbModeReadWrite);
    // Membership must not try to decode the value as record bytes.
    await transaction
        .objectStore('records')
        .put('not bytes', 'recovery/backup');
    await transaction.completed;
    final store = IndexedDbKeyValueStore(db);
    expect(await store.containsKey('recovery/backup'), isTrue);
    expect(await store.containsKey('missing'), isFalse);
    await store.commit({}, deletes: {'recovery/backup'});
    expect(await store.containsKey('recovery/backup'), isFalse);
    await store.close();
  });

  test(
    'file lookup uses pinned index and never reads the stored blob',
    () async {
      final parent = await Directory('build/tool-temp/verification/store-key-lookup')
          .create(recursive: true);
      final directory = await parent.createTemp('synthetic-');
      final workspace = await Directory.current.resolveSymbolicLinks();
      final resolved = await directory.resolveSymbolicLinks();
      if (!resolved.startsWith(
        '$workspace${Platform.pathSeparator}build${Platform.pathSeparator}',
      )) {
        throw StateError('Synthetic test directory outside workspace build');
      }
      try {
        final store = await FileKeyValueStore.open(directory);
        await store.commit({
          'recovery/backup': Uint8List.fromList([1, 2, 3]),
        });
        final pinned = await FileKeyValueStore.open(directory);
        await store.commit({}, deletes: {'recovery/backup'});
        for (final blob in await Directory(
          '${directory.path}/blobs',
        ).list().toList()) {
          await blob.delete();
        }
        expect(await pinned.containsKey('recovery/backup'), isTrue);
        expect(await store.containsKey('recovery/backup'), isFalse);
        expect(await pinned.containsKey('missing'), isFalse);
        await pinned.close();
        await store.close();
        await expectLater(store.containsKey('missing'), throwsStateError);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/opt_in_indexeddb_snapshot_store.dart';
import 'package:lightweight_notes/data/store_contract.dart';
import 'package:lightweight_notes/data/library_repository.dart'
    show LibraryRepository;

Uint8List bytes(int value) => Uint8List.fromList([value]);
Future<Database> openDb(IdbFactory factory) => factory.open(
  'snapshot-tests',
  version: 1,
  onUpgradeNeeded: (event) => event.database.createObjectStore('records'),
);

void main() {
  test('plain legacy repository explicitly rejects snapshot catalog without writes', () async {
    final factory = newIdbFactoryMemory();
    final writer = await OptInIndexedDbSnapshotStore.open(
      await openDb(factory),
    );
    await writer.commit({'page/a': bytes(1)});
    final raw = IndexedDbKeyValueStore(await openDb(factory));
    final beforeKeys = (await raw.keys())..sort();
    final before = <String, Uint8List>{};
    for (final key in beforeKeys) {
      before[key] = (await raw.read(key))!;
    }
    final root = jsonDecode(utf8.decode(before['catalog']!)) as Map;
    expect(root['version'], 1002);
    await expectLater(
      LibraryRepository.open(
        store: IndexedDbKeyValueStore(await openDb(factory)),
      ),
      throwsFormatException,
    );
    final reopenedRaw = IndexedDbKeyValueStore(await openDb(factory));
    expect((await reopenedRaw.keys())..sort(), beforeKeys);
    for (final key in beforeKeys) {
      expect(await reopenedRaw.read(key), before[key]);
    }
  });

  test('old readers see both old pages after writer advances; logical catalog stays mapped', () async {
    final factory = newIdbFactoryMemory();
    final a = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
    await a.commit({
      'page/a': bytes(1),
      'page/b': bytes(1),
      'catalog': bytes(7),
    });
    final b = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
    await a.commit(
      {'page/a': bytes(2), 'page/b': bytes(2)},
      deletes: {'catalog'},
    );
    expect(await b.read('page/a'), bytes(1));
    expect(await b.read('page/b'), bytes(1));
    expect(await b.read('catalog'), bytes(7));
    expect(await a.read('catalog'), isNull);
    expect(await a.read('page/b'), bytes(2));
    await expectLater(
      b.commit({'page/c': bytes(3)}),
      throwsA(isA<StoreConflictException>()),
    );
    expect(await b.read('page/a'), bytes(1));
  });

  test('two empty initializers race with CAS rather than overwrite', () async {
    final factory = newIdbFactoryMemory();
    final a = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
    final b = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
    await a.commit({'a': bytes(1)});
    await expectLater(
      b.commit({'b': bytes(2)}),
      throwsA(isA<StoreConflictException>()),
    );
    final reopened = await OptInIndexedDbSnapshotStore.open(
      await openDb(factory),
    );
    expect(await reopened.keys(), ['a']);
  });

  test(
    'simultaneous initial commits publish exactly one complete generation',
    () async {
      final factory = newIdbFactoryMemory();
      final a = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
      final b = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
      Future<bool> attempt(
        OptInIndexedDbSnapshotStore writer,
        int value,
      ) async {
        try {
          await writer.commit({'a': bytes(value), 'b': bytes(value)});
          return true;
        } on StoreConflictException {
          return false;
        }
      }

      final outcomes = await Future.wait([attempt(a, 1), attempt(b, 2)]);
      expect(outcomes.where((v) => v).length, 1);
      final fresh = await OptInIndexedDbSnapshotStore.open(
        await openDb(factory),
      );
      expect(await fresh.read('a'), await fresh.read('b'));
    },
  );

  test(
    'missing or tampered archived root rejects rescue and normal open',
    () async {
      final factory = newIdbFactoryMemory();
      final writer = await OptInIndexedDbSnapshotStore.open(
        await openDb(factory),
      );
      await writer.commit({'a': bytes(1)});
      final id = writer.snapshotId!;
      final raw = IndexedDbKeyValueStore(await openDb(factory));
      await raw.commit({'__snapshot_v1/root/$id': bytes(9)});
      await expectLater(
        OptInIndexedDbSnapshotStore.openReadOnlySnapshot(
          await openDb(factory),
          id,
        ),
        throwsFormatException,
      );
      await expectLater(
        OptInIndexedDbSnapshotStore.open(await openDb(factory)),
        throwsFormatException,
      );
    },
  );

  test('historical rescue is immutable and cannot replace live root', () async {
    final factory = newIdbFactoryMemory();
    final writer = await OptInIndexedDbSnapshotStore.open(
      await openDb(factory),
    );
    await writer.commit({'a': bytes(1)});
    final oldId = writer.snapshotId!;
    await writer.commit({'a': bytes(2)});
    final rescue = await OptInIndexedDbSnapshotStore.openReadOnlySnapshot(
      await openDb(factory),
      oldId,
    );
    expect(await rescue.read('a'), bytes(1));
    await expectLater(rescue.commit({'a': bytes(9)}), throwsStateError);
    final fresh = await OptInIndexedDbSnapshotStore.open(await openDb(factory));
    expect(await fresh.read('a'), bytes(2));
  });

  test('nonempty raw database is rejected unchanged', () async {
    for (final withCatalog in [false, true]) {
      final factory = newIdbFactoryMemory();
      final raw = IndexedDbKeyValueStore(await openDb(factory));
      await raw.commit({withCatalog ? 'catalog' : 'page/raw': bytes(9)});
      final keys = await raw.keys();
      await expectLater(
        OptInIndexedDbSnapshotStore.open(await openDb(factory)),
        throwsFormatException,
      );
      expect(await raw.keys(), keys);
      expect(await raw.read(keys.single), bytes(9));
    }
  });

  test(
    'snapshot root payload tampering and unknown version rejected',
    () async {
      for (final unknownVersion in [false, true]) {
        final factory = newIdbFactoryMemory();
        final writer = await OptInIndexedDbSnapshotStore.open(
          await openDb(factory),
        );
        await writer.commit({'a': bytes(1), 'b': bytes(2)});
        final raw = IndexedDbKeyValueStore(await openDb(factory));
        final root = jsonDecode(
          utf8.decode((await raw.read('catalog'))!),
        ) as Map<String, dynamic>;
        if (unknownVersion) {
          root['version'] = 99;
        } else {
          final payload = jsonDecode(root['payload'] as String) as Map;
          (payload['index'] as Map).remove('a');
          root['payload'] = jsonEncode(payload);
        }
        await raw.commit({
          'catalog': Uint8List.fromList(utf8.encode(jsonEncode(root))),
        });
        await expectLater(
          OptInIndexedDbSnapshotStore.open(await openDb(factory)),
          throwsFormatException,
        );
      }
    },
  );

  test('corrupted immutable blob is detected on old snapshot read', () async {
    final factory = newIdbFactoryMemory();
    final writer = await OptInIndexedDbSnapshotStore.open(
      await openDb(factory),
    );
    await writer.commit({'a': bytes(1)});
    final raw = IndexedDbKeyValueStore(await openDb(factory));
    final hash = sha256.convert(bytes(1)).toString();
    await raw.commit({'__snapshot_v1/blob/$hash': bytes(9)});
    await expectLater(writer.read('a'), throwsFormatException);
  });

  test('serialized reads follow own commits and input bytes are copied before await', () async {
    final factory = newIdbFactoryMemory();
    final writer = await OptInIndexedDbSnapshotStore.open(
      await openDb(factory),
    );
    final value = bytes(1);
    final save = writer.commit({'a': value});
    value[0] = 9;
    final read = writer.read('a');
    await save;
    expect(await read, bytes(1));
    await writer.close();
    expect(() => writer.read('a'), throwsStateError);
  });

  test(
    'real memory backend transaction abort publishes no partial blobs or root',
    () async {
      final factory = newIdbFactoryMemory();
      final db = FailingDatabase(await openDb(factory));
      final writer = await OptInIndexedDbSnapshotStore.open(db);
      await writer.commit({'a': bytes(1), 'b': bytes(1)});
      final raw = IndexedDbKeyValueStore(await openDb(factory));
      final beforeKeys = (await raw.keys())..sort();
      final beforeRoot = await raw.read('catalog');
      db.failSecondPut = true;
      await expectLater(
        writer.commit({'a': bytes(2), 'b': bytes(3)}),
        throwsStateError,
      );
      expect((await raw.keys())..sort(), beforeKeys);
      expect(await raw.read('catalog'), beforeRoot);
      expect(await writer.read('a'), bytes(1));
      db.failSecondPut = false;
      await writer.commit({'a': bytes(2), 'b': bytes(3)});
      final reopened = await OptInIndexedDbSnapshotStore.open(
        await openDb(factory),
      );
      expect(await reopened.read('a'), bytes(2));
      expect(await reopened.read('b'), bytes(3));
    },
  );
}

class FailingDatabase implements Database {
  FailingDatabase(this.inner);
  final Database inner;
  bool failSecondPut = false;
  @override
  Transaction transaction(Object names, String mode) =>
      FailingTransaction(inner.transaction(names, mode), failSecondPut);
  @override
  void close() => inner.close();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unused database API');
}

class FailingTransaction implements Transaction {
  FailingTransaction(this.inner, this.fail);
  final Transaction inner;
  final bool fail;
  int puts = 0;
  @override
  Future<Database> get completed => inner.completed;
  @override
  ObjectStore objectStore(String name) =>
      FailingObjectStore(inner.objectStore(name), this);
  @override
  void abort() => inner.abort();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unused transaction API');
}

class FailingObjectStore implements ObjectStore {
  FailingObjectStore(this.inner, this.owner);
  final ObjectStore inner;
  final FailingTransaction owner;
  @override
  Future<Object?> getObject(Object key) => inner.getObject(key);
  @override
  Future<List<Object>> getAllKeys([Object? query, int? count]) =>
      inner.getAllKeys(query, count);
  @override
  Future<Object> put(Object value, [Object? key]) {
    if (++owner.puts == 2 && owner.fail) {
      throw StateError('Injected second enqueue failure');
    }
    return inner.put(value, key);
  }

  @override
  Future<void> delete(Object key) => inner.delete(key);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unused object-store API');
}

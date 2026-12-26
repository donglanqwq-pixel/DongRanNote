import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_shim.dart';
import 'package:lightweight_notes/data/derived_cache_indexed_db.dart';

class _Factory implements IdbFactory {
  _Factory(this.delegate);
  final IdbFactory delegate;
  int metadataGets = 0, metadataScans = 0;
  bool failValuePut = false;

  @override
  Future<Database> open(
    String name, {
    int? version,
    OnUpgradeNeededFunction? onUpgradeNeeded,
    OnBlockedFunction? onBlocked,
  }) async => _Database(
    await delegate.open(
      name,
      version: version,
      onUpgradeNeeded: onUpgradeNeeded,
      onBlocked: onBlocked,
    ),
    this,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Database implements Database {
  _Database(this.delegate, this.counter);
  final Database delegate;
  final _Factory counter;
  @override
  Transaction transaction(Object names, String mode) =>
      _Transaction(delegate.transaction(names, mode), counter);
  @override
  void close() => delegate.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Transaction implements Transaction {
  _Transaction(this.delegate, this.counter);
  final Transaction delegate;
  final _Factory counter;
  @override
  Future<Database> get completed => delegate.completed;
  @override
  void abort() => delegate.abort();
  @override
  ObjectStore objectStore(String name) =>
      _Records(delegate.objectStore(name), counter, name == 'metadata');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Records implements ObjectStore {
  _Records(this.delegate, this.counter, this.metadata);
  final ObjectStore delegate;
  final _Factory counter;
  final bool metadata;
  @override
  Future<Object?> getObject(Object key) {
    if (metadata) counter.metadataGets++;
    return delegate.getObject(key);
  }

  @override
  Future<List<Object>> getAll([Object? query, int? count]) {
    if (metadata) counter.metadataScans++;
    return delegate.getAll(query, count);
  }

  @override
  Future<List<Object>> getAllKeys([Object? query, int? count]) {
    if (metadata) counter.metadataScans++;
    return delegate.getAllKeys(query, count);
  }

  @override
  Future<Object> put(Object value, [Object? key]) {
    if (!metadata && counter.failValuePut) {
      throw StateError('simulated cache write failure');
    }
    return delegate.put(value, key);
  }

  @override
  Future<void> delete(Object key) => delegate.delete(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'cache replacement scans metadata in two requests, not one per entry',
    () async {
      final factory = _Factory(newIdbFactoryMemory());
      final cache = IndexedDbDerivedCache(factory, 'metadata-work');
      try {
        for (var i = 0; i < 80; i++) {
          await cache.put('page/$i', 'v', Uint8List.fromList([i]));
        }
        factory.metadataGets = factory.metadataScans = 0;
        await cache.put('page/40', 'next', Uint8List.fromList([99]));
        expect(factory.metadataGets, 0);
        expect(factory.metadataScans, 2);
        for (var i = 0; i < 80; i++) {
          expect(await cache.get('page/$i', i == 40 ? 'next' : 'v'), [
            i == 40 ? 99 : i,
          ]);
        }
      } finally {
        await cache.close();
      }
    },
  );
  test(
    'failed replacement rolls back cleanup and retains the previous cache',
    () async {
      final factory = _Factory(newIdbFactoryMemory());
      final cache = IndexedDbDerivedCache(factory, 'metadata-rollback');
      try {
        await cache.put('page/current', 'old', Uint8List.fromList([7]));
        await cache.put('page/other', 'v', Uint8List.fromList([8]));
        factory.failValuePut = true;
        await cache.put('page/current', 'new', Uint8List.fromList([9]));
        expect(await cache.get('page/current', 'old'), [7]);
        expect(await cache.get('page/current', 'new'), isNull);
        expect(await cache.get('page/other', 'v'), [8]);
        factory.failValuePut = false;
        await cache.put('page/current', 'new', Uint8List.fromList([9]));
        expect(await cache.get('page/current', 'new'), [9]);
      } finally {
        await cache.close();
      }
    },
  );
}

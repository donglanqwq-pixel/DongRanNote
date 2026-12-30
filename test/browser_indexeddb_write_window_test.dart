@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/idb_transaction_done_web.dart';

class _Db implements Database {
  _Db(this.db);
  final Database db;
  bool fault = false;
  @override
  Transaction transaction(Object s, String m) =>
      _Tx(db.transaction(s, m), fault);
  @override
  void close() => db.close();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Tx implements Transaction {
  _Tx(this.tx, this.fault);
  final Transaction tx;
  final bool fault;
  @override
  Future<Database> get completed async {
    // The fault wrapper hides the native type from the adapter. Observe the
    // real abort, not the earlier bubbling error of every outstanding request.
    await idbTransactionDone(tx);
    return tx.database;
  }
  @override
  ObjectStore objectStore(String n) => _Store(tx.objectStore(n), fault);
  @override
  void abort() => tx.abort();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Store implements ObjectStore {
  _Store(this.s, this.fault);
  final ObjectStore s;
  final bool fault;
  @override
  Future<Object> put(Object value, [Object? key]) {
    if (fault && key == 'late') throw StateError('late enqueue');
    return s.put(value, key);
  }

  @override
  Future<Object?> getObject(Object k) => s.getObject(k);
  @override
  Future<void> delete(Object k) => s.delete(k);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test(
    'a failed request aborts the full batch without a second browser error',
    () async {
      final id = 'request-abort-${DateTime.now().microsecondsSinceEpoch}';
      final db = await idbFactoryBrowser.open(
        id,
        version: 1,
        onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
      );
      try {
        final tx = db.transaction('records', idbModeReadWrite);
        final aborted = expectLater(
          idbTransactionDone(tx),
          throwsA(isA<DatabaseError>()),
        );
        final store = tx.objectStore('records');
        await store.add('one', 'same-key');
        await expectLater(
          store.add('two', 'same-key'),
          throwsA(isA<DatabaseError>()),
        );
        await aborted;
        final read = db.transaction('records', idbModeReadOnly);
        final done = idbTransactionDone(read);
        expect(await read.objectStore('records').getObject('same-key'), isNull);
        await done;
      } finally {
        db.close();
        await idbFactoryBrowser.deleteDatabase(id);
      }
    },
  );

  test('later write window can abort earlier puts and deletes in one real transaction', () async {
    final id = 'write-window-${DateTime.now().microsecondsSinceEpoch}';
    final db = _Db(
      await idbFactoryBrowser.open(
        id,
        version: 1,
        onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
      ),
    );
    final s = IndexedDbKeyValueStore(db);
    try {
      final seed = {
        for (var i = 0; i < 260; i++) 'old$i': Uint8List.fromList([9]),
        'catalog': Uint8List.fromList([1]),
      };
      await s.commit(seed);
      await s.read('catalog');
      final src = Uint8List.fromList([7]);
      final next = {
        'catalog': Uint8List.fromList([2]),
        for (var i = 0; i < 300; i++) 'new$i': src,
        'late': src,
      };
      db.fault = true;
      await expectLater(
        s.commit(next, deletes: {for (var i = 0; i < 260; i++) 'old$i'}),
        throwsStateError,
      );
      expect(await s.read('old0'), [9]);
      expect(await s.read('new0'), isNull);
      expect(await s.read('catalog'), [1]);
      db.fault = false;
      final pending = s.commit(next, deletes: {'old0'});
      src[0] = 3;
      await pending;
      expect(await s.read('late'), [7]);
      expect(await s.read('old0'), isNull);
    } finally {
      await s.close();
      await idbFactoryBrowser.deleteDatabase(id);
    }
  });
}

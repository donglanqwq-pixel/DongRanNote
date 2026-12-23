import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class _CountedDatabase implements Database {
  _CountedDatabase(this.inner);
  final Database inner;
  int transactions = 0;
  @override
  Transaction transaction(Object names, String mode) {
    transactions++;
    return inner.transaction(names, mode);
  }

  @override
  void close() => inner.close();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('$invocation');
}

class _ObservedIndexedDb extends IndexedDbKeyValueStore {
  _ObservedIndexedDb(super.database);
  final groups = <List<String>>[];
  final reads = <String>[];
  bool failRead = false;
  bool failCommit = false;
  Map<String, Uint8List> written = {};
  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) {
    groups.add(keys.toList());
    if (failRead) throw StateError('batch read failed');
    return super.readMany(keys);
  }

  @override
  Future<Uint8List?> read(String key) {
    reads.add(key);
    return super.read(key);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    written = Map.of(writes);
    if (failCommit) throw StateError('commit failed');
    return super.commit(writes, deletes: deletes);
  }
}

NotePage _page({String label = '', String objectPrefix = 'o'}) => NotePage(
  id: 'p',
  label: label,
  objects: List.generate(
    160,
    (j) => NoteObject(
      id: '$objectPrefix$j',
      type: ObjectType.ink,
      points: List.generate(
        8,
        (i) => InkPoint(
          j * 10.0 + i,
          j * 20.0 + i,
          time: j + i.toDouble(),
          pressure: .5,
        ),
      ),
    ),
  ),
);

enum _ReadFault { request, enqueue, abortAfterSuccess }

class _ReadFaultDatabase implements Database {
  _ReadFaultDatabase(this.fault);
  final _ReadFault fault;
  late _ReadFaultTransaction last;
  @override
  Transaction transaction(Object names, String mode) =>
      last = _ReadFaultTransaction(this);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('$invocation');
}

class _ReadFaultTransaction implements Transaction {
  _ReadFaultTransaction(this.database);
  @override
  final _ReadFaultDatabase database;
  final done = Completer<Database>();
  bool aborted = false;
  int requests = 0;
  @override
  Future<Database> get completed => done.future;
  @override
  ObjectStore objectStore(String name) => _ReadFaultStore(this);
  @override
  void abort() {
    aborted = true;
    if (!done.isCompleted) done.completeError(StateError('batch abort'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('$invocation');
}

class _ReadFaultStore implements ObjectStore {
  _ReadFaultStore(this.transaction);
  final _ReadFaultTransaction transaction;
  @override
  Future<Object?> getObject(Object key) {
    final index = ++transaction.requests;
    final fault = transaction.database.fault;
    if (fault == _ReadFault.enqueue && index == 2) {
      throw StateError('batch enqueue');
    }
    final result = Completer<Object?>();
    scheduleMicrotask(() {
      if (fault == _ReadFault.request || transaction.aborted) {
        result.completeError(StateError('batch request'));
      } else {
        result.complete(Uint8List.fromList([1]));
      }
      transaction.abort();
    });
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('$invocation');
}

void runBatchReadCases(IdbFactory factory) {
  for (final fault in _ReadFault.values) {
    test(
      'batch ${fault.name} failure aborts without unhandled requests',
      () async {
        final database = _ReadFaultDatabase(fault);
        final store = IndexedDbKeyValueStore(database);
        await expectLater(store.readMany(['a', 'b']), throwsStateError);
        expect(database.last.aborted, isTrue);
        await Future<void>.delayed(Duration.zero);
      },
    );
  }
  var serial = 0;
  Future<Database> open(String name) => factory.open(
    name,
    version: 1,
    onUpgradeNeeded: (e) => e.database.createObjectStore('records'),
  );
  Future<void> withDatabase(
    Future<void> Function(Database database) run,
  ) async {
    final name =
        'batch-regression-${DateTime.now().microsecondsSinceEpoch}-${serial++}';
    final db = await open(name);
    try {
      await run(db);
    } finally {
      db.close();
      await factory.deleteDatabase(name);
    }
  }

  test(
    'keyed batch uses one transaction, includes missing keys and owns bytes',
    () => withDatabase((db) async {
      final counted = _CountedDatabase(db);
      final store = IndexedDbKeyValueStore(counted);
      await store.commit({
        'a': Uint8List.fromList([1, 2]),
        'b': Uint8List.fromList([3]),
      });
      final before = counted.transactions;
      final values = await store.readMany(['a', 'missing', 'b', 'a']);
      expect(counted.transactions, before + 1);
      expect(values.keys.toSet(), {'a', 'b', 'missing'});
      expect(values['missing'], isNull);
      expect(values['a'], [1, 2]);
      values['a']![0] = 99;
      expect(await store.read('a'), [1, 2]);
      final emptyBefore = counted.transactions;
      expect(await store.readMany([]), isEmpty);
      expect(counted.transactions, emptyBefore);
    }),
  );

  test(
    'noncatalog batch does not refresh CAS; explicit catalog batch does',
    () => withDatabase((db) async {
      final first = IndexedDbKeyValueStore(db);
      final stale = IndexedDbKeyValueStore(db);
      await first.commit({
        'catalog': Uint8List.fromList([1]),
        'page': Uint8List.fromList([10]),
      });
      await stale.read('catalog');
      await first.commit({
        'catalog': Uint8List.fromList([2]),
        'page': Uint8List.fromList([11]),
      });
      await stale.readMany(['page']);
      await expectLater(
        stale.commit({
          'catalog': Uint8List.fromList([3]),
        }),
        throwsA(isA<StoreConflictException>()),
      );
      await stale.readMany(['catalog', 'page']);
      await stale.commit({
        'catalog': Uint8List.fromList([3]),
      });
      expect(await first.read('catalog'), [3]);
    }),
  );

  test(
    'invalid batch bytes fail without publishing a new catalog observation',
    () => withDatabase((db) async {
      final first = IndexedDbKeyValueStore(db);
      final stale = IndexedDbKeyValueStore(db);
      await first.commit({
        'catalog': Uint8List.fromList([1]),
      });
      await stale.read('catalog');
      await first.commit({
        'catalog': Uint8List.fromList([2]),
      });
      final tx = db.transaction('records', idbModeReadWrite);
      final completed = tx.completed;
      await tx.objectStore('records').put('invalid bytes', 'bad');
      await completed;
      await expectLater(
        stale.readMany(['catalog', 'bad']),
        throwsFormatException,
      );
      await expectLater(
        stale.commit({
          'catalog': Uint8List.fromList([3]),
        }),
        throwsA(isA<StoreConflictException>()),
      );
    }),
  );

  test(
    'page candidates batch only known records in bounded groups, and repair exact bytes',
    () => withDatabase((db) async {
      final raw = _ObservedIndexedDb(db);
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.open(store: store);
      final note = Notebook(id: 'n', title: 'batch', pages: [_page()]);
      await repo.saveNotebook(note);
      expect(
        raw.groups,
        isEmpty,
        reason: 'new blocks have no read transactions',
      );
      final original = const PageBlockCodec().encode(note.pages.single);
      final damaged = original.records.keys.firstWhere(
        (k) => k.contains('/points/'),
      );
      final missing = original.records.keys.firstWhere(
        (k) => k != damaged && k.contains('/points/'),
      );
      await raw.commit(
        {damaged: Uint8List(original.records[damaged]!.length)},
        deletes: {missing},
      );
      raw.reads.clear();
      raw.groups.clear();
      // New object IDs encode the same point columns as explicit candidates.
      final next = note.copyWith(
        pages: [_page(label: 'changed', objectPrefix: 'new')],
      );
      await repo.saveNotebook(next);
      expect(raw.groups.length, greaterThan(1));
      expect(raw.groups.every((g) => g.isNotEmpty && g.length <= 128), isTrue);
      final batched = raw.groups.expand((g) => g).toList();
      expect(batched.toSet().length, batched.length);
      expect(
        batched.toSet(),
        original.records.keys.where((k) => k.contains('/points/')).toSet(),
      );
      expect(
        raw.reads.where((k) => k.startsWith(PageBlockCodec.prefix)),
        isEmpty,
      );
      expect(raw.written[damaged], original.records[damaged]);
      expect(raw.written[missing], original.records[missing]);
      expect((await repo.checkIntegrity()).isValid, isTrue);
      final backup = await repo.exportBackup();
      raw.groups.clear();
      await repo.restoreBackup(backup, replace: true);
      expect(
        raw.groups,
        isEmpty,
        reason: 'verified replacement bypasses damaged reads',
      );
      expect((await repo.checkIntegrity()).isValid, isTrue);
    }),
  );

  test(
    'cold IndexedDB page and snapshot reads use bounded transactions without writes',
    () => withDatabase((db) async {
      final counted = _CountedDatabase(db);
      final raw = _ObservedIndexedDb(counted);
      final initial = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy.standard,
      );
      final repo = await LibraryRepository.open(store: initial);
      final page = _page();
      await repo.saveNotebook(Notebook(id: 'n', title: 'cold', pages: [page]));
      final snapshot = (await repo.noteSnapshots('n')).single;
      final cold = await PageBlockStore.open(raw);
      final written = raw.written;
      raw.groups.clear();
      raw.reads.clear();
      var before = counted.transactions;
      expect((await cold.readPage('page/n/p'))!.toJson(), page.toJson());
      expect(
        raw.groups.where((g) => g.first.contains('/object/')),
        hasLength(5),
      );
      expect(raw.groups.every((g) => g.length <= 128), isTrue);
      expect(counted.transactions - before, raw.groups.length + 1);
      expect(raw.reads, hasLength(1));
      expect(raw.reads.single, contains('/page/'));
      raw.groups.clear();
      raw.reads.clear();
      before = counted.transactions;
      final saved = await cold.readNoteSnapshot('n', snapshot.id);
      expect(saved.notebook.pages.single.toJson(), page.toJson());
      expect(counted.transactions - before, raw.groups.length + 2);
      expect(raw.reads, hasLength(2));
      expect(raw.written, same(written));

      // Integrity must read durable bytes, not the now-populated page cache.
      final damaged = raw.groups
          .expand((g) => g)
          .firstWhere((key) => key.contains('/points/'));
      await raw.commit({damaged: Uint8List(8)});
      await expectLater(cold.read('page/n/p'), throwsFormatException);
    }),
  );

  test(
    'batch read and commit failures preserve root and cache; retry revalidates',
    () => withDatabase((db) async {
      final raw = _ObservedIndexedDb(db);
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.open(store: store);
      final note = Notebook(id: 'n', title: 'batch', pages: [_page()]);
      await repo.saveNotebook(note);
      final catalog = await raw.read('catalog');
      final keys = (await raw.keys()).toSet();
      final next = note.copyWith(pages: [_page(label: 'changed')]);
      raw.failRead = true;
      await expectLater(repo.saveNotebook(next), throwsStateError);
      expect(await raw.read('catalog'), catalog);
      expect((await raw.keys()).toSet(), keys);
      expect(await store.readPage('page/n/p'), same(note.pages.single));
      raw.failRead = false;
      raw.failCommit = true;
      await expectLater(repo.saveNotebook(next), throwsStateError);
      expect(await raw.read('catalog'), catalog);
      expect((await raw.keys()).toSet(), keys);
      expect(await store.readPage('page/n/p'), same(note.pages.single));
      raw.failCommit = false;
      raw.groups.clear();
      await repo.saveNotebook(next);
      expect(raw.groups, isNotEmpty);
      expect(await store.readPage('page/n/p'), same(next.pages.single));
      expect((await repo.checkIntegrity()).isValid, isTrue);
    }),
  );
}

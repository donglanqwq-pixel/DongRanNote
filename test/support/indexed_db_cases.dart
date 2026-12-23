import 'dart:async';
import 'dart:typed_data';

import 'package:idb_shim/idb_client_memory.dart';
import 'package:lightweight_notes/data/indexed_db_key_value_store.dart';
import 'package:lightweight_notes/data/store_contract.dart';

class IndexedDbRegressionCase {
  const IndexedDbRegressionCase(this.name, this.run);
  final String name;
  final Future<void> Function() run;
}

void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<Object> _failure(Future<Object?> operation) async {
  try {
    await operation;
  } catch (error) {
    return error;
  }
  throw StateError('Operation unexpectedly succeeded');
}

Future<Database> _open(IdbFactory factory) => factory.open(
  'notes',
  version: 1,
  onUpgradeNeeded: (event) => event.database.createObjectStore('records'),
);

Future<void> _withoutUncaughtErrors(Future<void> Function() action) async {
  final uncaught = <Object>[];
  final done = Completer<void>();
  Object? actionError;
  StackTrace? actionStack;
  runZonedGuarded(() async {
    try {
      await action();
    } catch (error, stack) {
      actionError = error;
      actionStack = stack;
    }
    await Future<void>.delayed(Duration.zero);
    done.complete();
  }, (error, _) => uncaught.add(error));
  await done.future.timeout(const Duration(seconds: 5));
  _check(uncaught.isEmpty, 'Uncaught asynchronous errors: $uncaught');
  if (actionError != null) {
    Error.throwWithStackTrace(actionError!, actionStack!);
  }
}

final indexedDbRegressionCases = <IndexedDbRegressionCase>[
  IndexedDbRegressionCase(
    'write/delete batch is atomic and readable',
    () async {
      final store = IndexedDbKeyValueStore(await _open(newIdbFactoryMemory()));
      await store.read('catalog');
      await store.commit({
        'catalog': Uint8List.fromList([1]),
        'page/a': Uint8List.fromList([11]),
        'asset/old': Uint8List.fromList([21]),
      });
      await store.commit(
        {
          'catalog': Uint8List.fromList([2]),
          'page/a': Uint8List.fromList([12]),
        },
        deletes: {'asset/old'},
      );
      _check(
        (await store.read('page/a'))!.single == 12,
        'Page did not advance',
      );
      _check(await store.read('asset/old') == null, 'Deleted asset remains');
      _check((await store.keys()).length == 2, 'Unexpected record count');
      await store.close();
    },
  ),
  IndexedDbRegressionCase(
    'stale tab cannot overwrite a new notebook catalog',
    () async {
      final factory = newIdbFactoryMemory();
      final first = IndexedDbKeyValueStore(await _open(factory));
      final second = IndexedDbKeyValueStore(await _open(factory));
      await first.read('catalog');
      await second.read('catalog');
      await first.commit({
        'catalog': Uint8List.fromList([1]),
        'page/a': Uint8List.fromList([10]),
      });
      final error = await _failure(
        second.commit({
          'catalog': Uint8List.fromList([1]),
          'page/b': Uint8List.fromList([20]),
        }),
      );
      _check(
        error is StoreConflictException,
        'Conflict was not explicit: $error',
      );
      _check(
        await first.read('page/b') == null,
        'Conflict leaked partial writes',
      );
      _check((await first.read('page/a'))!.single == 10, 'First tab data lost');
      await first.close();
      await second.close();
    },
  ),
  IndexedDbRegressionCase(
    'stale existing-page edit rejects and fresh reload may retry',
    () async {
      final factory = newIdbFactoryMemory();
      final first = IndexedDbKeyValueStore(await _open(factory));
      await first.read('catalog');
      await first.commit({
        'catalog': Uint8List.fromList([1]),
        'page': Uint8List.fromList([10]),
      });
      final second = IndexedDbKeyValueStore(await _open(factory));
      await second.read('catalog');
      await first.commit({
        'catalog': Uint8List.fromList([2]),
        'page': Uint8List.fromList([11]),
      });
      final error = await _failure(
        second.commit({
          'catalog': Uint8List.fromList([2]),
          'page': Uint8List.fromList([12]),
        }),
      );
      _check(error is StoreConflictException, 'Stale page was accepted');
      _check(
        (await first.read('page'))!.single == 11,
        'Successful page was overwritten',
      );
      await second.read('catalog');
      await second.commit({
        'catalog': Uint8List.fromList([3]),
        'page': Uint8List.fromList([13]),
      });
      _check(
        (await second.read('page'))!.single == 13,
        'Reloaded transaction could not commit',
      );
      await first.close();
      await second.close();
    },
  ),
  IndexedDbRegressionCase(
    'large typed bytes roundtrip without read aliasing',
    () async {
      final store = IndexedDbKeyValueStore(await _open(newIdbFactoryMemory()));
      final bytes = Uint8List(4 * 1024 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i % 251;
      }
      await store.commit({'large': bytes});
      final read = (await store.read('large'))!;
      _check(read.length == bytes.length, 'Large record truncated');
      for (var i = 0; i < read.length; i += 997) {
        _check(read[i] == i % 251, 'Byte mismatch at $i');
      }
      read[0] = 255;
      _check(
        (await store.read('large'))![0] == 0,
        'Read buffer aliases durable data',
      );
      await store.close();
    },
  ),
  IndexedDbRegressionCase(
    'request failure and abort are reported once without uncaught errors',
    () async {
      await _withoutUncaughtErrors(() async {
        final database = _FaultDatabase(_Fault.requestFailure);
        final store = IndexedDbKeyValueStore(database);
        final error = await _failure(store.commit({'page': Uint8List(1)}));
        _check(
          error.toString().contains('quota'),
          'Original request error lost: $error',
        );
        _check(database.last.aborted, 'Failed transaction was not aborted');
      });
    },
  ),
  IndexedDbRegressionCase(
    'synchronous enqueue failure aborts preceding writes',
    () async {
      await _withoutUncaughtErrors(() async {
        final database = _FaultDatabase(_Fault.synchronousSecondRequest);
        final store = IndexedDbKeyValueStore(database);
        final error = await _failure(
          store.commit({'a': Uint8List(1), 'b': Uint8List(1)}),
        );
        _check(
          error.toString().contains('enqueue'),
          'Enqueue error lost: $error',
        );
        _check(
          database.last.aborted,
          'Earlier requests could commit partially',
        );
      });
    },
  ),
  IndexedDbRegressionCase(
    'read observes transaction abort after request success',
    () async {
      await _withoutUncaughtErrors(() async {
        final store = IndexedDbKeyValueStore(
          _FaultDatabase(_Fault.abortAfterRead),
        );
        final error = await _failure(store.read('page'));
        _check(
          error.toString().contains('transaction abort'),
          'Read ignored abort: $error',
        );
      });
    },
  ),
];

enum _Fault { requestFailure, synchronousSecondRequest, abortAfterRead }

class _FaultDatabase implements Database {
  _FaultDatabase(this.fault);
  final _Fault fault;
  late _FaultTransaction last;
  @override
  Transaction transaction(Object storeNameOrStoreNames, String mode) =>
      last = _FaultTransaction(this, fault);
  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected database call ${invocation.memberName}',
  );
}

class _FaultTransaction implements Transaction {
  _FaultTransaction(this.database, this.fault);
  @override
  final _FaultDatabase database;
  final _Fault fault;
  final done = Completer<Database>();
  bool aborted = false;
  int puts = 0;
  @override
  Future<Database> get completed => done.future;
  @override
  ObjectStore objectStore(String name) => _FaultStore(this);
  @override
  void abort() {
    aborted = true;
    if (!done.isCompleted) done.completeError(StateError('transaction abort'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected transaction call ${invocation.memberName}',
  );
}

class _FaultStore implements ObjectStore {
  _FaultStore(this.transaction);
  final _FaultTransaction transaction;
  @override
  Future<Object> put(Object value, [Object? key]) {
    transaction.puts++;
    if (transaction.fault == _Fault.synchronousSecondRequest &&
        transaction.puts == 2) {
      throw StateError('synchronous enqueue failure');
    }
    final result = Completer<Object>();
    scheduleMicrotask(() {
      if (transaction.fault == _Fault.requestFailure) {
        result.completeError(StateError('quota request failure'));
        transaction.abort();
      } else if (transaction.aborted) {
        result.completeError(StateError('aborted queued request'));
      } else {
        result.complete(key!);
      }
    });
    return result.future;
  }

  @override
  Future<Object?> getObject(Object key) {
    final result = Completer<Object?>();
    scheduleMicrotask(() {
      result.complete(Uint8List.fromList([1]));
      transaction.abort();
    });
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected object-store call ${invocation.memberName}',
  );
}

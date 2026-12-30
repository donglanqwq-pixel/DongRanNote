import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:idb_shim/idb.dart';

import 'store_contract.dart';
import 'derived_cache.dart';
import 'derived_cache_indexed_db.dart';
import 'idb_transaction_done.dart'
    if (dart.library.js_interop) 'idb_transaction_done_web.dart';

class _StorageFailure {
  const _StorageFailure(this.error, this.stack);
  final Object error;
  final StackTrace stack;
  Never throwError() => Error.throwWithStackTrace(error, stack);
}

/// IndexedDB adapter, separated from browser factory selection so the exact
/// transaction code can also run under idb_shim's deterministic test backend.
class IndexedDbKeyValueStore
    implements
        KeyValueStore,
        BatchKeyValueReader,
        StoreKeyLookup,
        DerivedCacheProvider {
  IndexedDbKeyValueStore(this.database);
  final Database database;
  DerivedCache? _derivedCache;
  @override
  DerivedCache get derivedCache =>
      _derivedCache ??= IndexedDbDerivedCache(database.factory, database.name);
  // Queue enough small records to keep IndexedDB busy, without issuing a large
  // import's tens of thousands of requests in one synchronous main-thread turn.
  static const _writeWindow = 256;
  bool _catalogObserved = false;
  String? _catalogDigest;

  static Uint8List? _bytes(Object? value) {
    if (value == null) return null;
    if (value is Uint8List) return Uint8List.fromList(value);
    if (value is List) return Uint8List.fromList(value.cast<int>());
    throw const FormatException('本地记录不是字节数据');
  }

  static String? _digest(Uint8List? value) =>
      value == null ? null : sha256.convert(value).toString();

  Future<T> _transaction<T>(
    String mode,
    Future<T> Function(ObjectStore records) action,
  ) async {
    final transaction = database.transaction('records', mode);
    _StorageFailure? failure;
    // Install completion/abort observers before the first request. Keep the
    // observer future non-throwing until it is awaited, so an early abort never
    // escapes as an uncaught asynchronous exception beside the request error.
    final completed = idbTransactionDone(transaction).then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        failure = _StorageFailure(error, stack);
      },
    );
    try {
      final result = await action(transaction.objectStore('records'));
      await completed;
      failure?.throwError();
      return result;
    } catch (error, stack) {
      // A request can throw synchronously while preceding requests are already
      // queued. Abort explicitly so no subset of the batch may commit.
      try {
        transaction.abort();
      } catch (_) {
        // The transaction may already have completed or aborted.
      }
      await completed;
      Error.throwWithStackTrace(error, stack);
    }
  }

  @override
  Future<Uint8List?> read(String key) async {
    final value = await _transaction(
      idbModeReadOnly,
      (records) async => _bytes(await records.getObject(key)),
    );
    if (key == 'catalog') {
      _catalogObserved = true;
      _catalogDigest = _digest(value);
    }
    return value;
  }

  @override
  Future<List<String>> keys() => _transaction(
    idbModeReadOnly,
    (records) async => (await records.getAllKeys()).cast<String>(),
  );

  @override
  Future<bool> containsKey(String key) => _transaction(
    idbModeReadOnly,
    (records) async => await records.count(key) != 0,
  );

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    final requested = keys.toSet();
    if (requested.isEmpty) return {};
    final values = await _transaction(idbModeReadOnly, (records) async {
      final values = <String, Uint8List?>{};
      final requests = <Future<_StorageFailure?>>[];
      // Queue all requests before awaiting, and observe each immediately so a
      // later synchronous enqueue failure cannot leave an unhandled request.
      for (final key in requested) {
        requests.add(
          records.getObject(key).then<_StorageFailure?>(
            (value) {
              try {
                values[key] = _bytes(value);
                return null;
              } catch (error, stack) {
                return _StorageFailure(error, stack);
              }
            },
            onError: (Object error, StackTrace stack) =>
                _StorageFailure(error, stack),
          ),
        );
      }
      final outcomes = await Future.wait(requests);
      for (final failure in outcomes) {
        failure?.throwError();
      }
      return values;
    });
    if (requested.contains('catalog')) {
      _catalogObserved = true;
      _catalogDigest = _digest(values['catalog']);
    }
    return values;
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    final pendingWrites = {
      for (final entry in writes.entries)
        entry.key: Uint8List.fromList(entry.value),
    };
    final pendingDeletes = Set<String>.of(deletes);
    final changesCatalog =
        pendingWrites.containsKey('catalog') ||
        pendingDeletes.contains('catalog');
    final compareCatalog = changesCatalog && _catalogObserved;
    final expectedDigest = _catalogDigest;
    final nextDigest = _digest(pendingWrites['catalog']);
    // A byte-identical catalog still participates in the atomic comparison.
    // It need not be written again for drafts, navigation or housekeeping.
    if (compareCatalog &&
        !pendingDeletes.contains('catalog') &&
        nextDigest == expectedDigest) {
      pendingWrites.remove('catalog');
    }
    await _transaction(idbModeReadWrite, (records) async {
      if (compareCatalog) {
        // IndexedDB serializes read/write transactions for this object store.
        // This compare and all following writes therefore form one atomic CAS.
        // The read's continuation queues writes immediately; it never awaits
        // unrelated I/O or a timer while the transaction is active.
        final current = _bytes(await records.getObject('catalog'));
        if (_digest(current) != expectedDigest) {
          throw const StoreConflictException();
        }
      }
      final requests = <Future<_StorageFailure?>>[];
      void observe(Future<Object?> request) {
        requests.add(
          request.then<_StorageFailure?>(
            (_) => null,
            onError: (Object error, StackTrace stack) =>
                _StorageFailure(error, stack),
          ),
        );
      }

      Future<void> drain() async {
        final outcomes = await Future.wait(requests);
        requests.clear();
        for (final failure in outcomes) {
          failure?.throwError();
        }
      }

      // Only await this transaction's requests: the next window is enqueued
      // from their microtasks while the same transaction remains active.
      // A failure in a later window still aborts every previous window.
      for (final key in pendingDeletes) {
        observe(records.delete(key).then<Object?>((_) => null));
        if (requests.length == _writeWindow) await drain();
      }
      for (final entry in pendingWrites.entries) {
        observe(records.put(entry.value, entry.key));
        if (requests.length == _writeWindow) await drain();
      }
      if (requests.isNotEmpty) await drain();
    });
    if (changesCatalog) {
      _catalogObserved = true;
      _catalogDigest = nextDigest;
    }
  }

  @override
  Future<void> close() async {
    await _derivedCache?.close();
    database.close();
  }
}

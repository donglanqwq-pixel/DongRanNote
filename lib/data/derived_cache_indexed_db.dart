import 'dart:convert';
import 'dart:typed_data';

import 'package:idb_shim/idb.dart';

import 'derived_cache.dart';
import 'derived_cache_codec.dart';
import 'idle_page_scope.dart';
import 'idb_transaction_done.dart'
    if (dart.library.js_interop) 'idb_transaction_done_web.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

/// Separate database, never an upgrade or transaction on authoritative records.
class IndexedDbDerivedCache implements DerivedCache {
  IndexedDbDerivedCache(this.factory, this.libraryName);
  final IdbFactory factory;
  final String libraryName;
  Future<Database>? _opening;
  bool _closed = false;
  final Set<Future<Object?>> _active = {};

  Future<Database> _database() => _opening ??= factory.open(
    '$libraryName::derived-cache-v1',
    version: 1,
    onUpgradeNeeded: (event) {
      event.database.createObjectStore('metadata');
      event.database.createObjectStore('values');
    },
  );

  Future<T> _safe<T>(T fallback, Future<T> Function() body) async {
    if (_closed) return fallback;
    final work = () async {
      try {
        return await body();
      } catch (_) {
        return fallback;
      }
    }();
    _active.add(work);
    try {
      return await work;
    } finally {
      _active.remove(work);
    }
  }

  Future<T> _transaction<T>(
    String mode,
    Future<T> Function(ObjectStore meta, ObjectStore values) body,
  ) async {
    final db = await _database();
    final tx = db.transaction(['metadata', 'values'], mode);
    Object? failure;
    final done = idbTransactionDone(tx).then<void>(
      (_) {},
      onError: (Object error) {
        failure = error;
      },
    );
    try {
      final result = await body(
        tx.objectStore('metadata'),
        tx.objectStore('values'),
      );
      await done;
      if (failure != null) throw failure!;
      return result;
    } catch (_) {
      try {
        tx.abort();
      } catch (_) {}
      await done;
      rethrow;
    }
  }

  // IndexedDB structured-clones the whole backing ArrayBuffer synchronously
  // inside put(). A view of a large buffer is not a bounded write.
  static const _pieceBytes = 128 * 1024;
  static Uint8List _bytes(Object? value) => value is Uint8List
      ? value
      : Uint8List.fromList((value as List).cast<int>());
  static int _pieces(int size) => (size + _pieceBytes - 1) ~/ _pieceBytes;
  static Future<void> _deleteValue(ObjectStore values, Object key) async {
    await values.delete(key);
    await values.delete(
      KeyRange.bound([key, 0], [key, _pieces(derivedCacheMaxEntryBytes)]),
    );
  }

  @override
  Future<Uint8List?> get(String key, String version) => _safe(null, () async {
    final bytes = await _transaction(idbModeReadOnly, (meta, values) async {
      final info = await meta.getObject(key);
      if (info is! Map || info['version'] != version) return null;
      final length = info['chunkedLength'];
      if (length == null) return _bytes(await values.getObject(key));
      if (length is! int ||
          length <= _pieceBytes ||
          length > derivedCacheMaxEntryBytes) {
        return null;
      }
      final result = Uint8List(length);
      for (var i = 0, start = 0; start < length; i++, start += _pieceBytes) {
        final part = _bytes(await values.getObject([key, i]));
        final end = (start + _pieceBytes).clamp(0, length);
        if (end - start != part.length) return null;
        result.setRange(start, end, part);
      }
      return result;
    });
    return bytes == null ? null : await decodeCacheEntry(key, version, bytes);
  });

  @override
  Future<bool> containsVersion(String key, String version) => _safe(
    false,
    () => _transaction(idbModeReadOnly, (meta, values) async {
      final info = await meta.getObject(key);
      return info is Map && info['version'] == version;
    }),
  );

  @override
  Future<void> put(
    String key,
    String version,
    Uint8List data,
  ) => _safe<void>(null, () async {
    final bytes = await encodeCacheEntry(key, version, data);
    if (bytes == null || _closed) return;
    final info = <String, Object>{
      'version': version,
      if (bytes.length > _pieceBytes) 'chunkedLength': bytes.length,
      'stamp': DateTime.now().microsecondsSinceEpoch,
      'size':
          bytes.length +
          utf8.encode(key).length * 2 +
          (bytes.length > _pieceBytes
              ? _pieces(bytes.length) * (utf8.encode(key).length + 64)
              : 0) +
          utf8.encode(version).length +
          256,
    };
    if ((info['size'] as int) > derivedCacheMaxEntryBytes) return;
    if (inIdlePageWork) {
      await yieldPageWork();
      if (!mayContinueIdleWork) return;
    }
    await _transaction(idbModeReadWrite, (meta, values) async {
      // Only transaction requests are awaited while active. Read/write scope
      // serializes cross-tab writers; eviction and replacement commit together.
      final keys = await meta.getAllKeys();
      // Both scans use IndexedDB key order and the same serialized transaction.
      // Read only small metadata, not the cached payloads, in two requests.
      final metadata = await meta.getAll();
      final entries = <({Object key, Map info})>[];
      var total = 0;
      for (var i = 0; i < keys.length; i++) {
        final other = keys[i];
        final value = metadata[i];
        if (other == key ||
            value is! Map ||
            value['size'] is! int ||
            value['stamp'] is! int) {
          await meta.delete(other);
          await _deleteValue(values, other);
          continue;
        }
        total += value['size'] as int;
        entries.add((key: other, info: value));
      }
      if (total + (info['size'] as int) > derivedCacheMaxBytes) {
        entries.sort(
          (a, b) => (a.info['stamp'] as int).compareTo(b.info['stamp'] as int),
        );
      }
      for (final entry in entries) {
        if (total + (info['size'] as int) <= derivedCacheMaxBytes) break;
        await meta.delete(entry.key);
        await _deleteValue(values, entry.key);
        total -= entry.info['size'] as int;
      }
      if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
      if (bytes.length <= _pieceBytes) {
        await values.put(bytes, key);
      } else {
        for (
          var i = 0, start = 0;
          start < bytes.length;
          i++, start += _pieceBytes
        ) {
          if (!mayContinueIdleWork) {
            throw const IdlePageWorkCancelled();
          }
          final end = (start + _pieceBytes).clamp(0, bytes.length);
          final piece = Uint8List.fromList(
            Uint8List.sublistView(bytes, start, end),
          );
          await values.put(piece, [key, i]);
        }
      }
      if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
      await meta.put(info, key);
    });
  });

  @override
  Future<void> remove(String key) => _safe<void>(
    null,
    () => _transaction(idbModeReadWrite, (meta, values) async {
      await meta.delete(key);
      await _deleteValue(values, key);
    }),
  );

  @override
  Future<void> retainKeys(Set<String> keys) {
    final retained = Set<String>.of(keys);
    return _safe<void>(
      null,
      () => _transaction(idbModeReadWrite, (meta, values) async {
        for (final key in await meta.getAllKeys()) {
          if (!retained.contains(key)) {
            await meta.delete(key);
            await _deleteValue(values, key);
          }
        }
      }),
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
    await Future.wait(_active.toList());
    try {
      (await _opening)?.close();
    } catch (_) {}
  }
}

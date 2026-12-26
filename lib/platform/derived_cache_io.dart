import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data/derived_cache.dart';
import '../data/derived_cache_codec.dart';
import '../data/idle_page_scope.dart';

class FileDerivedCache implements DerivedCache {
  FileDerivedCache(this.directory);
  final Directory directory;
  static final _queues = <String, Future<void>>{};
  bool _closed = false;

  Future<T> _run<T>(T fallback, Future<T> Function() body) async {
    if (_closed) return fallback;
    final key = directory.absolute.path;
    final previous = _queues[key] ?? Future<void>.value();
    final done = Completer<void>();
    _queues[key] = done.future;
    RandomAccessFile? lock;
    try {
      await previous;
      if (_closed) return fallback;
      await directory.create(recursive: true);
      lock = await File('${directory.path}/cache.lock')
          .open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      return await body();
    } catch (_) {
      return fallback;
    } finally {
      try {
        await lock?.close();
      } catch (_) {}
      done.complete();
      if (identical(_queues[key], done.future)) _queues.remove(key);
    }
  }

  File _file(String key) =>
      File('${directory.path}/${sha256.convert(utf8.encode(key))}.entry');

  @override
  Future<Uint8List?> get(String key, String version) => _run(null, () async {
    final file = _file(key);
    if (await file.length() > derivedCacheMaxEntryBytes + 64 * 1024 + 4) {
      return null;
    }
    return decodeCacheEntry(key, version, await file.readAsBytes());
  });

  @override
  Future<bool> containsVersion(String key, String version) =>
      _run(false, () async {
        final handle = await _file(key).open();
        try {
          final prefix = await handle.read(4);
          final size = cacheHeaderLength(prefix);
          final header = cacheHeader(
            Uint8List.fromList([...prefix, ...await handle.read(size)]),
          );
          return header['key'] == key && header['version'] == version;
        } finally {
          await handle.close();
        }
      });

  @override
  Future<void> put(String key, String version, Uint8List data) async {
    try {
      if (_closed ||
          !mayContinueIdleWork ||
          data.length > derivedCacheMaxEntryBytes) {
        return;
      }
      final bytes = await encodeCacheEntry(key, version, data);
      if (bytes == null) return;
      await _run<void>(null, () async {
        if (!mayContinueIdleWork) return;
        final target = _file(key);
        final entries = <({File file, FileStat stat})>[];
        var total = 0;
        await for (final entity in directory.list(followLinks: false)) {
          if (!mayContinueIdleWork) return;
          if (entity is! File) continue;
          if (entity.path == target.path) continue;
          if (entity.path.endsWith('.pending')) {
            await entity.delete();
          } else if (entity.path.endsWith('.entry')) {
            final stat = await entity.stat();
            if (!mayContinueIdleWork) return;
            entries.add((file: entity, stat: stat));
            total += stat.size;
            // This running total is already a lower bound on occupied space.
            // Initial prefetch need not stat the rest merely to refuse eviction.
            if (total + bytes.length > derivedCacheMaxBytes &&
                stopPrefetchBeforeEviction()) {
              return;
            }
          }
        }
        if (!mayContinueIdleWork) return;
        if (total + bytes.length > derivedCacheMaxBytes) {
          entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
        }
        // Delete before staging: even the pending publication fits the hard cap.
        if (await target.exists()) await target.delete();
        for (final entry in entries) {
          if (total + bytes.length <= derivedCacheMaxBytes) break;
          await entry.file.delete();
          total -= entry.stat.size;
        }
        final pending = File('${target.path}.pending');
        await pending.writeAsBytes(bytes, flush: true);
        await pending.rename(target.path);
      });
    } catch (_) {}
  }

  @override
  Future<void> remove(String key) => _run<void>(null, () async {
    final file = _file(key);
    if (await file.exists()) await file.delete();
  });

  @override
  Future<void> retainKeys(Set<String> keys) {
    final names = {for (final key in keys) _file(key).uri.pathSegments.last};
    return _run<void>(null, () async {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.entry') ||
                entity.path.endsWith('.pending')) &&
            !names.contains(entity.uri.pathSegments.last)) {
          await entity.delete();
        }
      }
    });
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _queues[directory.absolute.path];
  }
}

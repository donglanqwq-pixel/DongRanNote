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
  String get _queueKey => directory.absolute.uri.normalizePath().toString();
  late final Future<bool> _trustedRoot = _checkRoot();

  // FileKeyValueStore supplies a resolved private root. Validate it once per
  // instance; per-operation checks below only inspect direct entries.
  Future<bool> _checkRoot() async {
    var parent = directory.absolute.parent;
    while (await FileSystemEntity.type(parent.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      final next = parent.parent;
      if (next.path == parent.path) return false;
      parent = next;
    }
    if (await FileSystemEntity.type(parent.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    final resolved = Directory(await parent.resolveSymbolicLinks()).uri
        .toString();
    final expected = parent.uri.normalizePath().toString();
    return Platform.isWindows
        ? resolved.toLowerCase() == expected.toLowerCase()
        : resolved == expected;
  }

  Future<bool> _regular(File file, {bool allowMissing = false}) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    return type == FileSystemEntityType.file ||
        (allowMissing && type == FileSystemEntityType.notFound);
  }

  Future<T> _run<T>(
    T fallback,
    Future<T> Function() body, {
    bool existingOnly = false,
    bool strict = false,
  }) async {
    if (_closed) return fallback;
    final key = _queueKey;
    final previous = _queues[key] ?? Future<void>.value();
    final done = Completer<void>();
    _queues[key] = done.future;
    RandomAccessFile? lock;
    try {
      await previous;
      if (_closed) return fallback;
      final type = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
      if (existingOnly && type == FileSystemEntityType.notFound) {
        return fallback;
      }
      if (!await _trustedRoot ||
          (type != FileSystemEntityType.directory &&
              type != FileSystemEntityType.notFound)) {
        throw FileSystemException(
          'Cache directory is not a regular private directory',
          directory.path,
        );
      }
      if (type == FileSystemEntityType.notFound) {
        await directory.create(recursive: true);
      }
      if (!await _regular(
        File('${directory.path}/cache.lock'),
        allowMissing: true,
      )) {
        throw FileSystemException(
          'Cache lock is not a regular file',
          directory.path,
        );
      }
      lock = await File('${directory.path}/cache.lock')
          .open(mode: FileMode.append);
      await lock.lock(strict ? FileLock.exclusive : FileLock.blockingExclusive);
      return await body();
    } catch (_) {
      if (strict) rethrow;
      return fallback;
    } finally {
      Object? closeError;
      try {
        await lock?.close();
      } catch (error) {
        closeError = error;
      }
      done.complete();
      if (identical(_queues[key], done.future)) _queues.remove(key);
      if (strict && closeError != null) throw closeError;
    }
  }

  File _file(String key) =>
      File('${directory.path}/${sha256.convert(utf8.encode(key))}.entry');

  @override
  Future<Uint8List?> get(String key, String version) => _run(null, () async {
    final file = _file(key);
    if (!await _regular(file)) return null;
    if (await file.length() > derivedCacheMaxEntryBytes + 64 * 1024 + 4) {
      return null;
    }
    return decodeCacheEntry(key, version, await file.readAsBytes());
  });

  @override
  Future<bool> containsVersion(String key, String version) =>
      _run(false, () async {
        final file = _file(key);
        if (!await _regular(file)) return false;
        final handle = await file.open();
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
        final pending = File('${target.path}.pending');
        if (!await _regular(target, allowMissing: true) ||
            !await _regular(pending, allowMissing: true)) {
          return;
        }
        final entries = <({File file, FileStat stat})>[];
        var total = 0;
        await for (final entity in directory.list(followLinks: false)) {
          if (!mayContinueIdleWork) return;
          if (entity is! File || !await _regular(entity)) continue;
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
        await pending.writeAsBytes(bytes, flush: true);
        await pending.rename(target.path);
      });
    } catch (_) {}
  }

  @override
  Future<void> remove(String key) => _run<void>(null, () async {
    final file = _file(key);
    if (await _regular(file)) await file.delete();
  });

  @override
  Future<void> retainKeys(Set<String> keys) {
    final names = {for (final key in keys) _file(key).uri.pathSegments.last};
    return _run<void>(null, () async {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File &&
            await _regular(entity) &&
            (entity.path.endsWith('.entry') ||
                entity.path.endsWith('.pending')) &&
            !names.contains(entity.uri.pathSegments.last)) {
          await entity.delete();
        }
      }
    });
  }

  /// Shares the readers' and writer's queue and OS lock. In-memory values are
  /// caller-owned; only fully published entries can be removed here.
  Future<({int releasedBytes, bool incomplete})> clearCompleted({
    required bool automatic,
  }) async {
    var releasedBytes = 0;
    var incomplete = false;
    try {
      await _run<void>(
        null,
        () async {
          if (automatic && !mayContinueIdleWork) return;
          final entries = <({File file, FileStat stat})>[];
          var total = 0;
          await for (final entity in directory.list(followLinks: false)) {
            if (automatic && !mayContinueIdleWork) return;
            if (!entity.path.endsWith('.entry')) continue;
            try {
              if (entity is! File || !await _regular(entity)) {
                incomplete = true;
                continue;
              }
              final stat = await entity.stat();
              if (stat.type != FileSystemEntityType.file) {
                incomplete = true;
                continue;
              }
              entries.add((file: entity, stat: stat));
              total += stat.size;
            } on FileSystemException {
              incomplete = true;
            }
          }
          if (automatic) {
            if (total <= derivedCacheMaxBytes) return;
            entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
          }
          for (final entry in entries) {
            if (automatic &&
                (total <= derivedCacheMaxBytes || !mayContinueIdleWork)) {
              break;
            }
            try {
              if (!await _regular(entry.file)) {
                incomplete = true;
                continue;
              }
              await entry.file.delete();
              total -= entry.stat.size;
              releasedBytes += entry.stat.size;
            } on FileSystemException {
              incomplete = true;
            }
          }
        },
        existingOnly: true,
        strict: true,
      );
    } on FileSystemException {
      incomplete = true;
    }
    return (releasedBytes: releasedBytes, incomplete: incomplete);
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _queues[_queueKey];
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, debugPrint;
import 'package:path_provider/path_provider.dart';

import '../data/key_value_store.dart';
import '../data/derived_cache.dart';
import '../data/library_timeline.dart';
import 'derived_cache_io.dart';
import '../data/page_block_store.dart';
import '../data/note_snapshots.dart';
import 'file_blob_packs.dart';
import 'file_index.dart';
import 'legacy_sync_cleanup.dart';

Future<KeyValueStore> openPlatformStore() async {
  markLibraryPhase('native.support_directory.begin');
  final isolated = Platform.isWindows ? Platform.environment['DONRANNOTE_DATA_DIR'] : null;
  if (isolated != null && isolated.isNotEmpty) {
    return openNativeLibraryStore(Directory(isolated));
  }
  final support = await getApplicationSupportDirectory();
  markLibraryPhase('native.support_directory.done');
  return openNativeLibraryStore(Directory('${support.path}/lightweight_notes_v1'));
}

/// On a nearly full device even the snapshot pin can fail to fit. Reclaim the
/// retired transport before the first library write, independently of login.
Future<PageBlockStore> openNativeLibraryStore(Directory directory) async {
  try {
    final cleanup = await cleanupLegacySyncStorage(directory.path);
    if (cleanup.incomplete) debugPrint('Legacy transfer cleanup deferred');
  } on Exception {
    debugPrint('Legacy transfer cleanup unavailable');
  }
  return PageBlockStore.open(
    await FileKeyValueStore.open(directory),
    snapshots: AutomaticSnapshotPolicy.standard,
  );
}

class FileStoreBusyException implements Exception {
  const FileStoreBusyException();

  @override
  String toString() => '另一个进程正在使用笔记库。请等待它完成操作，或关闭另一个应用窗口后重试。';
}

/// Immutable content-addressed records plus a single atomically replaced index.
/// A second, verified index retains the last committed generation for recovery.
/// Temporary files and unreferenced blobs can never become live records.
class FileKeyValueStore
    implements
        SnapshotKeyValueStore,
        StoreRecoveryInfo,
        StorePrivateDirectory,
        StoreMaintenance,
        StoreKeyLookup,
        PageScopedBatchReader,
        DigestVerifiedKeyValueReader,
        DerivedCacheProvider {
  FileKeyValueStore._(
    this.directory,
    this._index,
    this._token,
    this._indexVersion,
    this._tail,
  );
  int _indexVersion;
  IndexTail? _tail;
  bool _baseNeedsRepair = false;
  bool _sweepBases = true;
  String _token;
  File? _pin;
  final Set<String> _pinnedHashes = {};
  bool _closed = false;
  int _readers = 0, _pendingMutations = 0;
  Completer<void>? _readersDone;
  void _ensureOpen() {
    if (_closed) throw StateError('Store is closed');
  }

  // Conservative persistent roots. Abandoned pins are NOT automatically removed:
  // without a proven cross-process liveness protocol that could lose rescue data.
  Future<void> _writePin(Set<String> hashes) async {
    // Two recovery pins may be published in one checkpoint. Avoid building
    // and hashing a large JSON envelope on the input isolate in either case.
    final bytes = hashes.length >= 1024
        ? await compute(_encodePin, hashes, debugLabel: 'notes.storage.pin')
        : _encodePin(hashes);
    await _writeAtomic(_pin!, bytes);
    _pinnedHashes
      ..clear()
      ..addAll(hashes);
  }

  static List<int> _encodePin(Iterable<String> hashes) {
    final payload = jsonEncode(hashes.toList());
    return utf8.encode(
      jsonEncode({
        'version': 1,
        'payload': payload,
        'sha256': sha256.convert(utf8.encode(payload)).toString(),
      }),
    );
  }

  static List<String> _decodePin(String encoded) {
    final envelope = jsonDecode(encoded);
    if (envelope is! Map ||
        envelope['version'] != 1 ||
        envelope['payload'] is! String ||
        envelope['sha256'] is! String) {
      throw const FormatException(
        'Snapshot protection version or envelope is invalid',
      );
    }
    final payload = envelope['payload'] as String;
    if (sha256.convert(utf8.encode(payload)).toString() != envelope['sha256']) {
      throw const FormatException('Snapshot protection digest is invalid');
    }
    final values = jsonDecode(payload);
    if (values is! List ||
        values.any(
          (v) => v is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(v),
        )) {
      throw const FormatException('Snapshot protection is damaged');
    }
    return values.cast<String>();
  }

  static int _generation = 0;
  static const _writeConflict = StoreConflictException(
    message: '笔记库已被其他窗口或进程更新，本次写入未保存。请先导出未保存的编辑内容，再重新打开笔记库后重试。',
  );
  static const _maintenanceConflict = StoreConflictException(
    message: '笔记库已被其他窗口或进程更新，本次清理未执行。请先导出未保存的编辑内容，再重新打开笔记库后重试。',
  );
  static final Map<String, Future<void>> _queues = {};
  static const _openLockBudget = Duration(seconds: 5);
  static const _openLockRetry = Duration(milliseconds: 80);

  static Never _openBusy(String phase) {
    markLibraryPhase(phase);
    throw const FileStoreBusyException();
  }

  static Future<void> _lockForOpen(RandomAccessFile lock, Stopwatch wait) async {
    while (true) {
      if (wait.elapsed >= _openLockBudget) {
        _openBusy('native.writer_lock.timeout');
      }
      try {
        await lock.lock(FileLock.exclusive);
        return;
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        // Windows uses ERROR_LOCK_VIOLATION. POSIX F_SETLK can report
        // EACCES or EAGAIN; EAGAIN has a different value on Darwin.
        final contended = Platform.isWindows
            ? code == 33
            : code == 13 ||
                  code == (Platform.isIOS || Platform.isMacOS ? 35 : 11);
        if (!contended) rethrow;
        final remaining = _openLockBudget - wait.elapsed;
        if (remaining <= Duration.zero) _openBusy('native.writer_lock.timeout');
        await Future<void>.delayed(
          remaining < _openLockRetry ? remaining : _openLockRetry,
        );
      }
    }
  }

  // POSIX locks alone do not serialize separate instances in one process.
  static Future<T> _locked<T>(
    Directory directory,
    Future<T> Function() body, {
    bool opening = false,
  }) async {
    final key = directory.path;
    final wait = opening ? (Stopwatch()..start()) : null;
    if (wait != null && _queues.containsKey(key)) {
      markLibraryPhase('native.writer_queue.wait');
      // Wait before reserving a slot. A timed-out open must not publish a
      // store, and it must not release the previous writer's place in line.
      while (true) {
        final pending = _queues[key];
        if (pending == null) break;
        final remaining = _openLockBudget - wait.elapsed;
        if (remaining <= Duration.zero) _openBusy('native.writer_queue.timeout');
        await pending.timeout(
          remaining,
          onTimeout: () => _openBusy('native.writer_queue.timeout'),
        );
      }
    }
    final previous = _queues[key] ?? Future<void>.value();
    final done = Completer<void>();
    _queues[key] = done.future;
    RandomAccessFile? lock;
    try {
      await previous;
      lock = await File('${directory.path}/writer.lock')
          .open(mode: FileMode.append);
      if (wait != null) {
        await _lockForOpen(lock, wait);
      } else {
        await lock.lock(FileLock.blockingExclusive);
      }
      return await body();
    } finally {
      try {
        await lock?.close();
      } finally {
        done.complete();
        if (identical(_queues[key], done.future)) _queues.remove(key);
      }
    }
  }

  final Directory directory;
  @override
  String get privateDirectoryPath => directory.path;

  DerivedCache? _derivedCache;
  @override
  DerivedCache get derivedCache => _derivedCache ??= FileDerivedCache(
    Directory('${directory.path}/derived-cache-v1'),
  );
  Map<String, String> _index;
  bool recoveredPreviousIndex = false;
  @override
  String? get recoveryWarning => recoveredPreviousIndex
      ? '主索引损坏，已恢复上一次完整提交。请检查最近编辑并导出备份。'
      : _baseNeedsRepair
      ? '索引基表损坏，已从完整副本读取当前版本。'
      : null;

  static Future<FileKeyValueStore> open(Directory directory) async {
    markLibraryPhase('native.store_directory.begin');
    await directory.create(recursive: true);
    directory = Directory(await directory.resolveSymbolicLinks());
    await Directory('${directory.path}/blobs').create(recursive: true);
    markLibraryPhase('native.writer_lock.wait');
    return _locked(directory, () async {
      markLibraryPhase('native.index.begin');
      final store = await _load(directory);
      markLibraryPhase('native.index.done');
      final pins = await Directory('${directory.path}/snapshot-pins').create();
      store._pin = File(
        '${pins.path}/$pid-${DateTime.now().microsecondsSinceEpoch}-${_generation++}.json',
      );
      markLibraryPhase('native.pin.begin');
      await store._writePin(store._index.values.map(physicalBlob).toSet());
      markLibraryPhase('native.pin.done');
      return store;
    }, opening: true);
  }

  static Future<FileKeyValueStore> _load(Directory directory) async {
    final primary = File('${directory.path}/index.json');
    final previous = File('${directory.path}/index.previous.json');
    FileIndexState? generation;
    var recovered = false;
    Object? primaryError;
    if (await primary.exists()) {
      try {
        final bytes = await primary.readAsBytes();
        generation = await readFileIndex(bytes, directory.path);
      } on UnsupportedFileIndex {
        rethrow;
      } catch (error) {
        primaryError = error;
      }
    }
    if (generation == null && await previous.exists()) {
      try {
        final bytes = await previous.readAsBytes();
        generation = await readFileIndex(bytes, directory.path, previous: true);
        recovered = true;
      } on UnsupportedFileIndex {
        rethrow;
      } catch (_) {
        throw const FormatException('主索引和恢复索引均已损坏。原始文件仍保留，请从备份恢复。');
      }
    }
    if (generation == null && primaryError != null) throw primaryError;
    final store = FileKeyValueStore._(
      directory,
      generation?.index ?? {},
      generation?.token ?? 'empty',
      generation?.version ?? 1,
      generation?.tail,
    );
    store._baseNeedsRepair = generation?.usedMirror ?? false;
    store.recoveredPreviousIndex = recovered;
    return store;
  }

  @override
  Future<Uint8List?> read(String key) => _readSnapshot(() => _readPinned(key));

  @override
  Future<Uint8List?> readVerifiedDigest(String key) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key.split('/').last)) {
      throw ArgumentError.value(key, 'key', 'Missing SHA-256 key component');
    }
    return _readSnapshot(() => _readPinned(key, verifyKeyDigest: true));
  }

  Future<T> _readSnapshot<T>(FutureOr<T> Function() read) async {
    if (_pendingMutations != 0) {
      // A read submitted after a write or close must still observe its result.
      return _locked(directory, () async {
        _ensureOpen();
        return read();
      });
    }
    _ensureOpen();
    _readers++;
    try {
      return await read();
    } finally {
      if (--_readers == 0) {
        _readersDone?.complete();
        _readersDone = null;
      }
    }
  }

  Future<T> _mutateSnapshot<T>(Future<T> Function() mutate) {
    _pendingMutations++;
    return _locked(directory, () async {
      // Other instances cannot collect these blobs while our pin exists.
      // This instance cannot shrink or remove its pin while readers use it.
      if (_readers != 0) await (_readersDone ??= Completer<void>()).future;
      return mutate();
    }).whenComplete(() => _pendingMutations--);
  }

  // The instance's pin protects the immutable bytes throughout this read.
  Future<Uint8List?> _readPinned(
    String key, {
    bool verifyKeyDigest = false,
  }) async {
    final hash = _index[key];
    if (hash == null) return null;
    if (hash.length != 64) {
      final range = parseRange(hash);
      final file = File('${directory.path}/blobs/${range.blob}');
      try {
        final handle = await file.open();
        try {
          await handle.setPosition(range.offset);
          final slice = await handle.read(range.length);
          if (slice.length != range.length ||
              !key.endsWith(sha256.convert(slice).toString())) {
            throw const FormatException('本地资源区段校验失败');
          }
          return slice;
        } finally {
          await handle.close();
        }
      } on PathNotFoundException {
        throw const FormatException('缺少已提交的数据块');
      }
    }
    // The content check below authenticates the bytes against this hash.
    // Only the opt-in reader also proves the logical reference names it.
    if (verifyKeyDigest && key.split('/').last != hash) {
      throw FormatException('资源摘要与文件索引不匹配：$key');
    }
    final Uint8List bytes;
    try {
      bytes = await File('${directory.path}/blobs/$hash').readAsBytes();
    } on PathNotFoundException {
      throw FormatException('已提交数据缺少资源：$key');
    }
    if (await contentDigest(bytes) != hash) {
      throw FormatException('资源完整性检查失败：$key');
    }
    return bytes;
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) =>
      _readMany(keys, null);

  @override
  Future<Map<String, Uint8List?>> Function(Iterable<String>)
  newVerifiedPageReader() {
    final packs = <String, Uint8List>{};
    return (keys) => _readMany(keys, packs);
  }

  Future<Map<String, Uint8List?>> _readMany(
    Iterable<String> keys,
    Map<String, Uint8List>? packs,
  ) {
    final result = <String, Uint8List?>{for (final key in keys) key: null};
    final pending = result.keys.toList(growable: false);
    Future<Map<String, Uint8List?>> readBatch() async {
      // A page decoder may reuse immutable pack bytes across its own batches.
      // Every returned member is independently owned and checked as before.
      final groups = <String, List<String>>{};
      for (final key in pending) {
        final ref = _index[key];
        if (ref == null) continue;
        if (packs != null && ref.length == 64 && !key.endsWith(ref)) {
          throw const FormatException('页面分块摘要与文件索引不匹配');
        }
        (groups[physicalBlob(ref)] ??= []).add(key);
      }
      final jobs = groups.entries.toList();
      var cursor = 0;
      Future<void> readNext() async {
        while (cursor < jobs.length) {
          final group = jobs[cursor++];
          final cached = packs?.remove(group.key);
          if (cached != null) packs![group.key] = cached;
          if (!group.value.any((k) => _index[k]!.length != 64)) {
            // Aliases share immutable bytes and the same verified digest, but
            // callers still own each returned value independently.
            final first = group.value.first;
            final bytes = (await _readPinned(first))!;
            result[first] = bytes;
            for (final key in group.value.skip(1)) {
              result[key] = Uint8List.fromList(bytes);
            }
            continue;
          }
          if (group.value.length == 1 && cached == null) {
            final key = group.value.single;
            result[key] = await _readPinned(key);
            continue;
          }
          final Uint8List data;
          if (cached != null) {
            data = cached;
          } else {
            final file = File('${directory.path}/blobs/${group.key}');
            try {
              final handle = await file.open();
              try {
                data = await handle.read(maxPackBytes + 1);
              } finally {
                await handle.close();
              }
            } on PathNotFoundException {
              throw const FormatException('缺少已提交的数据块');
            }
            if (data.length > maxPackBytes) {
              throw const FormatException('本地数据块过大');
            }
            if (packs != null) {
              // At most 2 MiB per active page. No bytes survive its decode.
              const maxPagePacks = 8;
              if (packs.length >= maxPagePacks) packs.remove(packs.keys.first);
              packs[group.key] = data;
            }
          }
          for (final key in group.value) {
            final ref = _index[key]!;
            final Uint8List part;
            if (ref.length == 64) {
              part = Uint8List.fromList(data);
            } else {
              final r = parseRange(ref);
              if (r.offset + r.length > data.length) {
                throw const FormatException('本地资源区段越界');
              }
              part = data.sublist(r.offset, r.offset + r.length);
            }
            final expected = ref.length == 64
                ? ref
                : key.substring(key.length - 64);
            if (sha256.convert(part).toString() != expected) {
              throw const FormatException('本地资源区段校验失败');
            }
            result[key] = part;
          }
        }
      }

      const maxConcurrentReads = 4;
      await Future.wait([
        for (var i = 0; i < jobs.length && i < maxConcurrentReads; i++)
          readNext(),
      ]);
      return result;
    }

    return _readSnapshot(readBatch);
  }

  @override
  Future<List<String>> keys() => _readSnapshot(() => _index.keys.toList());

  @override
  Future<bool> containsKey(String key) =>
      _readSnapshot(() => _index.containsKey(key));

  Future<void> _writeAtomic(File destination, List<int> bytes) async {
    final temporary = File('${destination.path}.pending');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(destination.path);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    final snapshot = {
      for (final e in writes.entries) e.key: Uint8List.fromList(e.value),
    };
    final removed = Set<String>.of(deletes);
    return _mutateSnapshot(() async {
      _ensureOpen();
      final primary = File('${directory.path}/index.json');
      final previous = File('${directory.path}/index.previous.json');
      Uint8List? previousBytes;
      if (!recoveredPreviousIndex && await primary.exists()) {
        previousBytes = await primary.readAsBytes();
        // Exact bytes of the already validated generation; no JSON reparse.
        if (await contentDigest(previousBytes) != _token) throw _writeConflict;
      } else {
        final current = await _load(directory);
        if (current._token != _token) throw _writeConflict;
        if (_token != 'empty') {
          previousBytes =
              await (current.recoveredPreviousIndex ? previous : primary)
                  .readAsBytes();
        }
      }
      await _commitLocked(snapshot, removed, previousBytes);
    });
  }

  Future<void> _commitLocked(
    Map<String, Uint8List> writes,
    Set<String> deletes,
    Uint8List? previousBytes,
  ) async {
    final next = Map<String, String>.of(_index);
    for (final key in deletes) {
      next.remove(key);
    }
    // Keep insertion order independent of I/O completion. A content address
    // has a single pending path, so only one worker may prepare it per batch.
    final candidates = {
      for (final e in writes.entries)
        if (packCandidate(e.key, e.value.length)) e.key: e.value,
    };
    final packed = candidates.length >= minPackedRecords
        ? await compute(
            buildBlobPacks,
            candidates,
            debugLabel: 'notes.storage.pack',
          )
        : null;
    if (packed != null) {
      for (final entry in packed.files.entries) {
        await _writeAtomic(
          File('${directory.path}/blobs/${entry.key}'),
          entry.value,
        );
      }
    }
    final entries = writes.entries
        .where((e) => packed?.refs.containsKey(e.key) != true)
        .toList();
    final hashes = List<String?>.filled(entries.length, null);
    final prepared = <String>{};
    var cursor = 0;
    const maxConcurrentBlobWrites = 4;
    Future<void> prepare() async {
      while (cursor < entries.length) {
        final i = cursor++;
        final bytes = entries[i].value;
        final hash = hashes[i] = await contentDigest(bytes);
        if (prepared.add(hash)) {
          await _writeAtomic(File('${directory.path}/blobs/$hash'), bytes);
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < entries.length && i < maxConcurrentBlobWrites; i++)
        prepare(),
    ]);
    var standalone = 0;
    for (final key in writes.keys) {
      next[key] = packed?.refs[key] ?? hashes[standalone++]!;
    }
    if (_tail != null) {
      await verifyIndexDependencies(_tail!, directory, _writeAtomic);
    }
    final envelope = await prepareFileIndex(
      next: next,
      minimumVersion: _indexVersion == 1 && (packed?.refs.isNotEmpty ?? false)
          ? 2
          : _indexVersion,
      previousTail: recoveredPreviousIndex || _baseNeedsRepair ? null : _tail,
      writes: writes.keys,
      deletes: deletes,
      generation:
          '${DateTime.now().microsecondsSinceEpoch}-$pid-${_generation++}',
      directory: directory,
      writeAtomic: _writeAtomic,
    );
    final version = envelope.version;
    final primary = File('${directory.path}/index.json');
    final previous = File('${directory.path}/index.previous.json');
    // Write the previous logical state ourselves, rather than copying a damaged
    // primary after a recovered startup.
    if (previousBytes != null) {
      // Older binaries recover from an unsupported primary by trying previous.
      // At a format upgrade fence *both* generations, without changing
      // the recovery generation's logical contents. A downgrade must fail closed.
      final recovery = version > _indexVersion
          ? await compute(_fencePrevious, (
              bytes: previousBytes,
              version: version,
            ), debugLabel: 'notes.storage.upgradeIndex')
          : previousBytes;
      // In recovery mode previous *is* the observed generation. Fencing
      // changes its envelope token, even if publishing primary then fails.
      final fencedToken =
          recoveredPreviousIndex && !identical(recovery, previousBytes)
          ? await contentDigest(recovery)
          : null;
      await _writeAtomic(previous, recovery);
      if (fencedToken != null) {
        _token = fencedToken;
        _indexVersion = version;
      }
    }
    final latest = next.values.map(physicalBlob).toSet();
    if (!_pinnedHashes.containsAll(latest)) {
      await _writePin({..._pinnedHashes, ...latest});
    }
    await _writeAtomic(primary, envelope.bytes);
    _token = envelope.token;
    _indexVersion = version;
    final oldBase = _tail?.base;
    _tail = envelope.tail;
    _baseNeedsRepair = false;
    _index = next;
    recoveredPreviousIndex = false;
    // Publication already succeeded: pin housekeeping must not report a failed save.
    // On failure the earlier union remains a conservative recovery root.
    try {
      if (_pinnedHashes.length != latest.length) await _writePin(latest);
    } catch (_) {}
    final newBase = _tail?.base;
    if (_sweepBases || oldBase != newBase) {
      try {
        await compactIndexBases(directory, {?oldBase, ?newBase});
        _sweepBases = oldBase != newBase;
      } on FileSystemException {
        // A published root stays successful; retry cleanup after the next commit.
        _sweepBases = true;
      }
    }
  }

  static Uint8List _fencePrevious(({Uint8List bytes, int version}) previous) {
    final wrapper =
        jsonDecode(utf8.decode(previous.bytes)) as Map<String, dynamic>;
    wrapper['version'] = previous.version;
    return utf8.encode(jsonEncode(wrapper));
  }

  /// Reclaims only objects unreachable from both committed generations.
  @override
  Future<int> compact() => _locked(directory, () async {
    _ensureOpen();
    final current = await _load(directory);
    if (current._token != _token) throw _maintenanceConflict;
    final retained = _index.values.map(physicalBlob).toSet();
    final bases = <String>{if (_tail != null) _tail!.base};
    final previous = File('${directory.path}/index.previous.json');
    if (await previous.exists()) {
      final state = await readFileIndex(
        await previous.readAsBytes(),
        directory.path,
        previous: true,
      );
      if (state.tail != null) bases.add(state.tail!.base);
      retained.addAll(state.index.values.map(physicalBlob));
    }
    await for (final entity in Directory(
      '${directory.path}/snapshot-pins',
    ).list()) {
      if (entity is! File || !entity.path.endsWith('.json')) {
        throw const FormatException('Snapshot protection requires recovery');
      }
      retained.addAll(_decodePin(await entity.readAsString()));
    }
    var removed = 0;
    await for (final entity in Directory('${directory.path}/blobs').list()) {
      if (entity is File && !retained.contains(entity.uri.pathSegments.last)) {
        await entity.delete();
        removed++;
      }
    }
    return removed + await compactIndexBases(directory, bases);
  });

  @override
  Future<void> close() => _mutateSnapshot(() async {
    if (_closed) return;
    await _derivedCache?.close();
    await _pin!.delete();
    _closed = true;
  });
}

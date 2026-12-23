import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;

import 'archive_digest_stub.dart'
    if (dart.library.js_interop) 'archive_digest_web.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';
import 'store_contract.dart';
export 'store_contract.dart';

String _digestWorker(Uint8List bytes) => sha256.convert(bytes).toString();

/// Dense-page manifests are commonly hundreds of KiB even for one new stroke.
/// Leave the input isolate free while hashing them; tiny blobs stay inline.
Future<String> contentDigest(Uint8List bytes) {
  if (bytes.length < 64 * 1024) return Future.value(_digestWorker(bytes));
  if (!kIsWeb) {
    return compute(_digestWorker, bytes, debugLabel: 'notes.storage.sha256');
  }
  return startArchiveDigest(bytes) ?? _cooperativeDigest(bytes);
}

Future<String> _cooperativeDigest(Uint8List bytes) async {
  Stream<Uint8List> slices() async* {
    final watch = Stopwatch()..start();
    for (var i = 0; i < bytes.length; i += 16384) {
      yield Uint8List.sublistView(bytes, i, (i + 16384).clamp(i, bytes.length));
      if (watch.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        watch.reset();
      }
    }
  }
  return (await sha256.bind(slices()).single).toString();
}

/// Deterministic implementation used by fault-injection and round-trip tests.
class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, Uint8List> records = {};
  bool failNextCommit = false;
  int commitCount = 0;
  int bytesWritten = 0;

  @override
  Future<Uint8List?> read(String key) async {
    final value = records[key];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<List<String>> keys() async => records.keys.toList();

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (failNextCommit) {
      failNextCommit = false;
      throw StateError('Simulated disk full before commit');
    }
    final staged = Map<String, Uint8List>.of(records);
    for (final key in deletes) {
      staged.remove(key);
    }
    for (final entry in writes.entries) {
      staged[entry.key] = Uint8List.fromList(entry.value);
    }
    records
      ..clear()
      ..addAll(staged);
    commitCount++;
    bytesWritten += writes.values.fold(0, (sum, bytes) => sum + bytes.length);
  }

  @override
  Future<void> close() async {}
}

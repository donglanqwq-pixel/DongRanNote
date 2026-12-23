import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'archive_digest_stub.dart'
    if (dart.library.js_interop) 'archive_digest_web.dart';

import 'derived_cache.dart';
import 'idle_page_scope.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

// Bound synchronous hashing work on browsers, including insecure contexts.
Future<String> _digest(String key, String version, Uint8List data) async {
  final prefix = utf8.encode(jsonEncode([key, version]));
  if (kIsWeb && !inIdlePageWork && data.length >= 64 * 1024) {
    final joined = Uint8List(prefix.length + data.length);
    joined.setRange(0, prefix.length, prefix);
    joined.setRange(prefix.length, joined.length, data);
    final native = startArchiveDigest(joined);
    if (native != null) return native;
  }
  final result = _DigestSink();
  final sink = sha256.startChunkedConversion(result);
  sink.add(prefix);
  final smallSlices = kIsWeb && inIdlePageWork;
  final chunk = smallSlices ? 16 * 1024 : 64 * 1024;
  final budget = Stopwatch()..start();
  for (var start = 0; start < data.length; start += chunk) {
    final end = start + chunk < data.length ? start + chunk : data.length;
    sink.add(Uint8List.sublistView(data, start, end));
    if (end < data.length &&
        (!smallSlices || budget.elapsedMicroseconds >= 1000)) {
      await yieldPageWork();
      if (!mayContinueIdleWork) throw const IdlePageWorkCancelled();
      budget.reset();
    }
  }
  sink.close();
  return result.value.toString();
}

Future<Uint8List?> encodeCacheEntry(
  String key,
  String version,
  Uint8List data,
) async {
  if (data.length > derivedCacheMaxEntryBytes) return null;
  List<int> headerFor(String digest) => utf8.encode(
    jsonEncode({'key': key, 'version': version, 'digest': digest}),
  );
  final headerSize = headerFor('0' * 64).length;
  final start = 4 + headerSize;
  if (headerSize > 64 * 1024 ||
      start + data.length > derivedCacheMaxEntryBytes) {
    return null;
  }
  // Stage directly into the final buffer. Its header is scratch space for
  // the bound key/version prefix until WebCrypto has consumed that view.
  if (inIdlePageWork) {
    await yieldPageWork();
    if (!mayContinueIdleWork) return null;
  }
  final bytes = Uint8List(start + data.length);
  final slice = Stopwatch()..start();
  for (var i = 0; i < data.length; i += 128 * 1024) {
    final end = (i + 128 * 1024).clamp(0, data.length);
    bytes.setRange(start + i, start + end, data, i);
    if (inIdlePageWork && slice.elapsedMicroseconds >= 1000) {
      await yieldPageWork();
      if (!mayContinueIdleWork) return null;
      slice.reset();
    }
  }
  Future<String>? hashing;
  if (kIsWeb && !inIdlePageWork && data.length >= 64 * 1024) {
    final prefix = utf8.encode(jsonEncode([key, version]));
    bytes.setRange(start - prefix.length, start, prefix);
    hashing = startArchiveDigest(
      Uint8List.sublistView(bytes, start - prefix.length),
    );
  }
  final digest =
      await (hashing ??
          _digest(key, version, Uint8List.sublistView(bytes, start)));
  if (!mayContinueIdleWork) return null;
  ByteData.sublistView(bytes).setUint32(0, headerSize);
  bytes.setRange(4, start, headerFor(digest));
  return bytes;
}

int cacheHeaderLength(Uint8List prefix) {
  final size = ByteData.sublistView(prefix).getUint32(0);
  if (size > 64 * 1024) throw const FormatException('Cache header too large');
  return size;
}

Map cacheHeader(Uint8List bytes) {
  final size = cacheHeaderLength(bytes);
  return jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 4, 4 + size)))
      as Map;
}

Future<Uint8List?> decodeCacheEntry(
  String key,
  String version,
  Uint8List bytes,
) async {
  if (bytes.length > derivedCacheMaxEntryBytes + 64 * 1024 + 4) return null;
  final header = cacheHeader(bytes);
  if (header['key'] != key || header['version'] != version) return null;
  final data = Uint8List.sublistView(bytes, 4 + cacheHeaderLength(bytes));
  if (data.length > derivedCacheMaxEntryBytes ||
      await _digest(key, version, data) != header['digest']) {
    return null;
  }
  return Uint8List.fromList(data);
}

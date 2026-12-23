import 'dart:convert';
import 'dart:typed_data';

import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

/// Disposable binary copies of immutable records, never an authoritative format.
class PageReadPack {
  static const maxBytes = 32 * 1024 * 1024;
  static const _header = [68, 78, 82, 80, 1];

  static Future<Uint8List> encode(
    Map<String, Uint8List> records,
    bool Function() shouldContinue,
  ) async {
    final watch = Stopwatch()..start();
    final names = <List<int>>[];
    var length = 9;
    for (final entry in records.entries) {
      final name = utf8.encode(entry.key);
      length += 6 + name.length + entry.value.length;
      if (name.length > 65535 || length > maxBytes) {
        throw const PageReadPackTooLarge();
      }
      names.add(name);
      if (!shouldContinue()) throw const PageReadPackCancelled();
      if (watch.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        if (!shouldContinue()) throw const PageReadPackCancelled();
        watch.reset();
      }
    }
    final bytes = Uint8List(length)..setRange(0, 5, _header);
    final data = ByteData.sublistView(bytes)..setUint32(5, records.length);
    var offset = 9, index = 0;
    for (final entry in records.entries) {
      if (!shouldContinue()) throw const PageReadPackCancelled();
      final name = names[index++];
      data.setUint16(offset, name.length);
      data.setUint32(offset + 2, entry.value.length);
      offset += 6;
      bytes.setRange(offset, offset + name.length, name);
      offset += name.length;
      for (var start = 0; start < entry.value.length; start += 65536) {
        final end = (start + 65536).clamp(start, entry.value.length);
        bytes.setRange(offset + start, offset + end, entry.value, start);
        if (watch.elapsedMicroseconds >= 2000) {
          await yieldPageWork();
          if (!shouldContinue()) throw const PageReadPackCancelled();
          watch.reset();
        }
      }
      offset += entry.value.length;
    }
    return bytes;
  }

  static Future<Map<String, Uint8List>> decode(
    Uint8List bytes, {
    bool Function()? shouldContinue,
  }) async {
    if (bytes.length < 9 || bytes.length > maxBytes) {
      throw const FormatException('Invalid page read pack size');
    }
    for (var i = 0; i < _header.length; i++) {
      if (bytes[i] != _header[i]) {
        throw const FormatException('Invalid page read pack version');
      }
    }
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(5);
    if (count > (bytes.length - 9) ~/ 7) {
      throw const FormatException('Invalid page read pack count');
    }
    final records = <String, Uint8List>{};
    var offset = 9;
    final watch = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      if (shouldContinue != null && !shouldContinue()) {
        throw const PageReadPackCancelled();
      }
      if (offset + 6 > bytes.length) {
        throw const FormatException('Truncated page read pack');
      }
      final nameLength = data.getUint16(offset);
      final length = data.getUint32(offset + 2);
      offset += 6;
      if (nameLength == 0 || offset + nameLength + length > bytes.length) {
        throw const FormatException('Invalid page read pack entry');
      }
      final name = utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + nameLength),
      );
      offset += nameLength;
      if (records.containsKey(name)) {
        throw const FormatException('Duplicate page read pack entry');
      }
      records[name] = Uint8List.sublistView(bytes, offset, offset + length);
      offset += length;
      if (watch.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        watch.reset();
      }
    }
    if (offset != bytes.length) {
      throw const FormatException('Trailing page read pack data');
    }
    return records;
  }
}

class PageReadPackCancelled implements Exception {
  const PageReadPackCancelled();
}

class PageReadPackTooLarge implements Exception {
  const PageReadPackTooLarge();
}

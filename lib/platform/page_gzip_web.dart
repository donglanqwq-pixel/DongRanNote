import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../data/bounded_byte_reader.dart';

/// Native browser streaming decompression, never synchronous Dart inflate.
/// Capability/construction failures stay explicit; no blocking fallback.
Future<Uint8List> inflateWebPage(
  Uint8List bytes,
  int expectedLength,
  int maxLength,
) async {
  try {
    final decompressor = web.DecompressionStream('gzip');
    final input = web.Blob([bytes.toJS].toJS).stream();
    final output = input.pipeThrough(
      web.ReadableWritablePair(
        readable: decompressor.readable,
        writable: decompressor.writable,
      ),
    );
    final active = web.ReadableStreamDefaultReader(output);
    return await readBoundedBytes(
      expectedLength: expectedLength,
      maxLength: maxLength,
      read: () async {
        final result = await active.read().toDart;
        if (result.done) return null;
        return (result.value as JSUint8Array).toDart;
      },
      cancel: () async {
        await active.cancel().toDart;
      },
      release: () {
        active.releaseLock();
      },
    );
  } catch (_) {
    throw const FormatException('浏览器无法安全解压此页面，请使用原生应用打开；原始数据未修改');
  }
}

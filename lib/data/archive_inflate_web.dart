import 'dart:js_interop';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:web/web.dart' as web;

@JS()
extension type _ChunkSource._(JSObject _) implements JSObject {
  external factory _ChunkSource({required JSFunction pull});
}

const _compressedPullBytes = 8 * 1024;

Future<Uint8List>? startArchiveInflate(
  Uint8List compressed,
  int size,
  int crc,
) {
  final web.DecompressionStream inflater;
  try {
    inflater = web.DecompressionStream('deflate-raw');
  } catch (_) {
    // Engines without raw DEFLATE retain the verified Dart decoder.
    return null;
  }
  return _read(inflater, compressed, size, crc);
}

Future<Uint8List> _read(
  web.DecompressionStream inflater,
  Uint8List input,
  int size,
  int expectedCrc,
) async {
  var pos = 0;
  // Bound the compressed bytes handed to the inflater in a single pull.
  // A lying output size must not cause the entire expansion to be buffered.
  final source = web.ReadableStream(
    _ChunkSource(
      pull: ((web.ReadableStreamDefaultController controller) {
        if (pos == input.length) {
          controller.close();
          return;
        }
        final end = (pos + _compressedPullBytes).clamp(0, input.length);
        controller.enqueue(Uint8List.sublistView(input, pos, end).toJS);
        pos = end;
      }).toJS,
    ),
  );
  final reader = web.ReadableStreamDefaultReader(
    source.pipeThrough(
      web.ReadableWritablePair(
        readable: inflater.readable,
        writable: inflater.writable,
      ),
    ),
  );
  final result = Uint8List(size);
  var offset = 0, crc = 0;
  try {
    while (true) {
      final next = await reader.read().toDart;
      if (next.done) break;
      final chunk = (next.value as JSUint8Array).toDart;
      if (chunk.length > size - offset) {
        await reader.cancel().toDart;
        throw const FormatException('归档条目超出声明长度');
      }
      result.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
      crc = getCrc32(chunk, crc);
    }
    if (offset != size || crc != expectedCrc) {
      throw const FormatException('归档条目长度或 CRC 校验失败');
    }
    return result;
  } finally {
    reader.releaseLock();
  }
}

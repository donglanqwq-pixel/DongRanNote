import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'library_timeline.dart';

const _nativeDeflateMinBytes = 64 * 1024;
const _workerDeflateMinBytes = 512 * 1024;
const _workerStartupBudget = Duration(seconds: 2);

Future<Uint8List>? startArchiveDeflate(Uint8List data) {
  if (data.length < _nativeDeflateMinBytes) return null;
  final web.CompressionStream compressor;
  try {
    compressor = web.CompressionStream('deflate-raw');
  } catch (_) {
    // Engines without raw DEFLATE retain the Dart encoder.
    return null;
  }
  final blob = web.Blob([data.toJS].toJS);
  return data.length < _workerDeflateMinBytes
      ? _compress(compressor, blob)
      : _compressLarge(compressor, blob);
}

Future<Uint8List> _compress(
  web.CompressionStream compressor,
  web.Blob blob,
) async {
  final stream = blob.stream().pipeThrough(
    web.ReadableWritablePair(
      readable: compressor.readable,
      writable: compressor.writable,
    ),
  );
  final buffer = await web.Response(stream).arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

Future<Uint8List> _compressLarge(
  web.CompressionStream compressor,
  web.Blob blob,
) async {
  final workerResult = await _compressInWorker(blob);
  if (workerResult != null) return workerResult;
  markLibraryPhase('export.deflate.worker.unavailable');
  return _compress(compressor, blob);
}

/// Null means the optional worker was unavailable before receiving the data.
/// After admission, errors fail the export rather than wrapping bad output.
Future<Uint8List?> _compressInWorker(web.Blob blob) async {
  final web.Worker worker;
  try {
    worker = web.Worker('archive_deflate_worker.js'.toJS);
  } catch (_) {
    return null;
  }
  final finished = Completer<Uint8List?>();
  var admitted = false;
  final startup = Timer(_workerStartupBudget, () {
    if (!finished.isCompleted) finished.complete(null);
  });
  void onTransportError() {
    if (finished.isCompleted) return;
    if (admitted) {
      finished.completeError(StateError('后台归档压缩中断'));
    } else {
      finished.complete(null);
    }
  }

  worker.onmessage = ((web.MessageEvent event) {
    if (finished.isCompleted) return;
    final reply = event.data;
    if (!admitted) {
      if (reply == null ||
          !reply.isA<JSString>() ||
          (reply as JSString).toDart != 'ready') {
        finished.complete(null);
        return;
      }
      startup.cancel();
      try {
        // Blob structured cloning does not detach the source. Its bytes are
        // still needed for the archive checksum and store-only ratio checks.
        worker.postMessage(blob);
      } catch (_) {
        finished.complete(null);
        return;
      }
      admitted = true;
      markLibraryPhase('export.deflate.worker.begin');
    } else if (reply != null && reply.isA<JSArrayBuffer>()) {
      finished.complete((reply as JSArrayBuffer).toDart.asUint8List());
    } else {
      finished.completeError(StateError('后台归档压缩失败'));
    }
  }).toJS;
  worker.onerror = ((web.Event event) {
    event.preventDefault();
    onTransportError();
  }).toJS;
  worker.onmessageerror = ((web.Event _) => onTransportError()).toJS;
  try {
    return await finished.future;
  } finally {
    startup.cancel();
    worker.terminate();
  }
}

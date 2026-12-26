import 'dart:typed_data';

import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

/// Compare the exact stored bytes without copying them or monopolising a frame.
/// Offsets are relative to the supplied views, not their backing buffers.
Future<bool> sameSyncBytes(Uint8List a, Uint8List b) async {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  final slice = Stopwatch()..start();
  final aligned = (a.offsetInBytes | b.offsetInBytes) % 4 == 0;
  final words = aligned ? a.length ~/ 4 : 0;
  if (words > 0) {
    final left = a.buffer.asUint32List(a.offsetInBytes, words);
    final right = b.buffer.asUint32List(b.offsetInBytes, words);
    for (var i = 0; i < words; i++) {
      if (left[i] != right[i]) return false;
      if ((i & 0xffff) == 0xffff && slice.elapsedMicroseconds >= 2000) {
        await yieldPageWork();
        slice.reset();
      }
    }
  }
  // Byte tail, or the entire range for unaligned slices.
  for (var i = words * 4; i < a.length; i++) {
    if (a[i] != b[i]) return false;
    if ((i & 0xffff) == 0xffff && slice.elapsedMicroseconds >= 2000) {
      await yieldPageWork();
      slice.reset();
    }
  }
  return true;
}

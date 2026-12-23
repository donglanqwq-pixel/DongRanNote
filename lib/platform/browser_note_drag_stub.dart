import 'dart:typed_data';
import 'dart:ui';

import 'browser_note_drag_types.dart';

class BrowserNoteDragImplementation {
  BrowserNoteDragImplementation({
    required BrowserNoteDragSource? Function(Offset) sourceAt,
    required bool Function(String, Offset, bool) targetAt,
    required VoidCallback onEnd,
  });
  void cacheImage(Object id, Uint8List png, Size size) {}
  void removeImage(Object id) {}
  void cancel() {}
  void dispose() {}
}

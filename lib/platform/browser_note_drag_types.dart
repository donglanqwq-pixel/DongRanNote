import 'dart:ui';
import 'dart:typed_data';

class DragFileOffer {
  const DragFileOffer(
    this.name,
    this.mime,
    this.revision,
    this.read, {
    this.prefetch,
  });
  final String name, mime;
  final Object revision;
  final Future<Uint8List?> Function() read;
  final Future<Uint8List?> Function(bool Function() shouldContinue)? prefetch;
}

class BrowserNoteDragSource {
  BrowserNoteDragSource(
    this.id,
    this.hotspot,
    this.onStart, {
    this.imageKey,
    this.file,
    this.text,
    this.hold = Duration.zero,
  });
  final Object? imageKey;
  final DragFileOffer? file;
  final String? text;
  final Duration hold;
  final String id;
  final Offset hotspot;
  final VoidCallback onStart;
}

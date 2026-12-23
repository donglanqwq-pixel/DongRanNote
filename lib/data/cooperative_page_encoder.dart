import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';

/// Web compute() shares the UI event loop. Yield between small groups of
/// samples instead of building and encoding a whole page in one synchronous
/// turn. Models are immutable; no live editor state is read across a yield.
/// JSON field order and values stay identical to NotePage.toJson().
Future<Map<String, Uint8List>> encodePagesCooperatively(
  List<NotePage> pages, {
  Future<void> Function()? yieldControl,
}) async {
  final snapshot = List<NotePage>.of(pages);
  final result = <String, Uint8List>{};
  final watch = Stopwatch()..start();
  var work = 0;
  bool getCheckpoint() => ++work >= 2048 || watch.elapsedMicroseconds >= 4000;
  Future<void> checkpoint(void Function() flush) async {
    flush();
    work = 0;
    await (yieldControl?.call() ?? Future<void>.delayed(Duration.zero));
    watch.reset();
  }

  for (final page in snapshot) {
    final bytes = BytesBuilder(copy: false);
    final buffer = StringBuffer();
    void emit(Object? value) => buffer.write(jsonEncode(value));
    void raw(String text) => buffer.write(text);
    void flush() {
      if (buffer.isEmpty) return;
      bytes.add(utf8.encode(buffer.toString()));
      buffer.clear();
    }

    raw('{');
    var firstField = true;
    for (final field in page.copyWith(objects: const []).toJson().entries) {
      if (!firstField) raw(',');
      firstField = false;
      emit(field.key);
      raw(':');
      if (field.key != 'objects') {
        emit(field.value);
        continue;
      }
      raw('[');
      for (var i = 0; i < page.objects.length; i++) {
        if (i > 0) raw(',');
        final object = page.objects[i];
        raw('{');
        var firstProperty = true;
        for (final property
            in object
                .copyWith(points: const [], inkCompacted: object.inkCompacted)
                .toJson()
                .entries) {
          if (!firstProperty) raw(',');
          firstProperty = false;
          emit(property.key);
          raw(':');
          if (property.key != 'points') {
            emit(property.value);
            continue;
          }
          raw('[');
          for (var j = 0; j < object.points.length; j++) {
            if (j > 0) raw(',');
            emit(object.points[j].toJson());
            if (getCheckpoint()) await checkpoint(flush);
          }
          raw(']');
        }
        raw('}');
        if (getCheckpoint()) await checkpoint(flush);
      }
      raw(']');
    }
    raw('}');
    flush();
    result[page.id] = bytes.takeBytes();
    if (getCheckpoint()) await checkpoint(flush);
  }
  return result;
}

import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';

/// A bounded sequence of UTF-8 chunks. Save, exchange and archive writers use
/// the same field order as the ordinary model serializer. Only the caller knows
/// whether to pause, abort, or enforce a byte budget between chunks.
Iterable<List<int>> pageJsonChunks(
  NotePage page, {
  void Function(NoteObject object, Map<String, dynamic> json)? validateAndIndex,
}) {
  const maxSamples = 128;
  final encoder = JsonUtf8Encoder();
  List<int> arrayContents(List<Object?> values) {
    final bytes = encoder.convert(values);
    return bytes is Uint8List
        ? Uint8List.sublistView(bytes, 1, bytes.length - 1)
        : bytes.sublist(1, bytes.length - 1);
  }

  Iterable<List<int>> samples(NoteObject object) sync* {
    final points = object.points;
    for (var i = 0; i < points.length; i += maxSamples) {
      final end = (i + maxSamples).clamp(0, points.length);
      final batch = [for (var j = i; j < end; j++) points[j].toJson()];
      if (validateAndIndex != null) {
        for (final point in batch) {
          InkPoint.fromJson(point);
        }
      }
      if (i > 0) yield const [44]; // comma between batches
      yield arrayContents(batch);
    }
  }

  Iterable<List<int>> objects() sync* {
    var i = 0;
    while (i < page.storedObjects.length) {
      if (i > 0) yield const [44];
      final first = page.storedObjects[i];
      if (first.points.length > maxSamples) {
        final fields = first.toJsonFields(points: const []);
        validateAndIndex?.call(first, fields);
        yield* _streamArray(fields, 'points', samples(first));
        i++;
        continue;
      }
      final batch = <Map<String, dynamic>>[];
      var count = 0;
      while (i < page.storedObjects.length && batch.length < 16) {
        final object = page.storedObjects[i];
        count += object.points.length;
        if (count > maxSamples) break;
        final json = object.toJson();
        validateAndIndex?.call(object, json);
        batch.add(json);
        i++;
      }
      yield arrayContents(batch);
    }
  }

  return _streamArray(
    page.toJsonFields(objects: const []),
    'objects',
    objects(),
  );
}

/// Keep the array in its declared position: exchange versions are byte-based.
Iterable<List<int>> _streamArray(
  Map<String, dynamic> fields,
  String key,
  Iterable<List<int>> contents,
) sync* {
  final buffer = StringBuffer('{');
  var first = true;
  for (final field in fields.entries) {
    if (!first) buffer.write(',');
    first = false;
    buffer.write(jsonEncode(field.key));
    buffer.write(':');
    if (field.key == key) {
      if (field.value is Map) {
        buffer.write(
          '{"paper":${jsonEncode((field.value as Map)['paper'])},"items":',
        );
      }
      buffer.write('[');
      yield utf8.encode(buffer.toString());
      yield* contents;
      buffer.clear();
      buffer.write(']');
      if (field.value is Map) buffer.write('}');
    } else {
      buffer.write(jsonEncode(field.value));
    }
  }
  buffer.write('}');
  yield utf8.encode(buffer.toString());
}

Future<Map<String, Uint8List>> encodePagesCooperatively(
  List<NotePage> pages, {
  Future<void> Function()? yieldControl,
}) async {
  final result = <String, Uint8List>{};
  final watch = Stopwatch()..start();
  var chunks = 0;
  for (final page in List.of(pages)) {
    final bytes = BytesBuilder(copy: false);
    for (final chunk in pageJsonChunks(page)) {
      bytes.add(chunk);
      if (++chunks >= 16 || watch.elapsedMicroseconds >= 4000) {
        await (yieldControl?.call() ?? Future<void>.delayed(Duration.zero));
        watch.reset();
        chunks = 0;
      }
    }
    result[page.id] = bytes.takeBytes();
  }
  return result;
}

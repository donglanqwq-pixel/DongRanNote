import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

NoteObject stroke(int i, {BrushKind kind = BrushKind.fountain}) =>
    createInkStroke(
      [
        InkPoint(2, 2, pressure: .3, tilt: .1),
        InkPoint(10, 12, pressure: .8, tilt: .8),
        InkPoint(24, 8, pressure: .5, tilt: .5),
      ],
      BrushPreset(kind: kind, opacity: .6),
      id: 'ink-$i',
    );

void drawPass(
  InkRenderCache cache,
  List<NoteObject> strokes, {
  String page = 'page',
}) {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  cache.retainPage(page, strokes);
  for (final object in strokes) {
    cache.paint(canvas, object, pageId: page);
  }
  recorder.endRecording().dispose();
}

Future<List<int>> pixels(NoteObject object, InkRenderCache? cache) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  if (cache == null) {
    paintInk(canvas, object);
  } else {
    cache.paint(canvas, object, pageId: 'pixels');
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(40, 40);
  final bytes = await image.toByteData();
  final result = bytes!.buffer.asUint8List().toList();
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [512, 513, 1000]) {
    test('$count strokes retain 512 hits instead of sequential LRU thrash', () {
      final cache = InkRenderCache();
      final strokes = List.generate(count, stroke);
      drawPass(cache, strokes);
      expect(cache.entryCount, 512);
      for (var pass = 1; pass <= 3; pass++) {
        final oldHits = cache.hits;
        final oldMisses = cache.misses;
        drawPass(cache, strokes);
        expect(cache.hits - oldHits, 512);
        expect(cache.misses - oldMisses, count - 512);
        expect(cache.entryCount, lessThanOrEqualTo(cache.capacity));
      }
      cache.dispose();
      expect(cache.entryCount, 0);
    });
  }
  test('deletion frees admission; edit invalidates; other page survives', () {
    final cache = InkRenderCache(capacity: 2);
    final a = stroke(1), b = stroke(2), c = stroke(3);
    drawPass(cache, [a], page: 'a');
    drawPass(cache, [b], page: 'b');
    cache.retainPage('a', []);
    expect(cache.entryCount, 1);
    drawPass(cache, [c], page: 'a');
    final before = cache.hits;
    drawPass(cache, [b], page: 'b');
    expect(cache.hits, before + 1);
    final misses = cache.misses;
    drawPass(cache, [b.copyWith(color: 0xff00ff00)], page: 'b');
    expect(cache.misses, misses + 1);
    expect(cache.entryCount, 2);
    cache.clear();
    drawPass(cache, [a]);
    expect(cache.entryCount, 1);
    cache.dispose();
  });
  test(
    'cached, bypassed and modified paths have direct-render pixels',
    () async {
      for (final kind in BrushKind.values) {
        final cache = InkRenderCache(capacity: 1);
        final a = stroke(1, kind: kind), b = stroke(2, kind: kind);
        expect(await pixels(a, cache), await pixels(a, null));
        expect(await pixels(a, cache), await pixels(a, null));
        expect(await pixels(b, cache), await pixels(b, null));
        final changed = a.copyWith(color: 0xff2244aa, opacity: .4);
        expect(await pixels(changed, cache), await pixels(changed, null));
        expect(cache.entryCount, 1);
        cache.dispose();
      }
    },
  );
  test('zero capacity bypasses; negative capacity rejects', () {
    expect(() => InkRenderCache(capacity: -1), throwsArgumentError);
    final cache = InkRenderCache(capacity: 0);
    drawPass(cache, [stroke(1)]);
    expect(cache.entryCount, 0);
    expect(cache.bypasses, 1);
    cache.dispose();
  });
}

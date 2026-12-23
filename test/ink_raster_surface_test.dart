import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;

void main() {
  testWidgets(
    'batched surfaces isolate colors and stay charged until last owner',
    (t) async {
      final cache = InkRasterCache(maxBytes: 240000);
      void draw(ui.Canvas canvas, int i) => cache.paint(
        canvas,
        key: i,
        size: const ui.Size(40, 30),
        pixelScale: 1,
        rotation: 0,
        viewport: const ui.Rect.fromLTWH(0, 0, 40, 30),
        draw: (c) => c.drawColor(
          i.isEven ? const ui.Color(0x80ff0000) : const ui.Color(0x800000ff),
          ui.BlendMode.src,
        ),
      );
      final r = ui.PictureRecorder();
      final canvas = ui.Canvas(r);
      for (var i = 0; i < 8; i++) {
        draw(canvas, i);
      }
      r.endRecording().dispose();
      await drain(t, cache);
      expect(cache.entryCount, 8);
      final charged = cache.bytes;
      for (var i = 0; i < 8; i++) {
        final recorder = ui.PictureRecorder();
        draw(ui.Canvas(recorder), i);
        final picture = recorder.endRecording();
        await t.runAsync(() async {
          final image = await picture.toImage(40, 30);
          try {
            final bytes = (await image.toByteData())!.buffer.asUint8List();
            for (final point in [(0, 0), (20, 15), (39, 29)]) {
              final index = (point.$2 * 40 + point.$1) * 4;
              expect(bytes[index + 3], 128);
              expect(bytes[index + (i.isEven ? 0 : 2)], 128);
              expect(bytes[index + (i.isEven ? 2 : 0)], 0);
            }
          } finally {
            image.dispose();
            picture.dispose();
          }
        });
      }
      for (var i = 0; i < 7; i++) {
        cache.release(i);
        expect(
          cache.bytes,
          charged,
          reason: 'remaining member retains entire GPU allocation',
        );
      }
      cache.release(7);
      expect(cache.bytes, 0);
      cache.dispose();
    },
  );
  testWidgets('offscreen surface pressure admits the newly visible region', (
    t,
  ) async {
    final cache = InkRasterCache(maxBytes: 240000);
    final owner = Object();
    for (var group = 0; group < 6; group++) {
      final keys = {for (var i = 0; i < 8; i++) group * 8 + i};
      cache.retainVisible(owner, keys);
      final recorder = ui.PictureRecorder();
      final c = ui.Canvas(recorder);
      for (final key in keys) {
        cache.paint(
          c,
          key: key,
          size: const ui.Size(40, 30),
          pixelScale: 1,
          rotation: 0,
          viewport: const ui.Rect.fromLTWH(0, 0, 40, 30),
          draw: (canvas) =>
              canvas.drawColor(const ui.Color(0x80ff0000), ui.BlendMode.src),
        );
      }
      recorder.endRecording().dispose();
      await drain(t, cache);
      for (final key in keys) {
        expect(cache.contains(key), true);
      }
      expect(
        cache.bytes + cache.reservedBytes,
        lessThanOrEqualTo(cache.maxBytes),
      );
    }
    expect(cache.contains(0), false);
    cache.dispose();
  });
  testWidgets(
    'publication listener can release first member without invalidating siblings',
    (t) async {
      final cache = InkRasterCache();
      var notified = 0;
      var siblingsPublished = false;
      cache.changesFor(0).addListener(() {
        siblingsPublished = cache.contains(1);
        cache.release(0);
        notified++;
      });
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      for (var i = 0; i < 2; i++) {
        cache.paint(
          canvas,
          key: i,
          size: const ui.Size(40, 30),
          pixelScale: 1,
          rotation: 0,
          viewport: const ui.Rect.fromLTWH(0, 0, 40, 30),
          draw: (c) =>
              c.drawColor(const ui.Color(0x80ff0000), ui.BlendMode.src),
        );
      }
      recorder.endRecording().dispose();
      await drain(t, cache);
      expect(notified, 1);
      expect(
        siblingsPublished,
        true,
        reason: 'all members publish before callbacks',
      );
      expect(cache.contains(0), false);
      expect(cache.contains(1), true);
      cache.release(1);
      expect(cache.bytes, 0);
      cache.dispose();
    },
  );
}

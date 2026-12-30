import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;

void main() {
  testWidgets(
    'a re-used key cannot publish the previous owner’s pending pixels',
    (tester) async {
      final cache = InkRasterCache();
      addTearDown(cache.dispose);
      final started = Completer<void>();
      final release = Completer<void>();
      void demand(double density, {InkRasterPreparation? prepare}) {
        cache.requestVisible(
          key: 'reused',
          size: const ui.Size(20, 20),
          pixelScale: density,
          paperPixelScale: density,
          viewport: const ui.Rect.fromLTWH(0, 0, 20, 20),
          settled: true,
          draw: (canvas) =>
              canvas.drawColor(const ui.Color(0xff000000), ui.BlendMode.src),
          prepareVector: prepare,
        );
      }

      demand(
        2,
        prepare: (region, report) async {
          started.complete();
          await release.future;
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder);
          return recorder.endRecording();
        },
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(started.isCompleted, isTrue);
      cache.release('reused');
      demand(1);
      release.complete();
      await drain(tester, cache);
      expect(cache.builds, 1);
      expect(cache.pixelScaleFor('reused'), 1);
      expect(cache.paperPixelScaleFor('reused'), 1);
    },
  );

  testWidgets(
    'unchanged visibility and pixel-free releases do not retry blocked density',
    (tester) async {
      final cache = InkRasterCache(maxBytes: 64 * 1024);
      addTearDown(cache.dispose);
      final owner = Object();
      cache.retainVisible(owner, {'ink'});
      void request(double density) => cache.requestVisible(
        key: 'ink',
        size: const ui.Size(40, 30),
        pixelScale: density,
        paperPixelScale: density,
        viewport: const ui.Rect.fromLTWH(0, 0, 40, 30),
        settled: true,
        draw: (canvas) =>
            canvas.drawColor(const ui.Color(0x80604020), ui.BlendMode.src),
      );

      request(8);
      await drain(tester, cache);
      final generation = cache.generationFor('ink');
      expect(generation, isNotNull);
      expect(cache.pixelScaleFor('ink'), lessThan(8));
      expect(cache.unfinishedVisibleCount, 1);

      // These occur every viewport build and on retained-group cleanup. They
      // change neither the desired density nor the available surface budget.
      for (var i = 0; i < 20; i++) {
        cache.retainVisible(owner, {'ink'});
        cache.release(('pixel-free-group', i));
        expect(cache.pendingCount, 0);
      }
      expect(cache.generationFor('ink'), generation);
      expect(cache.unfinishedVisibleCount, 1);

      // Stable visibility must still accept a fresh demand, including a density
      // that fits the budget and can finish without another gesture or build.
      request(1);
      await drain(tester, cache);
      expect(cache.unfinishedVisibleCount, 0);
      expect(cache.covers('ink', const ui.Rect.fromLTWH(0, 0, 40, 30)), true);
    },
  );
}

import 'support/test_view.dart';

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;
import 'retained_paper_paint_test.dart' show PaperHarness, strokes;

class _DemandCounter extends InkRasterCache {
  final demands = <({Object key, double scale, bool settled, bool prefetch})>[];

  @override
  void requestVisible({
    required Object key,
    required ui.Size size,
    ui.Offset origin = ui.Offset.zero,
    required double pixelScale,
    required double paperPixelScale,
    required ui.Rect viewport,
    required bool settled,
    required void Function(ui.Canvas) draw,
    InkRasterPreparation? prepareVector,
    bool prefetch = false,
  }) {
    demands.add((
      key: key,
      scale: pixelScale,
      settled: settled,
      prefetch: prefetch,
    ));
    super.requestVisible(
      key: key,
      size: size,
      origin: origin,
      pixelScale: pixelScale,
      paperPixelScale: paperPixelScale,
      viewport: viewport,
      settled: settled,
      draw: draw,
      prepareVector: prepareVector,
      prefetch: prefetch,
    );
  }
}

void main() {
  for (final explicitViewport in [false, true]) {
    testWidgets(
      'retained viewport registers once per leaf and build, not paint (explicit=$explicitViewport)',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final media = MediaService(repo);
        final h = PaperHarness(media), raster = _DemandCounter();
        tester.useView(const Size(320, 240));
        final page = NotePage(
          id: 'once',
          width: 320,
          height: 240,
          objects: strokes(BrushKind.ballpoint, 3),
        );
        Future<void> show(double scale, {bool settled = false}) => h.show(
          tester,
          page,
          rasterCache: raster,
          rasterViewport: explicitViewport
              ? const Rect.fromLTWH(0, 0, 320, 240)
              : null,
          pixelScale: scale,
          canRasterize: settled,
          refineDuringMotion: true,
        );
        try {
          await show(1);
          expect(raster.demands.length, 3);
          final keys = raster.demands.map((d) => d.key).toSet();
          expect(keys.length, 3);
          await drain(tester, raster);
          // Publication repaints the retained layer, not its demand or scheduler.
          expect(raster.demands.length, 3);
          expect(raster.entryCount, 3);

          final previousHits = raster.hits;
          await show(1);
          expect(
            raster.demands.length,
            3,
            reason: 'complete images need no new work',
          );
          await show(2);
          // A sharper request alone must not replay the old image into the
          // same retained layer. Its publication will trigger the actual paint.
          expect(raster.hits, previousHits);
          expect(raster.demands.length, 6);
          expect(
            raster.demands.skip(3).every((d) => d.scale == 2 && !d.settled),
            true,
          );
          await drain(tester, raster);
          expect(raster.demands.length, 6);
          expect(keys.every((key) => raster.pixelScaleFor(key)! > 1), true);
          expect(raster.hits, greaterThan(previousHits));

          // Final exact density is accepted even if retained pixels need no repaint.
          await show(2.1, settled: true);
          expect(raster.demands.length, 9);
          expect(raster.demands.skip(6).every((d) => d.settled), true);
          await drain(tester, raster);
          expect(raster.demands.length, 9);
          expect(raster.unfinishedVisibleCount, 0);
          expect(
            keys.every((key) => raster.pixelScaleFor(key)! >= 2.1 / 1.01),
            true,
          );
          expect(raster.failures, 0);
        } finally {
          await tester.pumpWidget(const SizedBox());
          raster.dispose();
          h.cache.dispose();
          media.dispose();
          await repo.close();
        }
      },
    );
  }
}

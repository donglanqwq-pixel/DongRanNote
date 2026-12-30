import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('oversized upgrade keeps the usable previous raster', (
    tester,
  ) async {
    final cache = InkRasterCache();
    final r = ui.PictureRecorder();
    final c = ui.Canvas(r);
    var draws = 0;
    bool paint(double scale) => cache.paint(
      c,
      key: 'run',
      size: const ui.Size(800, 800),
      pixelScale: scale,
      rotation: 0,
      draw: (c) {
        draws++;
        c.drawCircle(const ui.Offset(30, 30), 10, ui.Paint());
      },
    );
    expect(paint(1), true);
    expect(
      cache.builds,
      0,
      reason: 'painting never synchronously creates pixels',
    );
    await drain(tester, cache);
    final originalGeneration = cache.generationFor('run');
    final originalScale = cache.pixelScaleFor('run')!;
    final beforeUpgradeDraws = draws;
    expect(paint(12), true);
    expect(cache.contains('run'), true);
    expect(cache.generationFor('run'), originalGeneration);
    expect(
      draws,
      beforeUpgradeDraws,
      reason:
          'the usable image covers refinement without another vector replay',
    );
    await drain(tester, cache);
    expect(cache.contains('run'), true);
    expect(cache.pixelScaleFor('run'), greaterThanOrEqualTo(originalScale));
    expect(
      cache.bytes + cache.reservedBytes,
      lessThanOrEqualTo(cache.maxBytes),
    );
    r.endRecording().dispose();
    cache.dispose();
  });
  testWidgets('view rotation alone does not regenerate source pixels', (
    tester,
  ) async {
    final cache = InkRasterCache();
    final r = ui.PictureRecorder();
    final c = ui.Canvas(r);
    for (var i = 0; i < 20; i++) {
      cache.paint(
        c,
        key: 'run',
        size: const ui.Size(100, 100),
        pixelScale: 1,
        rotation: i * .02,
        draw: (c) => c.drawCircle(const ui.Offset(30, 30), 10, ui.Paint()),
      );
      await drain(tester, cache);
    }
    expect(cache.builds, 1);
    r.endRecording().dispose();
    cache.dispose();
  });
}

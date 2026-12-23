import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('oversized upgrade keeps the usable previous raster', () {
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
    expect(paint(12), true);
    expect(cache.contains('run'), true);
    expect(draws, 1);
    r.endRecording().dispose();
    cache.dispose();
  });
  test('view rotation alone does not regenerate source pixels', () {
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
    }
    expect(cache.builds, 1);
    r.endRecording().dispose();
    cache.dispose();
  });
}

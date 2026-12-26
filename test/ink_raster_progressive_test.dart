import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

Future<void> drain(WidgetTester tester, InkRasterCache cache) async {
  for (var i = 0; i < 100 && cache.pendingCount > 0; i++) {
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    expect(
      cache.bytes + cache.reservedBytes,
      lessThanOrEqualTo(cache.maxBytes),
    );
  }
  expect(cache.pendingCount, 0);
  expect(cache.failures, 0);
}

void grid(ui.Canvas c) {
  final p = ui.Paint()
    ..color = const ui.Color(0x99253849)
    ..strokeWidth = .35;
  for (var i = 0; i < 800; i++) {
    c.drawLine(ui.Offset(i * 2.0, 0), ui.Offset(i * 2.0 + 100, 1600), p);
  }
}

Future<img.Image> imageOf(WidgetTester t, ui.Picture picture) async =>
    (await t.runAsync(() async {
      final image = await picture.toImage(384, 384);
      try {
        final b = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return img.Image.fromBytes(
          width: 384,
          height: 384,
          bytes: b.buffer,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
      } finally {
        image.dispose();
        picture.dispose();
      }
    }))!;
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('visible region refines while gesture remains held', (t) async {
    final cache = InkRasterCache(maxBytes: 8 * 1024 * 1024);
    ui.Picture paint(double scale, ui.Rect view, {bool direct = false}) {
      final recorder = ui.PictureRecorder();
      final c = ui.Canvas(recorder);
      c.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
      c.scale(12);
      c.translate(-320, -320);
      if (direct) {
        grid(c);
      } else {
        cache.paint(
          c,
          key: 'run',
          size: const ui.Size(1600, 1600),
          pixelScale: scale,
          rotation: 0,
          viewport: view,
          canRasterize: false,
          refineDuringMotion: true,
          draw: grid,
        );
      }
      return recorder.endRecording();
    }

    paint(.5, const ui.Rect.fromLTWH(0, 0, 1600, 1600)).dispose();
    await drain(t, cache);
    final coarseScale = cache.pixelScaleFor('run')!;
    final view = const ui.Rect.fromLTWH(320, 320, 32, 32);
    final before = await imageOf(t, paint(12, view));
    await drain(t, cache);
    expect(cache.pixelScaleFor('run'), greaterThan(coarseScale * 10));
    expect(cache.covers('run', view), true);
    final after = await imageOf(t, paint(12, view));
    final reference = await imageOf(t, paint(12, view, direct: true));
    double mse(img.Image im) {
      var sum = 0.0;
      for (var y = 0; y < 384; y++) {
        for (var x = 0; x < 384; x++) {
          final a = im.getPixel(x, y), b = reference.getPixel(x, y);
          sum +=
              math.pow(a.r - b.r, 2) +
              math.pow(a.g - b.g, 2) +
              math.pow(a.b - b.b, 2);
        }
      }
      return sum / (384 * 384 * 3);
    }

    final coarseError = mse(before), refinedError = mse(after);
    expect(refinedError, lessThan(coarseError * .35));
    await t.runAsync(() async {
      final dir = Directory('artifacts/reports/verification/zoom-performance');
      await dir.create(recursive: true);
      for (final pair in [
        ('coarse-held', before),
        ('refined-held', after),
        ('vector-reference', reference),
      ]) {
        await File('${dir.path}/${pair.$1}.jpg')
            .writeAsBytes(img.encodeJpg(pair.$2, quality: 95));
      }
      await File('${dir.path}/quality.txt').writeAsString(
        'coarseScale=$coarseScale refinedScale=${cache.pixelScaleFor('run')} mseBefore=$coarseError mseAfter=$refinedError bytes=${cache.bytes}\n',
      );
    });
    cache.dispose();
    await t.pump();
  });
  testWidgets(
    'newly exposed strips preserve translucent ink without double paint',
    (t) async {
      final cache = InkRasterCache(maxBytes: 8 * 1024 * 1024);
      void fill(ui.Canvas c) => c.drawRect(
        const ui.Rect.fromLTWH(0, 0, 800, 800),
        ui.Paint()..color = const ui.Color(0x80e03060),
      );
      ui.Picture paint(ui.Rect view) {
        final r = ui.PictureRecorder();
        cache.paint(
          ui.Canvas(r),
          key: 'run',
          size: const ui.Size(800, 800),
          pixelScale: 2,
          rotation: 0,
          viewport: view,
          canRasterize: false,
          refineDuringMotion: true,
          draw: fill,
        );
        return r.endRecording();
      }

      paint(const ui.Rect.fromLTWH(20, 20, 100, 100)).dispose();
      await drain(t, cache);
      final p = paint(const ui.Rect.fromLTWH(90, 20, 300, 100));
      await t.runAsync(() async {
        final im = await p.toImage(400, 160);
        try {
          final b = (await im.toByteData())!.buffer.asUint8List();
          for (final x in [100, 150, 170, 220, 350]) {
            expect(
              b[(50 * 400 + x) * 4 + 3],
              128,
              reason: 'alpha at $x must remain a single stroke',
            );
          }
        } finally {
          im.dispose();
          p.dispose();
        }
      });
      await drain(t, cache);
      expect(
        cache.covers('run', const ui.Rect.fromLTWH(90, 20, 300, 100)),
        true,
      );
      cache.dispose();
      await t.pump();
    },
  );
  testWidgets('released asynchronous source never publishes a stale image', (
    t,
  ) async {
    final cache = InkRasterCache();
    final r = ui.PictureRecorder();
    cache.paint(
      ui.Canvas(r),
      key: 'old',
      size: const ui.Size(800, 800),
      pixelScale: 12,
      rotation: 0,
      viewport: const ui.Rect.fromLTWH(20, 20, 20, 20),
      canRasterize: false,
      refineDuringMotion: true,
      draw: grid,
    );
    r.endRecording().dispose();
    await t.pump();
    cache.release('old');
    await drain(t, cache);
    expect(cache.entryCount, 0);
    expect(cache.bytes, 0);
    cache.dispose();
    await t.pump();
  });
}

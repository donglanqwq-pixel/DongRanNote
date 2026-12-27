import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;

void fill(ui.Canvas c) =>
    c.drawColor(const ui.Color(0x80604020), ui.BlendMode.src);
ui.Picture picture(ui.Rect region) {
  final r = ui.PictureRecorder();
  fill(ui.Canvas(r)..clipRect(region));
  return r.endRecording();
}

void request(
  InkRasterCache cache,
  Object key,
  double scale, {
  ui.Size size = const ui.Size(40, 30),
  ui.Rect? view,
  InkRasterPreparation? prepare,
}) => cache.requestVisible(
  key: key,
  size: size,
  pixelScale: scale,
  paperPixelScale: scale,
  viewport: view ?? ui.Offset.zero & size,
  settled: true,
  draw: fill,
  prepareVector: prepare,
);

void main() {
  testWidgets('a density bucket change does not invent off-page ink', (
    t,
  ) async {
    final cache = InkRasterCache();
    addTearDown(cache.dispose);
    const size = ui.Size(40, 30);
    void move(double density) => cache.requestVisible(
      key: 'ink',
      size: size,
      pixelScale: density,
      paperPixelScale: density,
      viewport: const ui.Rect.fromLTWH(-10, -10, 80, 80),
      settled: false,
      draw: fill,
    );

    // Both edges are integral at rest but not at the first moving bucket.
    request(cache, 'ink', 1.8);
    await drain(t, cache);
    expect(cache.covers('ink', ui.Offset.zero & size), isTrue);
    move(1.8);
    expect(cache.pendingCount, 0);
    expect(cache.pixelScaleFor('ink'), 1.8);

    // A real detail upgrade must still arrive before the fingers lift.
    move(3);
    expect(cache.pendingCount, greaterThan(0));
    await drain(t, cache);
    expect(cache.pixelScaleFor('ink'), greaterThan(1.8));
    request(cache, 'ink', 3);
    await drain(t, cache);
    expect(cache.pixelScaleFor('ink'), 3);
  });

  testWidgets('pan margin refills before current pixels become uncovered', (
    t,
  ) async {
    final cache = InkRasterCache();
    const size = ui.Size(800, 40);
    request(
      cache,
      'ink',
      1,
      size: size,
      view: const ui.Rect.fromLTWH(200, 0, 40, 40),
    );
    await drain(t, cache);
    final builds = cache.builds;
    const next = ui.Rect.fromLTWH(290, 0, 40, 40);
    expect(cache.covers('ink', next), true);
    request(cache, 'ink', 1, size: size, view: next);
    expect(cache.pendingCount, greaterThan(0));
    await drain(t, cache);
    expect(cache.builds, builds + 1);
    expect(cache.covers('ink', const ui.Rect.fromLTWH(330, 0, 40, 40)), true);
    cache.dispose();
  });

  testWidgets(
    'capacity fitting retains affordable pan margin at full density',
    (t) async {
      final cache = InkRasterCache(maxBytes: 64 * 1024);
      const view = ui.Rect.fromLTWH(200, 200, 40, 40);
      request(cache, 'ink', 1, size: const ui.Size(500, 500), view: view);
      await drain(t, cache);
      final entry = cache.rasterSnapshot['ink']!;
      expect(entry.scale, 1);
      expect(entry.region.left, lessThan(198));
      expect(entry.region.right, greaterThan(242));
      expect(entry.region.top, lessThan(198));
      expect(cache.covers('ink', view), true);
      expect(cache.bytes, lessThanOrEqualTo(cache.maxBytes ~/ 3));
      expect(cache.unfinishedVisibleCount, 0);
      cache.dispose();
    },
  );

  testWidgets(
    'settled demand supersedes an in-flight first image without another gesture',
    (t) async {
      final cache = InkRasterCache();
      final entered = Completer<void>(), release = Completer<void>();
      request(
        cache,
        'ink',
        .5,
        prepare: (region, _) async {
          entered.complete();
          await release.future;
          return picture(region);
        },
      );
      await t.pump(const Duration(milliseconds: 10));
      expect(entered.isCompleted, true);
      request(cache, 'ink', 4, prepare: (region, _) async => picture(region));
      release.complete();
      await drain(t, cache);
      expect(cache.pixelScaleFor('ink'), closeTo(4, .00001));
      expect(cache.unfinishedVisibleCount, 0);
      cache.dispose();
    },
  );

  testWidgets(
    'capacity recovery retries original sharpness and retains old bitmap meanwhile',
    (t) async {
      final cache = InkRasterCache(maxBytes: 512 * 1024);
      final owner = Object();
      cache.retainVisible(owner, {for (var i = 0; i < 32; i++) i});
      for (var i = 0; i < 32; i++) {
        request(cache, i, 1);
      }
      await drain(t, cache);
      final originalGeneration = cache.generationFor(0);
      request(cache, 0, 3);
      expect(cache.contains(0), true);
      expect(cache.generationFor(0), originalGeneration);
      await drain(t, cache);
      expect(cache.contains(0), true);
      expect(cache.pixelScaleFor(0), lessThan(3));
      // Do not repaint key 0: dropping obsolete neighbours must wake its exact demand.
      for (var i = 1; i < 32; i++) {
        cache.release(i);
      }
      await drain(t, cache);
      expect(cache.pixelScaleFor(0), closeTo(3, .00001));
      expect(cache.unfinishedVisibleCount, 0);
      expect(
        cache.bytes + cache.reservedBytes,
        lessThanOrEqualTo(cache.maxBytes),
      );
      cache.dispose();
    },
  );

  testWidgets(
    'stale crop completion never removes the bitmap covering current view',
    (t) async {
      final cache = InkRasterCache();
      const size = ui.Size(400, 40);
      const full = ui.Rect.fromLTWH(0, 0, 400, 40);
      request(cache, 'ink', .5, size: size, view: full);
      await drain(t, cache);
      final generation = cache.generationFor('ink');
      final releaseOld = Completer<void>(), releaseLatest = Completer<void>();
      var latestEntered = false;
      request(
        cache,
        'ink',
        4,
        size: size,
        view: const ui.Rect.fromLTWH(0, 0, 40, 40),
        prepare: (r, _) async {
          await releaseOld.future;
          return picture(r);
        },
      );
      await t.pump(const Duration(milliseconds: 10));
      const current = ui.Rect.fromLTWH(360, 0, 40, 40);
      request(
        cache,
        'ink',
        4,
        size: size,
        view: current,
        prepare: (r, _) async {
          latestEntered = true;
          await releaseLatest.future;
          return picture(r);
        },
      );
      releaseOld.complete();
      for (var i = 0; i < 20 && !latestEntered; i++) {
        await t.pump(const Duration(milliseconds: 16));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(latestEntered, true);
      expect(cache.generationFor('ink'), generation);
      expect(cache.covers('ink', current), true);
      releaseLatest.complete();
      await drain(t, cache);
      expect(cache.covers('ink', current), true);
      expect(cache.pixelScaleFor('ink'), closeTo(4, .00001));
      cache.dispose();
    },
  );

  testWidgets(
    'severely blurred visible content outranks a mild quality upgrade',
    (t) async {
      final cache = InkRasterCache();
      request(cache, 'mild', 1);
      request(cache, 'blurred', .125);
      await drain(t, cache);
      final order = <String>[];
      for (final (key, scale) in [('mild', 2.0), ('blurred', 4.0)]) {
        request(
          cache,
          key,
          scale,
          prepare: (r, _) async {
            order.add(key);
            return picture(r);
          },
        );
      }
      await drain(t, cache);
      expect(order.first, 'blurred');
      expect(cache.unfinishedVisibleCount, 0);
      cache.dispose();
    },
  );
  testWidgets(
    'an obsolete cooperative crop yields to the newest view without losing its bitmap',
    (t) async {
      final cache = InkRasterCache();
      const size = ui.Size(400, 40);
      const full = ui.Rect.fromLTWH(0, 0, 400, 40);
      request(cache, 'ink', .5, size: size, view: full);
      await drain(t, cache);
      final oldGeneration = cache.generationFor('ink');
      final continueOld = Completer<void>();
      request(
        cache,
        'ink',
        4,
        size: size,
        view: const ui.Rect.fromLTWH(0, 0, 40, 40),
        prepare: (region, report) async {
          await continueOld.future;
          report(
            2000,
          ); // Real cooperative preparation checks currency at yields.
          fail('obsolete preparation must stop before making a Picture');
        },
      );
      await t.pump(const Duration(milliseconds: 10));
      request(
        cache,
        'ink',
        4,
        size: size,
        view: const ui.Rect.fromLTWH(360, 0, 40, 40),
        prepare: (region, report) async => picture(region),
      );
      expect(cache.generationFor('ink'), oldGeneration);
      continueOld.complete();
      await drain(t, cache);
      expect(cache.failures, 0);
      expect(cache.unfinishedVisibleCount, 0);
      expect(cache.pixelScaleFor('ink'), closeTo(4, .00001));
      cache.dispose();
    },
  );

  testWidgets(
    'one failed prepared member retains its old image and does not drop its siblings',
    (t) async {
      final cache = InkRasterCache();
      request(cache, 'failed', 1);
      request(cache, 'sibling', 1);
      await drain(t, cache);
      final oldGeneration = cache.generationFor('failed');
      request(
        cache,
        'failed',
        2,
        prepare: (_, _) async => throw StateError('fixture material failure'),
      );
      request(cache, 'sibling', 2, prepare: (r, _) async => picture(r));
      for (var i = 0; i < 20 && cache.pendingCount > 0; i++) {
        await t.pump(const Duration(milliseconds: 16));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(cache.failures, 1);
      expect(cache.contains('failed'), true);
      expect(cache.generationFor('failed'), oldGeneration);
      expect(cache.pixelScaleFor('sibling'), closeTo(2, .00001));
      expect(cache.pendingCount, 0);
      cache.dispose();
    },
  );
  testWidgets(
    'cropped refinement retains the broad old bitmap for a subsequent pan',
    (t) async {
      final cache = InkRasterCache();
      const size = ui.Size(400, 100);
      var vectorDraws = 0;
      void material(ui.Canvas c) {
        vectorDraws++;
        fill(c);
      }

      void paint(ui.Rect view, double scale) {
        final r = ui.PictureRecorder();
        cache.paint(
          ui.Canvas(r),
          key: 'ink',
          size: size,
          pixelScale: scale,
          rotation: 0,
          viewport: view,
          draw: material,
          canRasterize: true,
        );
        r.endRecording().dispose();
      }

      paint(const ui.Rect.fromLTWH(0, 0, 400, 100), .5);
      await drain(t, cache);
      paint(const ui.Rect.fromLTWH(40, 0, 40, 100), 4);
      await drain(t, cache);
      final before = vectorDraws;
      // The old broad image, not synchronous pencil geometry, covers this gap.
      paint(const ui.Rect.fromLTWH(250, 0, 40, 100), 4);
      expect(vectorDraws, before);
      await drain(t, cache);
      expect(cache.unfinishedVisibleCount, 0);
      expect(
        cache.covers('ink', const ui.Rect.fromLTWH(250, 0, 40, 100)),
        true,
      );
      expect(
        cache.bytes + cache.reservedBytes,
        lessThanOrEqualTo(cache.maxBytes),
      );
      cache.release('ink');
      expect(cache.bytes, 0);
      cache.dispose();
    },
  );
  testWidgets(
    'partial sharp crop publishes without discarding the broad original',
    (t) async {
      final cache = InkRasterCache();
      const size = ui.Size(400, 40);
      request(
        cache,
        'ink',
        .5,
        size: size,
        view: const ui.Rect.fromLTWH(0, 0, 400, 40),
      );
      await drain(t, cache);
      final old = Completer<void>(), latest = Completer<void>();
      var latestEntered = false;
      request(
        cache,
        'ink',
        4,
        size: size,
        view: const ui.Rect.fromLTWH(40, 0, 40, 40),
        prepare: (r, _) async {
          await old.future;
          return picture(r);
        },
      );
      await t.pump(const Duration(milliseconds: 10));
      request(
        cache,
        'ink',
        4,
        size: size,
        view: const ui.Rect.fromLTWH(90, 0, 40, 40),
        prepare: (r, _) async {
          latestEntered = true;
          await latest.future;
          return picture(r);
        },
      );
      old.complete();
      for (var i = 0; i < 30 && !latestEntered; i++) {
        await t.pump(const Duration(milliseconds: 16));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(latestEntered, true);
      expect(
        cache.pixelScaleFor('ink'),
        4,
        reason: 'do not wait for whole moving viewport to sharpen',
      );
      expect(cache.covers('ink', const ui.Rect.fromLTWH(90, 0, 40, 40)), false);
      final r = ui.PictureRecorder();
      cache.paint(
        ui.Canvas(r),
        key: 'ink',
        size: size,
        pixelScale: 4,
        rotation: 0,
        viewport: const ui.Rect.fromLTWH(90, 0, 40, 40),
        draw: fill,
      );
      final p = r.endRecording();
      await t.runAsync(() async {
        final image = await p.toImage(400, 40);
        try {
          final b = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!.buffer.asUint8List();
          for (final x in [95, 110, 125]) {
            expect(
              b[(20 * 400 + x) * 4 + 3],
              128,
              reason: 'sharp crop and broad original must cover each pixel exactly once',
            );
          }
        } finally {
          image.dispose();
          p.dispose();
        }
      });
      latest.complete();
      await drain(t, cache);
      expect(cache.unfinishedVisibleCount, 0);
      cache.dispose();
    },
  );

  testWidgets('duplicate paint registration retains the bounded pan forecast', (
    t,
  ) async {
    final cache = InkRasterCache();
    const size = ui.Size(600, 40);
    request(
      cache,
      'ink',
      1,
      size: size,
      view: const ui.Rect.fromLTWH(0, 0, 40, 40),
    );
    await drain(t, cache);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    ui.Rect? preparedRegion;
    void pan() => cache.requestVisible(
      key: 'ink',
      size: size,
      pixelScale: 1,
      paperPixelScale: 1,
      viewport: const ui.Rect.fromLTWH(100, 0, 40, 40),
      settled: false,
      draw: fill,
      prepareVector: (r, _) async {
        preparedRegion = r;
        return picture(r);
      },
    );
    pan();
    pan();
    await drain(t, cache);
    expect(preparedRegion, isNotNull);
    expect(
      preparedRegion!.right,
      greaterThan(300),
      reason: 'the paint call must not erase build-time lookahead',
    );
    expect(
      preparedRegion!.right,
      lessThanOrEqualTo(492),
      reason: '80ms forecast caps at256px plus96px halo',
    );
    cache.dispose();
  });
}

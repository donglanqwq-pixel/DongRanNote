import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'retained_paper_paint_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'partial clipping after zoom-out retains resolution across new fragment identities',
    (tester) async {
      tester.view.physicalSize = const ui.Size(320, 200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = f.PaperHarness(MediaService(repo));
      final cache = InkRasterCache();
      final referenceCache = InkRasterCache();
      try {
        final original = createInkStroke(
          [
            for (var i = 0; i <= 26; i++)
              InkPoint(
                20.25 + i * 10,
                70.375 + i * 2,
                pressure: .7,
                time: i * .01,
              ),
          ],
          BrushPreset(
            kind: BrushKind.ballpoint,
            width: 4.6,
            opacity: .7,
            color: 0xff253849,
            smoothing: 0,
            pressureEnabled: false,
            speedEnabled: false,
            tiltEnabled: false,
          ),
          id: 'source',
        );
        final page = NotePage(
          id: 'clipped',
          width: 320,
          height: 200,
          objects: [original],
        );
        await h.show(tester, page, rasterCache: cache, pixelScale: 3.25);
        expect(cache.builds, 1);
        await h.show(
          tester,
          page,
          rasterCache: cache,
          pixelScale: .85,
          canRasterize: false,
        );
        expect(cache.builds, 1);
        final before = await h.pixels(tester);
        // The executor rebases each remaining segment and preserves only the
        // first ID. Neither segment retains the original object's identity.
        final fragments = [
          original.copyWith(
            width: 90,
            height: 18,
            points: original.points.take(10).toList(),
          ),
          original.copyWith(
            id: 'remaining',
            width: 90,
            height: 18,
            position: original.position + const ui.Offset(170, 34),
            points: original.points
                .skip(17)
                .map((point) => point.translated(const ui.Offset(-170, -34)))
                .toList(),
          ),
        ];
        final clipped = page.copyWith(objects: fragments);
        await h.show(
          tester,
          clipped,
          rasterCache: cache,
          pixelScale: .85,
          canRasterize: false,
          allowReplacementRaster: true,
        );
        final after = await h.pixels(tester);
        expect(
          cache.builds,
          2,
          reason: 'rebuild the changed group once at its displayed resolution',
        );
        // Compare the same clipped geometry at the original resolution. A
        // rebased diagonal may round an edge pixel differently from its uncut
        // path; that geometry difference is independent of cache resolution.
        await h.show(
          tester,
          clipped,
          rasterCache: referenceCache,
          pixelScale: 3.25,
        );
        final reference = await h.pixels(tester);
        expect(
          after,
          reference,
          reason: 'new fragment identities must retain the displayed raster resolution',
        );
        var different = 0, maximum = 0;
        final differences = <String>[];
        for (final region in [
          const ui.Rect.fromLTRB(30, 60, 90, 100),
          const ui.Rect.fromLTRB(210, 98, 270, 136),
        ]) {
          for (var y = region.top.toInt(); y < region.bottom; y++) {
            for (var x = region.left.toInt(); x < region.right; x++) {
              for (var c = 0; c < 4; c++) {
                final i = (y * 320 + x) * 4 + c;
                final delta = (before[i] - after[i]).abs();
                if (delta > 0) {
                  different++;
                  if (differences.length < 8) {
                    differences.add('$x,$y:$c=$delta');
                  }
                }
                maximum = math.max(maximum, delta);
              }
            }
          }
        }
        await tester.runAsync(() async {
          final dir = Directory(
            'artifacts/reports/verification/clip-raster-resolution-20261125',
          );
          await dir.create(recursive: true);
          await File('${dir.path}/pixels.txt').writeAsString(
            'candidate vs same-geometry high-resolution reference: identical\n'
            'uncut vs clipped geometry outside cut: $different channels, max $maximum; $differences\n',
          );
          for (final entry in {
            'before': before,
            'after': after,
            'reference': reference,
          }.entries) {
            final raster = img.Image.fromBytes(
              width: 320,
              height: 200,
              bytes: Uint8List.fromList(entry.value).buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            await File('${dir.path}/${entry.key}.jpg')
                .writeAsBytes(img.encodeJpg(raster, quality: 90));
          }
        });
        await tester.pumpWidget(const SizedBox());
        expect(cache.bytes, 0);
        expect(referenceCache.bytes, 0);
      } finally {
        cache.dispose();
        referenceCache.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repo.close();
      }
    },
  );

  testWidgets(
    'clipping does not inherit a selection texture magnification as paper scale',
    (tester) async {
      tester.view.physicalSize = const ui.Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = f.PaperHarness(MediaService(repo));
      final cache = InkRasterCache(maxBytes: 1024 * 1024);
      try {
        final objects = f.strokes(BrushKind.ballpoint, 2);
        var page = NotePage(
          id: 'affine',
          width: 320,
          height: 240,
          objects: objects,
        );
        await h.show(tester, page, chunkSize: 1, rasterCache: cache);
        expect(cache.builds, 2);
        page = page.copyWith(
          objects: [objects.first.copyWith(scaleX: 8, scaleY: 8), objects.last],
        );
        await h.show(tester, page, chunkSize: 1, rasterCache: cache);
        expect(cache.builds, 3);
        page = page.copyWith(
          objects: [
            objects.first.copyWith(scaleX: .125, scaleY: .125),
            objects.last,
          ],
        );
        await h.show(tester, page, chunkSize: 1, rasterCache: cache);
        expect(
          cache.builds,
          3,
          reason: 'shrinking retains the already detailed source texture',
        );
        final target = objects.last;
        final fragments = [
          target.copyWith(points: target.points.take(5).toList()),
          target.copyWith(
            id: 'fragment',
            points: target.points.skip(7).toList(),
          ),
        ];
        page = page.copyWith(objects: [page.objects.first, ...fragments]);
        await h.show(
          tester,
          page,
          chunkSize: 1,
          rasterCache: cache,
          canRasterize: false,
          allowReplacementRaster: true,
        );
        expect(
          cache.builds,
          5,
          reason: 'both fragments must fit the unchanged one-MiB budget',
        );
        expect(cache.entryCount, 3);
        expect(cache.bytes, lessThanOrEqualTo(cache.maxBytes));
        for (var frame = 1; frame <= 3; frame++) {
          await h.show(
            tester,
            page.copyWith(
              objects: [
                for (final object in page.objects)
                  object.copyWith(
                    position: object.position + ui.Offset(frame.toDouble(), 0),
                  ),
              ],
            ),
            chunkSize: 1,
            rasterCache: cache,
            canRasterize: false,
          );
          expect(
            cache.builds,
            5,
            reason: 'later movement must not rebuild fragment textures',
          );
        }
        await tester.pumpWidget(const SizedBox());
        expect(cache.bytes, 0);
      } finally {
        cache.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repo.close();
      }
    },
  );

  testWidgets('live clipping previews do not allocate replacement rasters', (
    tester,
  ) async {
    tester.view.physicalSize = const ui.Size(320, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final h = f.PaperHarness(MediaService(repo));
    final cache = InkRasterCache();
    try {
      final source = f.strokes(BrushKind.ballpoint, 1).single;
      var page = NotePage(
        id: 'live-cut',
        width: 320,
        height: 240,
        objects: [source],
      );
      await h.show(tester, page, rasterCache: cache);
      expect(cache.builds, 1);
      for (var frame = 1; frame <= 3; frame++) {
        page = page.copyWith(
          objects: [
            source.copyWith(points: source.points.take(11 - frame).toList()),
          ],
        );
        await h.show(tester, page, rasterCache: cache, canRasterize: false);
        expect(
          cache.builds,
          1,
          reason: 'active erase previews keep allocation deferred',
        );
        await h.matches(tester, page);
      }
      await h.show(tester, page, rasterCache: cache);
      expect(
        cache.builds,
        2,
        reason: 'settled content creates one final image',
      );
      await tester.pumpWidget(const SizedBox());
      expect(cache.bytes, 0);
    } finally {
      cache.dispose();
      h.cache.dispose();
      h.media.dispose();
      await repo.close();
    }
  });

  testWidgets(
    'a low-resolution replacement does not inherit unrelated high paper scale',
    (tester) async {
      tester.view.physicalSize = const ui.Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = f.PaperHarness(MediaService(repo));
      final cache = InkRasterCache(maxBytes: 256 * 1024);
      try {
        final high = f.strokes(BrushKind.ballpoint, 1).single;
        final low = createInkStroke(
          [
            for (var i = 0; i <= 26; i++)
              InkPoint(20.25 + i * 10, 120.375 + i * 2),
          ],
          BrushPreset(
            kind: BrushKind.ballpoint,
            width: 4.6,
            smoothing: 0,
            pressureEnabled: false,
            speedEnabled: false,
            tiltEnabled: false,
          ),
          id: 'low',
        );
        var page = NotePage(
          id: 'mixed-density',
          width: 320,
          height: 240,
          objects: [high],
        );
        await h.show(
          tester,
          page,
          rasterCache: cache,
          pixelScale: 4,
          chunkSize: 1,
        );
        expect(cache.builds, 1);
        page = page.copyWith(objects: [high, low]);
        await h.show(
          tester,
          page,
          rasterCache: cache,
          pixelScale: 1,
          chunkSize: 1,
        );
        expect(cache.builds, 2);
        page = page.copyWith(
          objects: [
            high,
            low.copyWith(
              width: 90,
              height: 18,
              points: low.points.take(10).toList(),
            ),
            low.copyWith(
              id: 'low-right',
              width: 90,
              height: 18,
              position: low.position + const ui.Offset(170, 34),
              points: low.points
                  .skip(17)
                  .map((point) => point.translated(const ui.Offset(-170, -34)))
                  .toList(),
            ),
          ],
        );
        await h.show(
          tester,
          page,
          rasterCache: cache,
          chunkSize: 1,
          canRasterize: false,
          allowReplacementRaster: true,
        );
        expect(
          cache.builds,
          4,
          reason: 'both low-density fragments fit the 256-KiB budget',
        );
        expect(cache.entryCount, 3);
        expect(cache.bytes, lessThanOrEqualTo(cache.maxBytes));
        await tester.pumpWidget(const SizedBox());
        expect(cache.bytes, 0);
      } finally {
        cache.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repo.close();
      }
    },
  );

  testWidgets('raster cache reuses transparent pixels and bounds allocations', (
    tester,
  ) async {
    final cache = InkRasterCache(maxBytes: 4096);
    var draws = 0;
    void draw(ui.Canvas c) {
      draws++;
      c.drawRect(
        const ui.Rect.fromLTWH(2, 2, 8, 8),
        ui.Paint()..color = const ui.Color(0x80e03060),
      );
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    bool paint(Object key, {double scale = 1, double rotation = 0}) =>
        cache.paint(
          canvas,
          key: key,
          size: const ui.Size(16, 16),
          pixelScale: scale,
          rotation: rotation,
          draw: draw,
        );
    expect(paint('a'), isTrue);
    canvas.translate(20, 0);
    expect(paint('a'), isTrue);
    expect(draws, 1);
    expect(cache.hits, 1);
    canvas.save();
    canvas.translate(20, 0);
    expect(paint('a', scale: .5), isTrue);
    canvas.restore();
    expect(cache.needsRaster('a', .5, 0), false);
    expect(draws, 1, reason: 'zoom-out keeps the already sharper image');
    expect(paint('b', scale: 10), isFalse);
    expect(cache.bytes, 2048);
    final picture = recorder.endRecording();
    await tester.runAsync(() async {
      final image = await picture.toImage(40, 16);
      final data = (await image.toByteData())!.buffer.asUint8List();
      expect(data[3], 0, reason: 'no opaque white backing');
      final first = (4 * 40 + 4) * 4;
      final second = (4 * 40 + 24) * 4;
      expect(data.sublist(first, first + 4), data.sublist(second, second + 4));
      expect(data[first + 3], 128);
      image.dispose();
    });
    picture.dispose();
    cache.release('a');
    expect(cache.bytes, 0);
    cache.dispose();
  });

  testWidgets('budget-exhausted vector groups retain during view transforms', (
    tester,
  ) async {
    tester.view.physicalSize = const ui.Size(320, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final h = f.PaperHarness(MediaService(repo));
    final cache = InkRasterCache(maxBytes: 0);
    final page = NotePage(
      id: 'fallback',
      width: 320,
      height: 240,
      objects: f.strokes(BrushKind.brush, 12),
    );
    try {
      await h.show(tester, page, rasterCache: cache, canRasterize: false);
      final original = f.runPictures(tester);
      for (var frame = 1; frame <= 5; frame++) {
        await h.show(
          tester,
          page,
          rasterCache: cache,
          canRasterize: false,
          pixelScale: 1 + frame * .1,
          rotation: frame * .03,
        );
        final next = f.runPictures(tester);
        expect(next.keys, original.keys);
        for (final key in next.keys) {
          expect(next[key], same(original[key]));
        }
      }
      expect(cache.builds, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      cache.dispose();
      h.cache.dispose();
      h.media.dispose();
      await repo.close();
    }
  });

  for (final kind in [
    BrushKind.pencil,
    BrushKind.brush,
    BrushKind.highlighter,
  ]) {
    testWidgets('$kind appends only rasterize tail; translate retains pixels', (
      tester,
    ) async {
      tester.view.physicalSize = const ui.Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = f.PaperHarness(MediaService(repo));
      final cache = InkRasterCache();
      try {
        final objects = f.strokes(kind, 55, width: 9);
        var page = NotePage(
          id: 'raster',
          width: 320,
          height: 480,
          objects: objects.take(50).toList(),
        );
        await h.show(tester, page, rasterCache: cache);
        expect(
          cache.builds,
          2,
          reason:
              '$kind bytes=${cache.bytes}; '
              '${tester.widgetList<Positioned>(find.byType(Positioned)).map((w) => '${w.width}x${w.height}')}',
        );
        for (var count = 51; count <= 55; count++) {
          page = page.copyWith(objects: objects.take(count).toList());
          final before = cache.builds;
          await h.show(tester, page, rasterCache: cache);
          expect(
            cache.builds - before,
            1,
            reason: 'append must reuse the sealed 32-stroke prefix',
          );
          expect(cache.entryCount, 2);
        }
        final builds = cache.builds;
        await h.show(tester, page, rasterCache: cache, pdfPixels: 2400);
        expect(
          cache.builds,
          builds,
          reason: 'background decode demand must not evict ink images',
        );
        for (var frame = 1; frame <= 10; frame++) {
          await h.show(
            tester,
            page.copyWith(
              objects: [
                for (final o in page.objects)
                  o.copyWith(position: o.position + ui.Offset(frame * .25, 0)),
              ],
            ),
            rasterCache: cache,
          );
          expect(cache.builds, builds);
        }
        await h.show(tester, page, rasterCache: cache, pixelScale: 2);
        expect(cache.builds, builds + 2);
        await h.show(
          tester,
          page,
          rasterCache: cache,
          pixelScale: 2,
          rotation: math.pi / 6,
        );
        expect(
          cache.builds,
          builds + 2,
          reason: 'rotation reuses source pixels at the same density',
        );
        await h.show(tester, page, rasterCache: cache);
        // Save the rendered candidate, not a mock layout, for visual review.
        final pixels = await h.pixels(tester);
        await tester.runAsync(() async {
          final output = img.Image.fromBytes(
            width: 320,
            height: 480,
            bytes: Uint8List.fromList(pixels).buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final dir = Directory('artifacts/reports/verification/ink-raster-20261123');
          await dir.create(recursive: true);
          await File('${dir.path}/${kind.name}.jpg')
              .writeAsBytes(img.encodeJpg(output, quality: 85));
        });
        await h.show(tester, page);
        final vector = await h.pixels(tester);
        var difference = 0, maximum = 0;
        for (var i = 0; i < vector.length; i++) {
          final delta = (pixels[i] - vector[i]).abs();
          difference += delta;
          maximum = math.max(maximum, delta);
        }
        final mean = difference / vector.length;
        expect(
          mean,
          lessThan(1),
          reason: 'raster/vector channel error $mean, maximum $maximum',
        );
        await tester.runAsync(() async {
          final dir = Directory('artifacts/reports/verification/ink-raster-20261123');
          final output = img.Image.fromBytes(
            width: 320,
            height: 480,
            bytes: Uint8List.fromList(vector).buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          await File('${dir.path}/${kind.name}-vector.jpg')
              .writeAsBytes(img.encodeJpg(output, quality: 85));
          await File('${dir.path}/${kind.name}-metrics.txt').writeAsString(
            '55 strokes; append builds=1 per stroke; translate builds=0; '
            'scale/rotation invalidates; mean channel error=$mean; maximum=$maximum\n',
          );
        });
        await tester.pumpWidget(const SizedBox());
        expect(cache.bytes, 0);
        expect(cache.entryCount, 0);
      } finally {
        cache.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repo.close();
      }
    });
  }
}

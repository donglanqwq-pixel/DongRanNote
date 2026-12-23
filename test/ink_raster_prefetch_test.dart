import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'ink_raster_progressive_test.dart' show drain;

ui.Picture colored(ui.Rect r) {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec)
    ..clipRect(r)
    ..drawColor(const Color(0xff253849), ui.BlendMode.src);
  return rec.endRecording();
}

class _PausedRasterCache extends InkRasterCache {
  final ready = Completer<void>();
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
  }) => super.requestVisible(
    key: key,
    size: size,
    origin: origin,
    pixelScale: pixelScale,
    paperPixelScale: paperPixelScale,
    viewport: viewport,
    settled: settled,
    draw: draw,
    prefetch: prefetch,
    prepareVector: (region, report) async {
      await ready.future;
      return prepareVector == null
          ? colored(region)
          : prepareVector(region, report);
    },
  );
}

void main() {
  testWidgets(
    'newly exposed ink paints while the first image is still pending',
    (t) async {
      t.view.physicalSize = const Size(800, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo), ink = InkRenderCache();
      final cache = _PausedRasterCache(), boundary = GlobalKey();
      final object = createInkStroke(
        [
          for (var i = 0; i < 150; i++)
            InkPoint(i * 4.0, i % 5 * 1.0, pressure: .7, time: i * .01),
        ],
        const BrushPreset(kind: BrushKind.pencil, width: 5, inkVersion: 10),
        id: 'long',
      ).copyWith(position: const Offset(10, 40));
      final page = NotePage(
        id: 'p',
        width: 700,
        height: 200,
        objects: [object],
      );
      Future<void> show(double left) => t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: 200,
                height: 100,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 700,
                    maxWidth: 700,
                    minHeight: 200,
                    maxHeight: 200,
                    child: Transform.translate(
                      offset: Offset(-left, 0),
                      child: RetainedPaperPaint(
                        painter: NotePainter(
                          page: page,
                          media: media,
                          inkCache: ink,
                        ),
                        rasterCache: cache,
                        rasterViewport: Rect.fromLTWH(left, 0, 200, 100),
                        pixelScale: 1,
                        canRasterize: false,
                        refineDuringMotion: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      try {
        await show(0);
        await t.pump(const Duration(milliseconds: 10));
        expect(cache.pendingCount, greaterThan(0));
        expect(cache.entryCount, 0);
        await show(360);
        final dark = await t.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            var n = 0;
            for (var y = 30; y < 60; y++) {
              for (var x = 5; x < 190; x++) {
                if (data.getUint8((y * 200 + x) * 4) < 180) n++;
              }
            }
            return n;
          } finally {
            image.dispose();
          }
        });
        expect(
          dark,
          greaterThan(40),
          reason: 'do not retain only the old viewport while async material is paused',
        );
        cache.ready.complete();
        await drain(t, cache);
        expect(cache.unfinishedVisibleCount, 0);
      } finally {
        if (!cache.ready.isCompleted) cache.ready.complete();
        await t.pumpWidget(const SizedBox());
        cache.dispose();
        ink.dispose();
        media.dispose();
        await repo.close();
      }
    },
  );

  testWidgets(
    'nearby previews stay lower priority and become visible demands on entry',
    (t) async {
      final cache = InkRasterCache();
      final owner = Object();
      final order = <String>[];
      var notifications = 0;
      cache.changesFor('near').addListener(() => notifications++);
      cache.retainVisible(owner, {'visible'}, requested: {'visible', 'near'});
      for (final (key, prefetch) in [('near', true), ('visible', false)]) {
        cache.requestVisible(
          key: key,
          size: const Size(40, 30),
          pixelScale: 1,
          paperPixelScale: 1,
          viewport: const Rect.fromLTWH(0, 0, 40, 30),
          settled: !prefetch,
          prefetch: prefetch,
          draw: (c) => c.drawColor(const Color(0xff253849), ui.BlendMode.src),
          prepareVector: (r, _) async {
            order.add(key);
            return colored(r);
          },
        );
      }
      await drain(t, cache);
      expect(order.first, 'visible');
      expect(cache.visibleDemandCount, 1);
      expect(cache.contains('near'), true);
      expect(notifications, 0);
      cache.retainVisible(owner, {'near'}, requested: {'near'});
      cache.requestVisible(
        key: 'near',
        size: const Size(40, 30),
        pixelScale: 4,
        paperPixelScale: 4,
        viewport: const Rect.fromLTWH(0, 0, 40, 30),
        settled: true,
        draw: (c) => c.drawColor(const Color(0xff253849), ui.BlendMode.src),
      );
      expect(cache.contains('near'), true);
      await drain(t, cache);
      expect(cache.unfinishedVisibleCount, 0);
      expect(cache.pixelScaleFor('near'), 4);
      expect(notifications, 1);
      cache.dispose();
    },
  );

  testWidgets(
    'prefetched ink paints immediately when entering the viewport without a new raster',
    (t) async {
      t.view.physicalSize = const Size(1000, 750);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      final ink = InkRenderCache(), cache = InkRasterCache();
      final boundary = GlobalKey();
      final object = createInkStroke(
        [
          for (var i = 0; i < 40; i++)
            InkPoint(i * 2.0, i % 3 * 2.0, pressure: .7, time: i * .01),
        ],
        const BrushPreset(kind: BrushKind.pencil, width: 5, inkVersion: 10),
        id: 'near',
      ).copyWith(position: const Offset(100, 330));
      final page = NotePage(
        id: 'p',
        width: 600,
        height: 800,
        objects: [object],
      );
      Future<void> show(double top) async {
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: SizedBox(
                  width: 400,
                  height: 300,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: 600,
                      maxWidth: 600,
                      minHeight: 800,
                      maxHeight: 800,
                      child: Transform.translate(
                        offset: Offset(0, -top),
                        child: RetainedPaperPaint(
                          painter: NotePainter(
                            page: page,
                            media: media,
                            inkCache: ink,
                          ),
                          rasterCache: cache,
                          rasterViewport: Rect.fromLTWH(0, top, 400, 300),
                          pixelScale: 1,
                          canRasterize: true,
                          refineDuringMotion: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pump();
      }

      try {
        await show(0);
        await drain(t, cache);
        expect(cache.entryCount, 1);
        expect(cache.visibleDemandCount, 0);
        final builds = cache.builds;
        await show(60);
        expect(cache.builds, builds);
        final dark = (await t.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            var count = 0;
            for (var y = 260; y < 290; y++) {
              for (var x = 90; x < 190; x++) {
                if (data.getUint8((y * 400 + x) * 4) < 180) count++;
              }
            }
            return count;
          } finally {
            image.dispose();
          }
        }))!;
        expect(
          dark,
          greaterThan(20),
          reason: 'entry must paint a ready preview even without a generation change',
        );
        expect(cache.visibleDemandCount, 1);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        cache.dispose();
        ink.dispose();
        media.dispose();
        await repo.close();
      }
    },
  );
}

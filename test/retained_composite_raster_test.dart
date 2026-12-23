import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';

import 'ink_raster_progressive_test.dart' show drain;
import 'retained_paper_paint_test.dart' as paper;

void main() {
  testWidgets('packed interleaved transforms reuse immutable stroke pixels', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 240);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final h = paper.PaperHarness(MediaService(repository));
    final raster = InkRasterCache();
    final objects = paper.strokes(BrushKind.pencil, 24, width: 5);
    final page = NotePage(id: 'p', width: 320, height: 240, objects: objects);
    final editor = EditorController(
      Notebook(id: 'n', title: 'packed', pages: [page]),
    );
    Future<void> show() => h.show(
      t,
      editor.page,
      maxRuns: 2,
      rasterCache: raster,
      rasterViewport: const Rect.fromLTWH(0, 0, 320, 240),
      canRasterize: false,
      refineDuringMotion: true,
    );
    try {
      await show();
      await drain(t, raster);
      await t.pump();
      final originalBuilds = raster.builds;
      final records = h.cache.batches.recordings;
      editor.selectIds([
        for (var i = 0; i < objects.length; i++)
          if (i.isEven) objects[i].id,
      ]);
      editor.beginTransaction('rotate');
      for (var frame = 1; frame <= 8; frame++) {
        editor.transformSelection(
          rotation: frame * .025,
          pivot: const Offset(160, 120),
          fromTransactionStart: true,
        );
        await show();
        expect(paper.runPictures(t).length, lessThanOrEqualTo(2));
        expect(
          raster.builds,
          originalBuilds,
          reason: 'splitting or rotating source frames must not rebuild pixels',
        );
        expect(h.cache.batches.recordings, records);
      }
      // Verify exact immutable-vector composition separately from sampling:
      // disabling pixels preserves translucent paint order in the same packing.
      await h.show(t, editor.page, maxRuns: 2);
      await h.matches(t, editor.page, tolerance: 5);
      editor.cancelTransaction();
      await h.show(t, editor.page, maxRuns: 2);
      await h.matches(t, page);
    } finally {
      await t.pumpWidget(const SizedBox());
      raster.dispose();
      editor.dispose();
      h.cache.dispose();
      h.media.dispose();
      await repository.close();
    }
  });
  testWidgets('native committed fragments inherit exact prior paper density', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 240);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final h = paper.PaperHarness(MediaService(repository));
    final raster = InkRasterCache();
    final original = createInkStroke(
      [
        for (var i = 0; i < 20; i++)
          InkPoint(i * 8, i * 2, pressure: .7, time: i * .01),
      ],
      const BrushPreset(kind: BrushKind.ballpoint, width: 4, smoothing: 0),
      id: 'stroke',
    ).copyWith(position: const Offset(20, 50));
    final page = NotePage(
      id: 'p',
      width: 320,
      height: 240,
      objects: [original],
    );
    Future<void> show(
      NotePage page,
      double density, {
      bool settled = false,
      bool replacement = false,
    }) => h.show(
      t,
      page,
      rasterCache: raster,
      rasterViewport: const Rect.fromLTWH(0, 0, 320, 240),
      pixelScale: density,
      canRasterize: settled,
      refineDuringMotion: true,
      allowReplacementRaster: replacement,
    );
    double density() => t
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .where((paint) => paint.painter.runtimeType.toString() == '_RunPaint')
        .map((paint) => (paint.painter as dynamic).recordedPixelScale as double)
        .fold(0.0, (a, b) => a > b ? a : b);
    try {
      await show(page, 3.25, settled: true);
      await drain(t, raster);
      await t.pump();
      expect(density(), 3.25);
      await show(page, .5);
      await drain(t, raster);
      await t.pump();
      expect(
        density(),
        .5,
        reason: 'oversampled pixels shrink without losing paper history',
      );
      final fragment = original.copyWith(
        width: 64,
        height: 16,
        points: original.points.take(9).toList(),
      );
      await show(page.copyWith(objects: [fragment]), .5, replacement: true);
      await drain(t, raster);
      await t.pump();
      expect(
        density(),
        3.25,
        reason: 'committed fragments keep the displayed density, not the lower pinch bucket',
      );
    } finally {
      await t.pumpWidget(const SizedBox());
      raster.dispose();
      h.cache.dispose();
      h.media.dispose();
      await repository.close();
    }
  });
  testWidgets(
    'one high density member does not inflate newly interleaved neighbours',
    (t) async {
      t.view.physicalSize = const Size(320, 240);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final h = paper.PaperHarness(MediaService(repository));
      final raster = InkRasterCache();
      final objects = paper
          .strokes(BrushKind.ballpoint, 2)
          .asMap()
          .entries
          .map(
            (e) => e.value.copyWith(position: Offset(20 + 180.0 * e.key, 40)),
          )
          .toList();
      final page = NotePage(id: 'p', width: 320, height: 240, objects: objects);
      final editor = EditorController(
        Notebook(id: 'n', title: 'density', pages: [page]),
      );
      try {
        await h.show(
          t,
          page,
          rasterCache: raster,
          maxRuns: 1,
          pixelScale: 4,
          rasterViewport: const Rect.fromLTWH(0, 0, 90, 100),
        );
        await drain(t, raster);
        await t.pump();
        editor.selectIds([objects.first.id]);
        editor.beginTransaction('rotate');
        editor.transformSelection(rotation: .05, pivot: const Offset(100, 100));
        await h.show(
          t,
          editor.page,
          rasterCache: raster,
          maxRuns: 1,
          pixelScale: .6,
          canRasterize: false,
          refineDuringMotion: true,
          rasterViewport: const Rect.fromLTWH(0, 0, 320, 240),
        );
        await drain(t, raster);
        await t.pump();
        final paint =
            t
                    .widgetList<CustomPaint>(find.byType(CustomPaint))
                    .singleWhere(
                      (w) => w.painter.runtimeType.toString() == '_RunPaint',
                    )
                    .painter
                as dynamic;
        final parts = paint.parts as List<dynamic>;
      expect(raster.paperPixelScaleFor(parts.first.$1.run), 4);
        expect(parts.last.$1.recordedPixelScale, lessThanOrEqualTo(.6));
      } finally {
        await t.pumpWidget(const SizedBox());
        editor.dispose();
        raster.dispose();
        h.cache.dispose();
        h.media.dispose();
        await repository.close();
      }
    },
  );
}

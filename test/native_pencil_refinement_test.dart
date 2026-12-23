import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/ink_raster_cache.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'canvas_pencil_history_test.dart' as fixture;

Future<void> converge(WidgetTester t, InkRasterCache cache) async {
  // Run the real NoteCanvas 160ms settle timer, publications and render frames.
  for (var i = 0; i < 120; i++) {
    await t.pump(const Duration(milliseconds: 20));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    if (i >= 8 &&
        cache.pendingCount == 0 &&
        cache.unfinishedVisibleCount == 0) {
      return;
    }
  }
  expect(cache.pendingCount, 0);
  expect(cache.unfinishedVisibleCount, 0);
}

void main() {
  testWidgets(
    'real NoteCanvas settles pencil detail after zoom and pan without another input',
    (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      t.view.physicalSize = const Size(1000, 750);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final objects = [
        for (var i = 0; i < 6; i++)
          createInkStroke(
            [
              for (var j = 0; j < 65; j++)
                InkPoint(
                  j * 3.0,
                  math.sin(j * .2) * 5,
                  pressure: .7,
                  tilt: 1.1,
                  time: j * .01,
                ),
            ],
            const BrushPreset(kind: BrushKind.pencil, width: 4, inkVersion: 10),
            id: 'i$i',
          ).copyWith(position: Offset(30, 60 + i * 65.0)),
      ];
      final h = fixture.Harness(
        repo,
        notebook: Notebook(
          id: 'n',
          title: 'refinement',
          pages: [NotePage(id: 'p', width: 600, height: 800, objects: objects)],
        ),
      );
      try {
        await h.pump(t);
        final cache = t
            .widget<RetainedPaperPaint>(find.byType(RetainedPaperPaint).first)
            .rasterCache!;
        await converge(t, cache);
        h.viewport.setTransform(
          scale: 12,
          rotation: 0,
          translation: const Offset(-900, -750),
        );
        await t.pump(const Duration(milliseconds: 16));
        await converge(t, cache);
        expect(cache.visibleDemandCount, greaterThan(0));
        expect(cache.unfinishedVisibleCount, 0);
        expect(
          t
              .widget<RetainedPaperPaint>(find.byType(RetainedPaperPaint).first)
              .canRasterize,
          true,
        );
        h.viewport.pan(const Offset(-500, -150));
        await t.pump(const Duration(milliseconds: 16));
        await converge(t, cache);
        expect(cache.unfinishedVisibleCount, 0);
        expect(cache.failures, 0);
        expect(cache.prepareSlices, greaterThan(0));
        expect(
          cache.bytes + cache.reservedBytes,
          lessThanOrEqualTo(cache.maxBytes),
        );
        expect(t.takeException(), isNull);
      } finally {
        await h.close(t);
      }
    },
  );
}

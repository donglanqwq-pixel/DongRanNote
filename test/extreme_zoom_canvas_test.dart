import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'canvas_pencil_history_test.dart' as native;
import 'retained_paper_paint_test.dart' as paper;
import 'ink_raster_progressive_test.dart' show drain;

void main() {
  testWidgets('held extreme zoom refines and small pan reuses retained layers', (
    t,
  ) async {
    t.view.physicalSize = const Size(1000, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final strokes = [
      for (var i = 0; i < 800; i++)
        createInkStroke(
          [
            for (var j = 0; j < 36; j++)
              InkPoint(
                j * .8,
                math.sin(j * .35) * 4,
                pressure: .7,
                time: j * .01,
              ),
          ],
          const BrushPreset(kind: BrushKind.pencil, width: 3, inkVersion: 10),
          id: 'ink$i',
        ).copyWith(position: Offset(20 + i % 20 * 40, 20 + i ~/ 20 * 40)),
    ];
    final h = native.Harness(
      repo,
      notebook: Notebook(
        id: 'zoom',
        title: 'zoom',
        pages: [
          NotePage(id: 'page', width: 1000, height: 1700, objects: strokes),
        ],
      ),
    );
    try {
      await h.pump(t);
      h.coordinator.selectFingerTool(InputTool.move);
      h.viewport.setTransform(scale: .6, rotation: 0, translation: Offset.zero);
      await t.pump();
      final initial = t.widget<RetainedPaperPaint>(
        find.byType(RetainedPaperPaint).first,
      );
      final cache = initial.rasterCache!;
      await drain(t, cache);
      final first = await t.startGesture(
        const Offset(300, 300),
        pointer: 101,
        kind: PointerDeviceKind.touch,
      );
      final second = await t.startGesture(
        const Offset(400, 300),
        pointer: 102,
        kind: PointerDeviceKind.touch,
      );
      for (var i = 1; i <= 16; i++) {
        final scale = .6 * math.pow(20, i / 16);
        h.viewport.setTransform(
          scale: scale,
          rotation: 0,
          translation: const Offset(300, 300) - const Offset(200, 200) * scale,
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      await drain(t, cache);
      final paints = t.widgetList<RetainedPaperPaint>(
        find.byType(RetainedPaperPaint),
      );
      expect(
        paints.every((p) => !p.canRasterize),
        true,
        reason: 'both touches are still held',
      );
      final runs = t
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(RetainedPaperPaint),
              matching: find.byType(CustomPaint),
            ),
          )
          .where((w) => w.painter.runtimeType.toString() == '_RunPaint');
      final densities = [
        for (final run in runs)
          (run.painter as dynamic).recordedPixelScale as double,
      ];
      expect(
        densities.reduce(math.max),
        greaterThanOrEqualTo(8),
        reason: 'high resolution must arrive before pointer up',
      );
      final pictures = paper.runPictures(t);
      final builds = cache.builds;
      final records = initial.painter.inkCache!.batches.recordings;
      final before = h.viewport.snapshot;
      for (var i = 0; i < 30; i++) {
        h.viewport.pan(const Offset(1, .5));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(
        (h.viewport.translation - before.translation - const Offset(30, 15))
            .distance,
        lessThan(1e-8),
      );
      expect(
        cache.builds,
        builds,
        reason: 'overscan covers small pans without generating new pixels',
      );
      expect(initial.painter.inkCache!.batches.recordings, records);
      final after = paper.runPictures(t);
      expect(after.keys, pictures.keys);
      for (final key in after.keys) {
        expect(
          after[key],
          same(pictures[key]),
          reason: 'pan only changes outer page transform',
        );
      }
      await t.runAsync(() async {
        final image =
            await (h.boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final b = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final r = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: b.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final d = Directory('artifacts/reports/verification/zoom-performance');
          await d.create(recursive: true);
          await File('${d.path}/canvas-12x-held-pan.jpg')
              .writeAsBytes(img.encodeJpg(r, quality: 90));
          await File('${d.path}/canvas.txt').writeAsString(
            'density=$densities builds=$builds retainedRuns=${after.length} panRebuilds=${cache.builds - builds} pending=${cache.pendingCount}\n',
          );
        } finally {
          image.dispose();
        }
      });
      await second.up();
      await first.up();
      await t.pump(const Duration(milliseconds: 200));
      await drain(t, cache);
      expect(t.takeException(), null);
    } finally {
      await h.close(t);
    }
  });
}

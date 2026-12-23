import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'canvas_pencil_history_test.dart' as f;
import 'retained_paper_paint_test.dart' show strokes;
import 'ink_raster_progressive_test.dart' show drain;

void main() {
  testWidgets(
    'native canvas retains ink during pinch and catches up after release',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(800, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final objects = strokes(BrushKind.brush, 55, width: 9);
      final h = f.Harness(
        repo,
        notebook: Notebook(
          id: 'n',
          title: 'raster',
          pages: [
            NotePage(
              id: 'p',
              width: 400,
              height: 600,
              objects: objects.take(50).toList(),
            ),
          ],
        ),
      );
      TestGesture? first, second;
      try {
        await h.pump(tester);
        await tester.pump(const Duration(milliseconds: 200));
        final cache = tester
            .widget<RetainedPaperPaint>(find.byType(RetainedPaperPaint).first)
            .rasterCache!;
        await drain(tester, cache);
        expect(cache.entryCount, greaterThan(0));
        for (var i = 50; i < 55; i++) {
          h.editor.addObject(objects[i], select: false);
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 200));
        await drain(tester, cache);
        expect(cache.unfinishedVisibleCount, 0);
        final afterAppend = cache.builds;
        for (var i = 0; i < 5; i++) {
          h.viewport.pan(const Offset(.25, .5));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(cache.builds, afterAppend);
        first = await tester.startGesture(
          const Offset(140, 140),
          pointer: 101,
          kind: PointerDeviceKind.touch,
        );
        second = await tester.startGesture(
          const Offset(250, 140),
          pointer: 102,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        for (var i = 1; i <= 6; i++) {
          await second.moveTo(
            Offset(250 + i * 12.0, 140 + i * 2.0),
            timeStamp: Duration(milliseconds: i * 16),
          );
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            cache.entryCount,
            greaterThan(0),
            reason: 'old ink remains available during refinement',
          );
          expect(
            cache.bytes + cache.reservedBytes,
            lessThanOrEqualTo(cache.maxBytes),
          );
          expect(cache.failures, 0);
        }
        await second.up();
        second = null;
        await first.up();
        first = null;
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 200));
        await drain(tester, cache);
        expect(
          cache.unfinishedVisibleCount,
          0,
          reason: 'final display density catches up without another input',
        );
        expect(h.editor.page.objects.length, 55);
        expect(tester.takeException(), isNull);
      } finally {
        await second?.cancel();
        await first?.cancel();
        h.editor.cancelTransaction();
        await tester.pumpWidget(const SizedBox());
        h.coordinator.dispose();
        h.viewport.dispose();
        h.editor.dispose();
        h.media.dispose();
        await h.autosave.flush();
        await repo.close();
      }
    },
  );
}

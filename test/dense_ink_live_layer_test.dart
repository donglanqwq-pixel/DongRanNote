import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';
import 'package:material_ui/material_ui.dart';

import 'canvas_pencil_history_test.dart' as f;
import 'retained_paper_paint_test.dart' show runPictures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    testWidgets('dense native $kind actual events repaint only live overlay', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1600, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final pending = Completer<Map<String, Object>>();
      final precise = Float64List.fromList([
        200,
        260,
        100000,
        .3,
        .6,
        .2,
        for (var i = 1; i <= 20; i++) ...[
          200 + i * 4.0,
          260 + i * 2.0,
          100000 + i * 1000.0,
          .4,
          .6,
          .2,
        ],
        280,
        300,
        122000,
        .4,
        .6,
        .2,
      ]);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(f.channel, (call) async {
        if (call.method == 'claimStroke') {
          return {'status': 'ok', 'epoch': 1, 'token': 1, 'liveSamples': true};
        }
        if (call.method == 'previewStroke') return pending.future;
        if (call.method == 'takeStroke') {
          return {
            ...f.history(1),
            'endMicros': 122000,
            'sampleCount': 22,
            'samples': precise,
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(f.channel, null));
      // Storage encoding uses a real isolate. Create its queue in the same real
      // zone used by flush/close, including when an early assertion fails.
      final repo = (await tester.runAsync(
        () => LibraryRepository.open(store: MemoryKeyValueStore()),
      ))!;
      final original = Notebook.blank(width: 400, height: 400);
      final note = original.copyWith(
        pages: [
          original.pages.first.copyWith(
            objects: [
              // This count-only fixture deliberately uses coincident samples. It
              // observes layer invalidation, not material/raster or iPad frame time.
              for (var i = 0; i < 5000; i++)
                NoteObject(
                  id: 's$i',
                  type: ObjectType.ink,
                  brush: kind,
                  inkVersion: 10,
                  strokeWidth: 1.2,
                  position: Offset(i % 70 * 5.0, i ~/ 70 * 5.0),
                  points: [
                    for (var j = 0; j < 8; j++)
                      InkPoint(0, 0, pressure: .3, tilt: .6),
                  ],
                ),
            ],
          ),
        ],
      );
      final h = f.Harness(
        repo,
        notebook: note,
        brush: BrushPreset(kind: kind, width: 1.8, smoothing: .8),
      );
      try {
        await h.pump(tester);
        // Harness.pump changes the viewport after its initial settle. Finish
        // calibration and native raster publication before measuring writing.
        await tester.pump(const Duration(milliseconds: 200));
        final paper = tester.widget<RetainedPaperPaint>(
          find.byType(RetainedPaperPaint),
        );
        final rasters = paper.rasterCache!;
        for (var i = 0; i < 1000 && rasters.pendingCount > 0; i++) {
          await tester.pump(const Duration(milliseconds: 80));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(rasters.pendingCount, 0);
        expect(rasters.unfinishedVisibleCount, 0);
        expect(rasters.failures, 0);
        final recordings = paper.painter.inkCache!.batches.recordings;
        final originalPictures = runPictures(tester);
        expect(originalPictures, isNotEmpty);
        void checkStaticPicture() {
          expect(paper.painter.inkCache!.batches.recordings, recordings);
          final current = runPictures(tester);
          expect(current.keys, originalPictures.keys);
          for (final key in current.keys) {
            expect(
              current[key],
              same(originalPictures[key]),
              reason: 'static ink runs must remain retained',
            );
          }
        }

        await tester.sendEventToBinding(f.down(1));
        await tester.pump(const Duration(milliseconds: 16));
        checkStaticPicture();
        for (var i = 1; i <= 20; i++) {
          await tester.sendEventToBinding(
            PointerMoveEvent(
              pointer: 1,
              device: 101,
              kind: PointerDeviceKind.stylus,
              position: Offset(100 + i * 2.0, 130 + i.toDouble()),
              timeStamp: Duration(microseconds: 100000 + i * 1000),
              pressure: .4,
              tilt: .6,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
          checkStaticPicture();
        }
        final state = h.key.currentState!;
        expect(state.previewSampleCount, 21);
        expect(state.previewGeometrySampleCount, 21);
        expect(pending.isCompleted, isFalse);
        checkStaticPicture();
        pending.complete({
          'status': 'ok',
          'epoch': 1,
          'token': 1,
          'offset': 0,
          'more': false,
          'samples': precise.sublist(0, 126),
        });
        await tester.pump();
        await tester.sendEventToBinding(
          const PointerUpEvent(
            pointer: 1,
            device: 101,
            kind: PointerDeviceKind.stylus,
            position: Offset(140, 150),
            timeStamp: Duration(microseconds: 122000),
          ),
        );
        await tester.pump();
        // The mocked channel and stroke future belong to the widget-test zone.
        // Keep their continuations there; runAsync cannot drain fake microtasks.
        await state.settleInput();
        await tester.pump();
        expect(h.editor.page.objects.length, 5001);
        expect(h.editor.page.objects.last.points.length, 22);
      } finally {
        if (!pending.isCompleted) pending.complete({'status': 'cancelled'});
        await tester.pumpWidget(const SizedBox());
        h.coordinator.dispose();
        h.viewport.dispose();
        h.editor.dispose();
        h.media.dispose();
        await tester.runAsync(() async {
          await h.autosave.flush();
          await repo.close();
        });
      }
    });
  }
}

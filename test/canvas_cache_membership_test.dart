import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';

import 'canvas_pencil_history_test.dart' as f;
import 'ink_raster_progressive_test.dart' show drain;
import 'retained_paper_paint_test.dart' show strokes;

bool recorded(InkRenderCache cache, NoteObject object) {
  final recorder = ui.PictureRecorder();
  try {
    return cache.paintRecorded(ui.Canvas(recorder), object, pageId: 'p');
  } finally {
    recorder.endRecording().dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  });
  tearDown(() async => repo.close());

  testWidgets(
    'stable viewport membership still prunes edited and departed ink',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(800, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final original = strokes(BrushKind.pencil, 6);
      final h = f.Harness(
        repo,
        notebook: Notebook(
          id: 'n',
          title: 'cache',
          pages: [
            NotePage(id: 'p', width: 1200, height: 1600, objects: original),
            NotePage(id: 'q', width: 1200, height: 1600),
          ],
        ),
      );
      RetainedPaperPaint paper() => tester
          .widgetList<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
          .firstWhere((paper) => paper.painter.page.id == 'p');
      try {
        await h.pump(tester);
        final cache = paper().painter.inkCache!;
        expect(recorded(cache, original.first), isTrue);
        for (var i = 1; i <= 64; i++) {
          h.viewport.setTransform(
            scale: 1 + i / 256,
            translation: Offset(-i * .5, -i * .25),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 200));
        expect(recorded(cache, original.first), isTrue);
        h.viewport.setTransform(scale: 1, translation: Offset.zero);
        await tester.pump();
        final replacement = original.first.copyWith(color: 0xff1144cc);

        h.editor.updateObject(replacement);
        await tester.pump();
        expect(recorded(cache, original.first), isFalse);
        expect(recorded(cache, replacement), isTrue);

        h.editor.selectIds([replacement.id]);
        h.editor.deleteSelection();
        await tester.pump();
        await drain(tester, paper().rasterCache!);
        expect(paper().painter.page.objects.length, 5);
        expect(cache.entryCount, 5);
        expect(recorded(cache, replacement), isFalse);
        for (final remaining in original.skip(1)) {
          expect(recorded(cache, remaining), isTrue);
        }
        h.editor.undo();
        await tester.pump();
        expect(recorded(cache, replacement), isTrue);

        // The same page set must not hide object-level invalidation, including
        // late material work which started before the source was removed.
        h.editor.selectAll();
        h.editor.deleteSelection();
        await tester.pump();
        await drain(tester, paper().rasterCache!);
        expect(cache.entryCount, 0);
        expect(cache.geometryEntryCount, 0);
        h.editor.undo();
        await tester.pump();
        expect(recorded(cache, replacement), isTrue);

        // Leaving the paper releases its vector/geometry budget immediately.
        // Returning to its unchanged objects must restore a usable preview.
        h.viewport.setTransform(scale: 1, translation: const Offset(0, -2000));
        await tester.pump();
        expect(find.byType(RetainedPaperPaint), findsOneWidget);
        expect(
          tester
              .widget<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
              .painter
              .page
              .id,
          'q',
        );
        expect(cache.entryCount, 0);
        expect(cache.geometryEntryCount, 0);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(cache.entryCount, 0);
        expect(cache.geometryEntryCount, 0);
        h.viewport.setTransform(translation: Offset.zero);
        await tester.pump();
        expect(paper().painter.inkCache, same(cache));
        expect(recorded(cache, replacement), isTrue);
        expect(h.editor.notebook.pages.first.objects.length, 6);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        h.coordinator.dispose();
        h.viewport.dispose();
        h.editor.dispose();
        h.media.dispose();
        await tester.runAsync(h.autosave.flush);
      }
    },
  );
}

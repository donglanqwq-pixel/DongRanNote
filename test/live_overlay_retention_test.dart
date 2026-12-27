import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/live_paint_layer.dart';

import 'canvas_pencil_history_test.dart' as fixture;
import 'retained_paper_paint_test.dart' show strokes;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repo;
  setUp(() async {
    repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  });
  tearDown(() async {
    await repo.close();
  });
  testWidgets('idle live overlay recording workload', (tester) async {
    final h = fixture.Harness(
      repo,
      notebook: Notebook(
        id: 'n',
        title: 'live',
        pages: [
          NotePage(
            id: 'p',
            width: 400,
            height: 400,
            objects: strokes(BrushKind.pencil, 100),
          ),
        ],
      ),
    );
    Object? picture() {
      final painter = find
          .descendant(
            of: find.byType(LivePaintLayer),
            matching: find.byType(CustomPaint),
          )
          .first;
      final boundary = find
          .ancestor(of: painter, matching: find.byType(RepaintBoundary))
          .first;
      return (tester
                  .renderObject<RenderRepaintBoundary>(boundary)
                  .debugLayer!
                  .firstChild
              as PictureLayer)
          .picture;
    }

    try {
      await h.pump(tester);
      var previous = picture(), replacements = 0;
      for (var i = 1; i <= 24; i++) {
        h.viewport.pan(const Offset(-1, -.5));
        await tester.pump(const Duration(milliseconds: 16));
        final current = picture();
        if (!identical(previous, current)) replacements++;
        previous = current;
      }
      expect(replacements, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      h.coordinator.dispose();
      h.viewport.dispose();
      h.editor.dispose();
      h.media.dispose();
      await tester.runAsync(h.autosave.flush);
    }
  });
  testWidgets('selection edge handles follow viewport and clear once', (
    tester,
  ) async {
    final shape = NoteObject(
      id: 'shape',
      type: ObjectType.shape,
      shape: ShapeKind.rectangle,
      position: const Offset(80, 80),
      width: 100,
      height: 100,
    );
    final h = fixture.Harness(
      repo,
      notebook: Notebook(
        id: 'n',
        title: 'selection',
        pages: [
          NotePage(id: 'p', width: 400, height: 400, objects: [shape]),
        ],
      ),
    );
    RenderRepaintBoundary boundary() {
      final painter = find
          .descendant(
            of: find.byType(LivePaintLayer),
            matching: find.byType(CustomPaint),
          )
          .first;
      return tester.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(of: painter, matching: find.byType(RepaintBoundary))
            .first,
      );
    }

    Object? picture() =>
        (boundary().debugLayer!.firstChild as PictureLayer).picture;
    Future<void> expectMarks(
      bool present, {
      List<Offset> centers = const [],
    }) async {
      final image = (await tester.runAsync(() => boundary().toImage()))!;
      try {
        final bytes = (await tester.runAsync(image.toByteData))!;
        var marked = 0;
        for (var i = 3; i < bytes.lengthInBytes; i += 4) {
          if (bytes.getUint8(i) > 0) marked++;
        }
        expect(marked, present ? greaterThan(0) : 0);
        for (final center in centers) {
          final screen = h.key.currentState!.pageToScreen(center);
          final pixel =
              (screen.dy.round() * image.width + screen.dx.round()) * 4;
          expect(
            bytes.getUint8(pixel + 3),
            greaterThan(0),
            reason: 'edge handle must follow its page position',
          );
        }
      } finally {
        image.dispose();
      }
    }

    try {
      await h.pump(tester);
      await expectMarks(false);
      h.editor.selectIds(['shape']);
      await tester.pump();
      await expectMarks(true);
      final selectedPainter =
          tester
                  .widget<CustomPaint>(
                    find
                        .descendant(
                          of: find.byType(LivePaintLayer),
                          matching: find.byType(CustomPaint),
                        )
                        .first,
                  )
                  .painter
              as dynamic;
      expect(selectedPainter.selection, isNotNull);
      expect(selectedPainter.edgeResizeFrame, isNotNull);
      final centers = List<Offset>.from(
        selectedPainter.edgeResizeFrame.edgeCenters as Iterable,
      );
      var previous = picture();
      for (var i = 1; i <= 8; i++) {
        h.viewport.pan(const Offset(-1, -.5));
        await tester.pump(const Duration(milliseconds: 16));
        expect(picture(), isNot(same(previous)));
        await expectMarks(true, centers: centers);
        previous = picture();
      }
      h.editor.clearSelection();
      await tester.pump();
      expect(picture(), isNot(same(previous)));
      await expectMarks(false);
      previous = picture();
      h.viewport.pan(const Offset(-1, -.5));
      await tester.pump();
      expect(picture(), same(previous));
      await expectMarks(false);
    } finally {
      await tester.pumpWidget(const SizedBox());
      h.coordinator.dispose();
      h.viewport.dispose();
      h.editor.dispose();
      h.media.dispose();
      await tester.runAsync(h.autosave.flush);
    }
  });
}

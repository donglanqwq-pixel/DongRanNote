import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _CanvasHarness {
  _CanvasHarness(
    this.editor,
    this.media,
    this.repository, {
    InputTool fingerTool = InputTool.lasso,
  }) {
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: fingerTool,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
  }
  final EditorController editor;
  final LibraryRepository repository;
  final MediaService media;
  final ViewportController viewport = ViewportController();
  late final InteractionCoordinator coordinator;
  final key = GlobalKey<NoteCanvasState>();
  final captureKey = GlobalKey();
  static Future<_CanvasHarness> create({
    Notebook? notebook,
    InputTool fingerTool = InputTool.lasso,
  }) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    return _CanvasHarness(
      EditorController(notebook ?? Notebook.blank(width: 400, height: 400)),
      MediaService(repo),
      repo,
      fingerTool: fingerTool,
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    BrushPreset brush = const BrushPreset(),
    Map<String, dynamic> settings = const {},
    Offset? focusDocument,
    ScribbleEraseRecognizer? recognizer,
    bool resetViewport = true,
    Size size = const Size(600, 500),
    Offset origin = Offset.zero,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.only(left: origin.dx, top: origin.dy),
              child: RepaintBoundary(
                key: captureKey,
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: NoteCanvas(
                    key: key,
                    editor: editor,
                    media: media,
                    viewport: viewport,
                    coordinator: coordinator,
                    brush: brush,
                    settings: settings,
                    recognizer: recognizer,
                    focusDocument: focusDocument,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    if (resetViewport && focusDocument == null) {
      viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
      await tester.pump();
    }
  }

  Future<void> close(WidgetTester tester) async {
    key.currentState?.cancel();
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repository.close();
  }
}

void main() {
  testWidgets('opening and rotation fill width on phones and tablets', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final h = await _CanvasHarness.create(
      notebook: Notebook.blank(width: 600, height: 900),
    );
    for (final size in [
      const Size(390, 844),
      const Size(844, 390),
      const Size(768, 1024),
      const Size(1366, 1024),
    ]) {
      await h.pump(tester, size: size, resetViewport: false);
      expect(h.viewport.scale, closeTo(size.width / 600, 1e-6));
      expect(h.viewport.documentToScreen(Offset.zero).dx, closeTo(0, 1e-6));
      expect(
        h.viewport.documentToScreen(const Offset(600, 0)).dx,
        closeTo(size.width, 1e-6),
      );
    }
    final boundary =
        h.captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('artifacts/reports/verification/donglan/full-width-tablet.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
    await h.close(tester);
  });

  testWidgets(
    'side panel preserves top position in width fit and manual zoom',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: Notebook.blank(width: 600, height: 900),
      );
      await h.pump(tester, resetViewport: false);
      h.viewport.pan(const Offset(0, -180));
      await h.pump(tester, size: const Size(300, 500), resetViewport: false);
      expect(h.viewport.scale, .5);
      expect(h.viewport.screenToDocument(Offset.zero).dy, closeTo(180, 1e-6));
      h.viewport.setTransform(
        scale: 1.8,
        rotation: .25,
        translation: const Offset(20, 30),
      );
      await h.pump(tester, size: const Size(500, 400), resetViewport: false);
      expect(h.viewport.scale, 1.8);
      expect(h.viewport.rotation, .25);
      expect(h.viewport.translation, const Offset(120, -20));
      await h.close(tester);
    },
  );

  testWidgets(
    'mixed page widths preserve zoom and manual fit remains available',
    (tester) async {
      final n = Notebook(
        id: 'mixed',
        title: 'mixed',
        pages: [
          NotePage(id: 'one', width: 600, height: 900),
          NotePage(id: 'two', width: 400, height: 600),
        ],
      );
      final h = await _CanvasHarness.create(notebook: n);
      await h.pump(tester, resetViewport: false);
      h.editor.setPage(1);
      await tester.pumpAndSettle();
      expect(h.viewport.scale, 1);
      const offset = Offset(100, 924);
      expect(h.viewport.documentToScreen(offset), Offset.zero);
      h.viewport.pan(const Offset(70, 20));
      h.key.currentState!.fit();
      await tester.pumpAndSettle();
      expect(h.viewport.scale, 1.5);
      expect(h.viewport.documentToScreen(offset), Offset.zero);
      await h.close(tester);
    },
  );
}

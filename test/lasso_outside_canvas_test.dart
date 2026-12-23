import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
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

NoteObject _rectangle({bool locked = false}) => NoteObject(
  id: 'rectangle',
  type: ObjectType.shape,
  position: const Offset(100, 100),
  width: 100,
  height: 100,
  shape: ShapeKind.rectangle,
  fillColor: 0xffc9dcd4,
  locked: locked,
);
Notebook _withObject(NoteObject object) => Notebook(
  id: 'test-note',
  title: '画布测试',
  pages: [
    NotePage(id: 'page', width: 400, height: 400, objects: [object]),
  ],
);

Future<void> _draw(
  WidgetTester tester,
  List<Offset> points, {
  int pointer = 10,
  PointerDeviceKind kind = PointerDeviceKind.stylus,
  int holdMs = 0,
}) async {
  final gesture = await tester.startGesture(
    points.first,
    pointer: pointer,
    kind: kind,
  );
  var time = 0;
  for (final point in points.skip(1)) {
    time += 40;
    await gesture.moveTo(point, timeStamp: Duration(milliseconds: time));
  }
  await gesture.up(timeStamp: Duration(milliseconds: time + holdMs + 10));
  await tester.pump();
}

void main() {
  testWidgets(
    'lasso starts and ends beyond paper, selects and deletes with undo',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      h.coordinator.selectPencilTool(InputTool.lasso);
      h.viewport.setTransform(scale: .7, translation: const Offset(120, 80));
      await tester.pump();
      final polygon = [
        const Offset(-40, -40),
        const Offset(440, -40),
        const Offset(440, 440),
        const Offset(-40, 440),
        const Offset(-40, -40),
      ];
      await _draw(tester, polygon.map(h.viewport.documentToScreen).toList());
      expect(h.editor.selection, {'rectangle'});
      h.editor.deleteSelection();
      expect(h.editor.page.objects, isEmpty);
      h.editor.undo();
      expect(h.editor.page.objects.single.id, 'rectangle');
      await h.close(tester);
    },
  );

  testWidgets(
    'outside lasso respects rotated scaled coordinates, but pen stays bounded',
    (tester) async {
      final h = await _CanvasHarness.create(
        notebook: _withObject(_rectangle()),
      );
      await h.pump(tester);
      h.viewport.setTransform(
        scale: .5,
        rotation: math.pi / 6,
        translation: const Offset(220, 70),
      );
      await tester.pump();
      final polygon = [
        const Offset(-30, 60),
        const Offset(240, 60),
        const Offset(240, 250),
        const Offset(-30, 250),
        const Offset(-30, 60),
      ];
      h.coordinator.selectPencilTool(InputTool.lasso);
      await _draw(tester, polygon.map(h.viewport.documentToScreen).toList());
      expect(h.editor.selection, {'rectangle'});
      h.editor.clearSelection();
      h.coordinator.selectPencilTool(InputTool.pen);
      await _draw(
        tester,
        [
          const Offset(-30, 20),
          const Offset(-20, 100),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.page.objects.length, 1);
      await h.close(tester);
    },
  );

  testWidgets(
    'continuous page gutter can begin lasso without selecting other page',
    (tester) async {
      final note = _withObject(_rectangle());
      final h = await _CanvasHarness.create(
        notebook: note.copyWith(
          pages: [
            ...note.pages,
            NotePage(
              id: 'second',
              width: 400,
              height: 400,
              objects: [_rectangle().copyWith(id: 'other')],
            ),
          ],
        ),
      );
      await h.pump(tester);
      h.coordinator.selectPencilTool(InputTool.lasso);
      h.viewport.setTransform(scale: .6, translation: const Offset(100, 50));
      await tester.pump();
      await _draw(
        tester,
        [
          const Offset(-20, 30),
          const Offset(230, 30),
          const Offset(230, 430),
          const Offset(-20, 430),
          const Offset(-20, 30),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.selection, {'rectangle'});
      expect(h.editor.pageIndex, 0);
      expect(h.editor.notebook.pages[1].objects.single.id, 'other');
      await h.close(tester);
    },
  );
  testWidgets(
    'one lasso selects three pages from gutter and keeps the unified drag',
    (tester) async {
      final note = Notebook(
        id: 'multi-widget',
        title: 'multi',
        pages: [
          for (var i = 0; i < 3; i++)
            NotePage(
              id: 'p$i',
              width: 200,
              height: 200,
              objects: [
                NoteObject(
                  id: 'ink$i',
                  type: ObjectType.ink,
                  position: const Offset(40, 40),
                  width: 50,
                  height: 50,
                  points: const [InkPoint(0, 0), InkPoint(50, 50)],
                ),
              ],
            ),
        ],
      );
      final h = await _CanvasHarness.create(notebook: note);
      await h.pump(tester, settings: const {'objectSnap': false});
      h.coordinator.selectPencilTool(InputTool.lasso);
      h.viewport.setTransform(scale: .6, translation: const Offset(100, 40));
      await tester.pump();
      await _draw(
        tester,
        const [
          Offset(-20, 210),
          Offset(-20, 20),
          Offset(120, 20),
          Offset(120, 570),
          Offset(-20, 570),
          Offset(-20, 210),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.selectionByPage, {
        'p0': {'ink0'},
        'p1': {'ink1'},
        'p2': {'ink2'},
      });
      expect(h.editor.selectedObjects, hasLength(3));
      final before = h.editor.notebook;
      await tester.runAsync(() async {
        final image =
            await (h.captureKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/frontend-toolbar-round/multipage-selection/three-pages.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await _draw(
        tester,
        const [
          Offset(65, 285),
          // Move 12 screen pixels, beyond the 7-pixel tap tolerance.
          Offset(85, 285),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.selectedObjects.map((o) => o.position.dx), [60, 60, 60]);
      expect(h.editor.undoCount, 1);
      h.editor.undo();
      await tester.pump();
      expect(h.editor.notebook.toJson(), before.toJson());
      expect(h.editor.selectedObjects, hasLength(3));
      h.editor.clearSelection();
      h.viewport.setTransform(
        scale: .6,
        rotation: .2,
        translation: const Offset(180, 20),
      );
      await tester.pump();
      await _draw(
        tester,
        const [
          Offset(-20, 210),
          Offset(-20, 20),
          Offset(120, 20),
          Offset(120, 570),
          Offset(-20, 570),
          Offset(-20, 210),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.selectionByPage, {
        'p0': {'ink0'},
        'p1': {'ink1'},
        'p2': {'ink2'},
      });
      await h.close(tester);
    },
  );

  testWidgets(
    'off-paper tap/lasso reselects preserved ink and cancelled blank edit restores all pages',
    (tester) async {
      final note = Notebook(
        id: 'outside-widget',
        title: 'outside',
        pages: [
          for (var i = 0; i < 2; i++)
            NotePage(
              id: 'p$i',
              width: 200,
              height: 200,
              objects: [
                NoteObject(
                  id: 'ink$i',
                  type: ObjectType.ink,
                  position: const Offset(20, 30),
                  width: 40,
                  height: 40,
                  points: const [InkPoint(0, 0), InkPoint(40, 40)],
                ),
              ],
            ),
        ],
      );
      final h = await _CanvasHarness.create(notebook: note);
      await h.pump(tester);
      h.viewport.setTransform(scale: .8, translation: const Offset(100, 40));
      await tester.pump();
      h.editor.selectIds({'ink0'});
      h.editor.beginTransaction();
      h.editor.moveSelectionAcrossPages(const Offset(-45, 0));
      h.editor.commitTransaction();
      h.editor.clearSelection();
      h.coordinator.selectPencilTool(InputTool.lasso);
      await tester.tapAt(h.viewport.documentToScreen(const Offset(-20, 35)));
      await tester.pump();
      expect(h.editor.selection, {'ink0'});
      h.editor.clearSelection();
      await _draw(
        tester,
        const [
          Offset(-35, 20),
          Offset(-5, 20),
          Offset(-5, 65),
          Offset(-35, 65),
          Offset(-35, 20),
        ].map(h.viewport.documentToScreen).toList(),
      );
      expect(h.editor.selection, {'ink0'});
      h.editor.selectLassoAcrossPages(const [
        Offset(-35, 20),
        Offset(100, 20),
        Offset(100, 320),
        Offset(-35, 320),
      ]);
      final saved = h.editor.selectionByPage;
      expect(h.editor.selectedObjects, hasLength(2));
      h.coordinator.selectPencilTool(InputTool.pen);
      final gesture = await tester.startGesture(
        h.viewport.documentToScreen(const Offset(160, 100)),
        kind: PointerDeviceKind.stylus,
      );
      await tester.pump();
      expect(h.editor.hasSelection, isFalse);
      await gesture.cancel();
      await tester.pump();
      expect(h.editor.selectionByPage, saved);
      h.viewport.pan(const Offset(0, -100));
      await tester.pump();
      expect(h.editor.selectionByPage, saved);
      await h.close(tester);
    },
  );
  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    testWidgets(
      'cross-page selection keeps the first blank-paper stroke and cancelled map $kind',
      (tester) async {
        final note = Notebook(
          id: 'focus-write',
          title: 'focus',
          pages: [
            for (var i = 0; i < 2; i++)
              NotePage(
                id: 'p$i',
                width: 200,
                height: 200,
                objects: [
                  NoteObject(
                    id: 'ink$i',
                    type: ObjectType.ink,
                    position: const Offset(20, 30),
                    width: 40,
                    height: 40,
                    points: const [InkPoint(0, 0), InkPoint(40, 40)],
                  ),
                ],
              ),
          ],
        );
        final h = await _CanvasHarness.create(
          notebook: note,
          fingerTool: InputTool.pen,
        );
        await h.pump(
          tester,
          settings: const {'shapeAssist': false, 'smartErase': false},
        );
        h.viewport.setTransform(scale: 1, translation: const Offset(80, 0));
        await tester.pump();
        h.editor.selectLassoAcrossPages(const [
          Offset(0, 0),
          Offset(100, 0),
          Offset(100, 320),
          Offset(0, 320),
        ]);
        final saved = h.editor.selectionByPage;
        final viewportBefore = h.viewport.snapshot;
        final start = h.viewport.documentToScreen(const Offset(150, 324));
        final first = await tester.startGesture(start, kind: kind, pointer: 20);
        await first.moveTo(
          start + const Offset(15, 0),
          timeStamp: const Duration(milliseconds: 40),
        );
        await tester.pump();
        expect(h.editor.pageIndex, 1);
        expect(h.editor.hasSelection, isFalse);
        await first.cancel();
        await tester.pump();
        expect(h.editor.selectionByPage, saved);
        expect(h.viewport.snapshot.translation, viewportBefore.translation);
        expect(h.viewport.snapshot.scale, viewportBefore.scale);
        h.editor.setPage(0, preserveSelection: true);
        await tester.pump();
        // Manual explicit focus navigation may reposition the viewport. Use the
        // currently rendered transform for the next real pointer sequence.
        await tester.pumpAndSettle();
        h.viewport.setTransform(scale: 1, translation: const Offset(80, 0));
        await tester.pump();
        await _draw(
          tester,
          const [
            Offset(150, 324),
            Offset(165, 324),
            Offset(175, 330),
          ].map(h.viewport.documentToScreen).toList(),
          kind: kind,
          pointer: 30,
        );
        expect(h.editor.pageIndex, 1);
        expect(h.editor.hasSelection, isFalse);
        expect(h.editor.notebook.pages[0].objects, hasLength(1));
        expect(h.editor.notebook.pages[1].objects, hasLength(2));
        final stroke = h.editor.notebook.pages[1].objects.last;
        expect(
          (stroke.position +
                  stroke.points.first.offset -
                  const Offset(150, 100))
              .distance,
          lessThan(.001),
        );
        await h.close(tester);
      },
    );
  }

  testWidgets(
    'second touch cancels a multi-page drag and restores every selected page',
    (tester) async {
      final note = Notebook(
        id: 'touch-cancel',
        title: 'cancel',
        pages: [
          for (var i = 0; i < 2; i++)
            NotePage(
              id: 'p$i',
              width: 200,
              height: 200,
              objects: [
                NoteObject(
                  id: 'ink$i',
                  type: ObjectType.ink,
                  position: const Offset(40, 40),
                  width: 40,
                  height: 40,
                  points: const [InkPoint(0, 0), InkPoint(40, 40)],
                ),
              ],
            ),
        ],
      );
      final h = await _CanvasHarness.create(notebook: note);
      await h.pump(tester, settings: const {'objectSnap': false});
      h.viewport.setTransform(scale: 1, translation: const Offset(80, 0));
      await tester.pump();
      h.editor.selectLassoAcrossPages(const [
        Offset(20, 20),
        Offset(100, 20),
        Offset(100, 320),
        Offset(20, 320),
      ]);
      final before = h.editor.notebook;
      final saved = h.editor.selectionByPage;
      final one = await tester.startGesture(
        h.viewport.documentToScreen(const Offset(60, 280)),
        pointer: 41,
      );
      await one.moveBy(
        const Offset(15, 0),
        timeStamp: const Duration(milliseconds: 40),
      );
      await tester.pump();
      expect(h.editor.hasTransaction, isTrue);
      final two = await tester.createGesture(pointer: 42);
      await two.down(
        const Offset(250, 350),
        timeStamp: const Duration(milliseconds: 60),
      );
      await tester.pump();
      expect(h.editor.hasTransaction, isFalse);
      expect(h.editor.selectionByPage, saved);
      expect(h.editor.notebook.toJson(), before.toJson());
      await two.up(timeStamp: const Duration(milliseconds: 300));
      await one.up(timeStamp: const Duration(milliseconds: 320));
      await tester.pump();
      expect(h.editor.selectionByPage, saved);
      expect(h.editor.undoCount, 0);
      await h.close(tester);
    },
  );
}

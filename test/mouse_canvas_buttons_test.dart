import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class _Harness {
  _Harness(this.repository);
  final LibraryRepository repository;
  static Future<_Harness> create() async =>
      _Harness(await LibraryRepository.open(store: MemoryKeyValueStore()));
  late final media = MediaService(repository);
  final editor = EditorController(
    Notebook(
      id: 'mouse-note',
      title: 'Mouse',
      pages: [
        NotePage(
          id: 'page',
          width: 400,
          height: 400,
          objects: [
            NoteObject(
              id: 'a',
              type: ObjectType.shape,
              position: const Offset(100, 100),
              width: 70,
              height: 70,
              shape: ShapeKind.rectangle,
              fillColor: 0xff88aabb,
            ),
            NoteObject(
              id: 'b',
              type: ObjectType.shape,
              position: const Offset(220, 100),
              width: 70,
              height: 70,
              shape: ShapeKind.rectangle,
              fillColor: 0xff88aabb,
            ),
          ],
        ),
      ],
    ),
  );
  final viewport = ViewportController();
  final key = GlobalKey<NoteCanvasState>();
  late final coordinator = InteractionCoordinator(
    viewport: viewport,
    fingerTool: InputTool.eraser,
    onAction: (action) => key.currentState!.handleAction(action),
    isSelectedHit: (point) => key.currentState!.selectedHit(point),
  );

  Future<void> pump(WidgetTester tester, {bool transparent = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              height: 500,
              child: NoteCanvas(
                key: key,
                editor: editor,
                media: media,
                viewport: viewport,
                coordinator: coordinator,
                brush: const BrushPreset(),
                settings: const {},
                recognizer: null,
                transparentBackdrop: transparent,
              ),
            ),
          ),
        ),
      ),
    );
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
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

  void expectTools() {
    expect(coordinator.pencilTool, InputTool.pen);
    expect(coordinator.temporaryEraser.preferredTool, InputTool.pen);
    expect(coordinator.fingerTool, InputTool.eraser);
  }
}

Future<void> _mouse(
  WidgetTester tester,
  List<Offset> points,
  int buttons,
) async {
  final gesture = await tester.startGesture(
    points.first,
    kind: PointerDeviceKind.mouse,
    buttons: buttons,
  );
  for (var i = 1; i < points.length; i++) {
    await gesture.moveTo(points[i], timeStamp: Duration(milliseconds: i * 20));
  }
  await gesture.up(timeStamp: Duration(milliseconds: points.length * 20));
  await tester.pump();
}

void main() {
  testWidgets(
    'primary mouse draws with configured tool after temporary buttons',
    (tester) async {
      final h = await _Harness.create();
      await h.pump(tester);
      await _mouse(tester, [
        const Offset(350, 250),
        const Offset(365, 270),
      ], kPrimaryMouseButton);
      expect(
        h.editor.page.objects.where((o) => o.type == ObjectType.ink),
        hasLength(1),
      );
      h.expectTools();
      h.coordinator.selectPencilTool(InputTool.eraser);
      await _mouse(tester, [
        const Offset(350, 250),
        const Offset(365, 270),
      ], kPrimaryMouseButton);
      expect(
        h.editor.page.objects.where((o) => o.type == ObjectType.ink),
        isEmpty,
      );
      expect(h.coordinator.pencilTool, InputTool.eraser);
      await h.close(tester);
    },
  );

  testWidgets(
    'secondary click selects and secondary drag lassos even from existing selection',
    (tester) async {
      final h = await _Harness.create();
      await h.pump(tester);
      await _mouse(tester, [const Offset(130, 130)], kSecondaryMouseButton);
      expect(h.editor.selection, {'a'});
      // Begin inside the old selection: secondary must not borrow its move handle.
      await _mouse(tester, [
        const Offset(130, 130),
        const Offset(200, 75),
        const Offset(310, 75),
        const Offset(310, 190),
        const Offset(200, 190),
        const Offset(130, 130),
      ], kSecondaryMouseButton);
      expect(h.editor.selection, contains('b'));
      expect(h.editor.page.objects[0].position, const Offset(100, 100));
      expect(h.editor.page.objects[1].position, const Offset(220, 100));
      expect(h.editor.page.objects, hasLength(2));
      h.expectTools();
      await _mouse(tester, [
        const Offset(350, 250),
        const Offset(365, 270),
      ], kPrimaryMouseButton);
      expect(
        h.editor.page.objects.where((o) => o.type == ObjectType.ink),
        hasLength(1),
      );
      h.expectTools();
      await h.close(tester);
    },
  );

  testWidgets(
    'middle pans over selected object without transforming or clearing selection',
    (tester) async {
      final h = await _Harness.create();
      await h.pump(tester);
      await _mouse(tester, [const Offset(130, 130)], kSecondaryMouseButton);
      await _mouse(tester, [
        const Offset(130, 130),
        const Offset(170, 160),
      ], kMiddleMouseButton);
      expect(h.viewport.translation, const Offset(40, 30));
      expect(h.editor.selection, {'a'});
      expect(h.editor.page.objects[0].position, const Offset(100, 100));
      // A middle click on blank paper is navigation-only, not selection dismissal.
      await _mouse(tester, [const Offset(350, 300)], kMiddleMouseButton);
      expect(h.editor.selection, {'a'});
      h.expectTools();
      final pan = await tester.startGesture(
        const Offset(350, 300),
        kind: PointerDeviceKind.mouse,
        buttons: kMiddleMouseButton,
      );
      await pan.moveBy(const Offset(20, 10));
      await pan.cancel();
      await tester.pump();
      expect(h.coordinator.hasActiveTransaction, isFalse);
      h.expectTools();
      await h.close(tester);
    },
  );

  testWidgets(
    'secondary cancelled lasso preserves objects and allows next primary stroke',
    (tester) async {
      final h = await _Harness.create();
      await h.pump(tester);
      final gesture = await tester.startGesture(
        const Offset(50, 50),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.moveTo(const Offset(330, 200));
      await gesture.cancel();
      await tester.pump();
      expect(h.editor.page.objects, hasLength(2));
      expect(h.coordinator.hasActiveTransaction, isFalse);
      h.expectTools();
      await _mouse(tester, [
        const Offset(350, 250),
        const Offset(365, 270),
      ], kPrimaryMouseButton);
      expect(
        h.editor.page.objects.where((o) => o.type == ObjectType.ink),
        hasLength(1),
      );
      await h.close(tester);
    },
  );

  testWidgets('mouse overrides leave stylus touch and wheel routes unchanged', (
    tester,
  ) async {
    final h = await _Harness.create();
    await h.pump(tester);
    final stylus = await tester.startGesture(
      const Offset(350, 250),
      kind: PointerDeviceKind.stylus,
      buttons: kSecondaryStylusButton,
    );
    await stylus.moveTo(const Offset(365, 270));
    await stylus.up();
    await tester.pump();
    expect(
      h.editor.page.objects.where((o) => o.type == ObjectType.ink),
      hasLength(1),
    );
    final finger = await tester.startGesture(
      const Offset(350, 250),
      kind: PointerDeviceKind.touch,
    );
    await finger.moveTo(const Offset(365, 270));
    await finger.up();
    await tester.pump();
    expect(
      h.editor.page.objects.where((o) => o.type == ObjectType.ink),
      isEmpty,
    );
    final beforeScale = h.viewport.scale;
    final beforeTranslation = h.viewport.translation;
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        position: Offset(350, 250),
        scrollDelta: Offset(0, 30),
      ),
    );
    await tester.pump();
    expect(
      h.viewport.scale != beforeScale ||
          h.viewport.translation != beforeTranslation,
      isTrue,
    );
    h.expectTools();
    await h.close(tester);
  });

  testWidgets('temporary mouse actions do not consume an armed Pencil eraser', (
    tester,
  ) async {
    final h = await _Harness.create();
    await h.pump(tester);
    h.coordinator.pencilDoubleTap();
    expect(h.coordinator.temporaryEraser.isTemporary, isTrue);
    await _mouse(tester, [const Offset(130, 130)], kSecondaryMouseButton);
    expect(h.editor.selection, {'a'});
    final pan = await tester.startGesture(
      const Offset(130, 130),
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await pan.moveBy(const Offset(20, 10));
    await pan.cancel();
    await tester.pump(const Duration(milliseconds: 700));
    expect(h.coordinator.temporaryEraser.isTemporary, isTrue);
    expect(h.coordinator.temporaryEraser.preferredTool, InputTool.pen);
    expect(h.coordinator.fingerTool, InputTool.eraser);
    await h.close(tester);
  });

  testWidgets('transparent backdrop only changes canvas desk color', (
    tester,
  ) async {
    final h = await _Harness.create();
    await h.pump(tester, transparent: true);
    final boxes = tester.widgetList<ColoredBox>(
      find.descendant(
        of: find.byType(NoteCanvas),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(boxes.first.color, Colors.transparent);
    expect(h.editor.page.width, 400);
    expect(h.editor.page.objects, hasLength(2));
    await h.close(tester);
  });
}

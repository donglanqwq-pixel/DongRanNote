import 'package:flutter/gestures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets('selection snap uses gesture intent and resets after cancel', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final editor = EditorController(
      Notebook(
        id: 'n',
        title: 'snap',
        pages: [
          NotePage(
            id: 'a',
            width: 400,
            height: 400,
            objects: [
              NoteObject(
                id: 'shape',
                type: ObjectType.shape,
                position: const Offset(30, 30),
                width: 100,
                height: 100,
              ),
            ],
          ),
        ],
      ),
    );
    final viewport = ViewportController();
    final key = GlobalKey<NoteCanvasState>();
    final coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.move,
      pencilTool: InputTool.move,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (p) =>
          key.currentState?.selectedHit(p) ?? editor.selectedHit(p),
    );
    editor.selectIds({'shape'});
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          home: Scaffold(
            body: NoteCanvas(
              key: key,
              editor: editor,
              media: media,
              viewport: viewport,
              coordinator: coordinator,
              brush: const BrushPreset(),
              settings: const {},
              recognizer: null,
            ),
          ),
        ),
      ),
    );
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
    void action(GestureActionKind kind, double dx, int ms) {
      key.currentState!.handleAction(
        GestureAction(
          kind: kind,
          tool: InputTool.move,
          device: InputDevice.mouse,
          samples: [
            PointerSample(
              pointer: 1,
              position: Offset(80 + dx, 80),
              timeStamp: Duration(milliseconds: ms),
              device: InputDevice.mouse,
            ),
          ],
        ),
      );
    }

    action(GestureActionKind.begin, 0, 0);
    action(GestureActionKind.update, 3, 100);
    action(GestureActionKind.commit, 3, 120);
    expect(editor.page.objects.single.position, const Offset(30, 30));
    expect(editor.undoCount, 0);
    Future<void> shot(String name) => tester.runAsync(() async {
      final image =
          await (capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final raster = img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: bytes.buffer,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
        final file = File(
          'artifacts/reports/verification/selection-snap-20261125/$name.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
      } finally {
        image.dispose();
      }
    });
    await tester.pump();
    await shot('start');
    final drag = await tester.startGesture(
      const Offset(80, 80),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(
      const Offset(140, 80),
      timeStamp: const Duration(milliseconds: 16),
    );
    await tester.pump();
    expect(editor.page.objects.single.position.dx, 90);
    await shot('fast');
    for (var i = 1; i <= 5; i++) {
      await drag.moveTo(
        Offset(140 + i * 1.0, 80),
        timeStamp: Duration(milliseconds: 16 + i * 80),
      );
      await tester.pump();
    }
    await shot('fine');
    await drag.up(timeStamp: const Duration(milliseconds: 440));
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.page.objects.single.position, const Offset(30, 30));

    action(GestureActionKind.begin, 0, 200);
    action(GestureActionKind.update, 8, 360);
    action(GestureActionKind.update, 12, 440);
    expect(editor.page.objects.single.position.dx, 46);
    action(GestureActionKind.cancel, 12, 450);
    expect(editor.page.objects.single.position, const Offset(30, 30));
    expect(editor.undoCount, 0);

    action(GestureActionKind.begin, 0, 500);
    action(GestureActionKind.update, 39, 516);
    expect(editor.page.objects.single.position.dx, 69);
    action(GestureActionKind.commit, 39, 520);
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.page.objects.single.position, const Offset(30, 30));

    // Exercise real pointer routing too: a click cannot snap a selected object.
    final gesture = await tester.startGesture(
      const Offset(80, 80),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(
      const Offset(83, 80),
      timeStamp: const Duration(milliseconds: 50),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 60));
    expect(editor.page.objects.single.position, const Offset(30, 30));
    expect(editor.undoCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    media.dispose();
    editor.dispose();
    viewport.dispose();
  });
}

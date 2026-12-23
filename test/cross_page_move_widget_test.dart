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

void main() {
  testWidgets('cross page touch drag preserves viewport on release and undo', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final editor = EditorController(
      Notebook(
        id: 'n',
        title: 'move',
        pages: [
          NotePage(
            id: 'a',
            width: 200,
            height: 200,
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
          NotePage(id: 'b', width: 200, height: 200),
        ],
      ),
    );
    final viewport = ViewportController();
    final key = GlobalKey<NoteCanvasState>();
    final coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.lasso,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
    editor.selectIds({'shape'});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 500,
              child: NoteCanvas(
                recognizer: null,
                key: key,
                editor: editor,
                media: media,
                viewport: viewport,
                coordinator: coordinator,
                brush: const BrushPreset(),
                settings: const {'objectSnap': false},
              ),
            ),
          ),
        ),
      ),
    );
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
    final before = viewport.snapshot;
    final gesture = await tester.startGesture(
      const Offset(80, 80),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveTo(const Offset(80, 120));
    await tester.pump();
    await gesture.moveTo(const Offset(80, 304));
    await tester.pump();
    expect(editor.hasTransaction, isTrue);
    await gesture.up();
    for (var i = 0; i < 18; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewport.translation, before.translation);
      expect(viewport.scale, before.scale);
      expect(viewport.rotation, before.rotation);
    }
    expect(editor.hasTransaction, isFalse);
    expect(editor.pageIndex, 0);
    expect(editor.notebook.pages[0].objects, isEmpty);
    expect(editor.notebook.pages[1].objects, hasLength(1));
    expect(editor.undoCount, 1);
    editor.undo();
    await tester.pump();
    expect(editor.pageIndex, 0);
    expect(
      editor.notebook.pages[0].objects.single.position,
      const Offset(30, 30),
    );
    expect(editor.notebook.pages[1].objects, isEmpty);
    editor.setPage(1);
    await tester.pumpAndSettle();
    expect(viewport.translation, isNot(before.translation));
    await tester.pumpWidget(const SizedBox.shrink());
    media.dispose();
    editor.dispose();
    viewport.dispose();
  });
}

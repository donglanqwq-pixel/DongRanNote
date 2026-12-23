import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets(
    'secondary paste keeps copied objects editable on another page',
    (tester) async {
      const channel = MethodChannel('lightweight_notes/files');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'clipboardRevision' ? 'system:initial' : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.binding.setSurfaceSize(const Size(768, 1024));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      EditorController.sharedClipboard.clear();
      addTearDown(EditorController.sharedClipboard.clear);
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final note = Notebook(
        id: 'copy-touch',
        title: '复制测试',
        pages: [
          NotePage(
            id: 'first',
            objects: [
              NoteObject(
                id: 'source',
                type: ObjectType.shape,
                position: const Offset(30, 30),
                width: 80,
                height: 80,
                shape: ShapeKind.rectangle,
              ),
            ],
          ),
          NotePage(id: 'second'),
        ],
      );
      await repository.saveNotebook(note);
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repository, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      expect(find.byKey(const ValueKey('paste-copied-objects')), findsNothing);
      editor.selectIds(['source']);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('复制到笔记内剪贴板'));
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsOneWidget);
      expect(find.byKey(const ValueKey('paste-copied-objects')), findsNothing);
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      final paste = find.byTooltip('粘贴');
      expect(paste, findsOneWidget);
      editor.setPage(1);
      await tester.pump();
      await tester.tap(paste);
      await tester.pumpAndSettle();
      expect(editor.page.objects, hasLength(1));
      expect(editor.page.objects.single.id, isNot('source'));
      expect(editor.notebook.pages.first.objects.single.id, 'source');
      editor.undo();
      expect(editor.page.objects, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await repository.flush();
    },
  );
}

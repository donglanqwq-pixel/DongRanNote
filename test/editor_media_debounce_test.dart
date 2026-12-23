import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets('real editor parent preserves viewport media debounce', (
    tester,
  ) async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final note = Notebook(
      id: 'parent-media-probe',
      title: 'Media planning',
      pages: [
        for (var i = 0; i < 30; i++)
          NotePage(
            id: 'page-$i',
            width: 600,
            height: 800,
            objects: [
              NoteObject(
                id: 'ink-$i',
                type: ObjectType.ink,
                points: const [InkPoint(100, 120), InkPoint(160, 180)],
              ),
            ],
          ),
      ],
    );
    await repository.saveNotebook(note);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repository, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
    final config = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    config.editor.selectIds(['ink-0']);
    await tester.pumpAndSettle();
    final viewport = config.viewport;
    final start = viewport.snapshot;
    final before = canvas.mediaPlanCount;
    try {
      for (var i = 1; i <= 6; i++) {
        viewport.setTransform(
          scale: start.scale + i * .05,
          rotation: start.rotation,
          translation: start.translation,
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      final during = canvas.mediaPlanCount;
      await tester.pump(const Duration(milliseconds: 160));
      final after = canvas.mediaPlanCount;
      // ignore: avoid_print
      print(
        'MEDIA_PARENT_PROBE pages=${config.editor.notebook.pages.length} frames=6 before=$before during=$during after=$after',
      );
      expect(
        during,
        before,
        reason: 'Viewport-only parent rebuild must not force immediate O(objects) scans.',
      );
      expect(
        after,
        before + 1,
        reason: 'Plan once after the final viewport state settles.',
      );
      config.editor.addObject(
        NoteObject(id: 'new-text', type: ObjectType.text, text: 'edit'),
      );
      await tester.pump();
      expect(
        canvas.mediaPlanCount,
        after + 1,
        reason: 'Document edits still plan immediately.',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await repository.close();
    }
  });
}

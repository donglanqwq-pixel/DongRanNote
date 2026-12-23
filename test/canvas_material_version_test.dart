import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'canvas_pencil_history_test.dart' as f;

void main() {
  testWidgets(
    'saved v2 pencil writes the current material through canvas without changing history',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      const saved = BrushPreset(
        kind: BrushKind.pencil,
        inkVersion: 2,
        width: 8,
        opacity: .7,
      );
      final old = createInkStroke(const [
        InkPoint(250, 250),
        InkPoint(280, 250),
      ], saved);
      final notebook = Notebook(
        id: 'history',
        title: 'history',
        pages: [
          NotePage(id: 'p', width: 400, height: 400, objects: [old]),
        ],
      );
      final h = f.Harness(repo, notebook: notebook, brush: saved);
      await h.pump(tester);
      await tester.sendEventToBinding(f.down(1));
      await tester.pump();
      await tester.sendEventToBinding(f.move(1));
      await tester.pump();
      expect(h.key.currentState!.previewSampleCount, greaterThan(0));
      await tester.sendEventToBinding(f.up(1));
      await tester.pump();
      await h.key.currentState!.settleInput();
      await tester.pump();
      final fresh = h.editor.page.objects.last;
      expect(fresh.inkVersion, currentInkVersion);
      expect(fresh.strokeWidth, saved.width);
      expect(fresh.opacity, saved.opacity);
      expect(h.editor.page.objects.first, same(old));
      expect(old.inkVersion, 2);
      await h.close(tester);
    },
  );
}

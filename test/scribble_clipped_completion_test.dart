import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'support/clipped_loop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('complete a clipped loop without borrowing its untouched neighbor', () {
    for (final subdivisions in [1, 20, 30]) {
      final f = clippedLoopFixture(subdivisions: subdivisions);
      for (final source in [
        [f.loop, f.anchor, f.protected],
        [f.protected, f.anchor, f.loop],
      ]) {
        final result = eraseScribbleInk(source, f.sweep);
        expect(result.aborted, false);
        expect(result.objects, [same(f.protected)]);
      }
    }
  });

  test('extra distance-budget rejection preserves ordinary cuts', () {
    final f = clippedLoopFixture(sweepSubdivisions: 72);
    final result = eraseScribbleInk([f.loop, f.anchor, f.protected], f.sweep);
    expect(result.aborted, false);
    expect(result.objects.any((o) => o.id == f.anchor.id), false);
    expect(result.objects.any((o) => o.id == f.loop.id), true);
    expect(result.objects, contains(same(f.protected)));
  });

  test('missing optional context preserves ordinary cuts', () {
    final f = clippedLoopFixture();
    final oversized = NoteObject(
      id: 'outside-context-budget',
      type: ObjectType.ink,
      // Outside the erase but within its required local scale-support context.
      // A remote page object no longer makes the local context unavailable.
      position: const Offset(120, 88),
      width: 1,
      height: 1,
      points: List.generate(25001, (_) => const InkPoint(0, 0)),
      smoothing: 0,
    );
    final result = eraseScribbleInk([
      f.loop,
      f.anchor,
      f.protected,
      oversized,
    ], f.sweep);
    expect(result.aborted, false);
    expect(result.objects.any((o) => o.id == f.anchor.id), false);
    expect(result.objects.any((o) => o.id == f.loop.id), true);
    expect(result.objects, contains(same(f.protected)));
    expect(result.objects, contains(same(oversized)));
  });

  test('completion keeps the single erase transaction', () {
    final f = clippedLoopFixture();
    final original = [f.loop, f.anchor, f.protected];
    final editor = EditorController(
      Notebook(
        id: 'completion',
        title: 'completion',
        pages: [NotePage(id: 'page', objects: original)],
      ),
    );
    addTearDown(editor.dispose);
    expect(editor.eraseScribble(f.sweep), true);
    expect(editor.page.objects, [same(f.protected)]);
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.page.objects, original);
    editor.redo();
    expect(editor.page.objects, [same(f.protected)]);
  });
}

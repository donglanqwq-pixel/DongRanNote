import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

const _region = [Offset(30, 30), Offset(70, 30), Offset(70, 70), Offset(30, 70), Offset(30, 30)];

NoteObject _oversized() => NoteObject(id: 'over-budget', type: ObjectType.ink, width: 100, height: 100,
    points: List.filled(250001, const InkPoint(50, 50)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('unresolved geometry preserves the whole input and reports abort', () {
    final objects = [_oversized()];
    final result = eraseScribbleInk(objects, _region);
    expect(result.aborted, isTrue);
    expect(result.changed, isFalse);
    expect(identical(result.objects, objects), isTrue);
    expect(result.affectedStrokes, 0);
  });

  test('a later page abort discards staged earlier deletion and history', () {
    final target = createInkStroke(const [InkPoint(45, 50), InkPoint(55, 50)],
        const BrushPreset(width: 2), id: 'target');
    expect(eraseScribbleInk([target], _region).changed, isTrue);
    final note = Notebook.blank(title: 'atomic').copyWith(pages: [
      NotePage(id: 'first', objects: [target]),
      NotePage(id: 'second', objects: [_oversized()]),
    ]);
    final editor = EditorController(note);
    addTearDown(editor.dispose);
    final before = editor.notebook;
    final changed = editor.eraseScribbleAcrossPages({0: [_region], 1: [_region]});
    expect(changed, isFalse);
    expect(identical(editor.notebook, before), isTrue);
    expect(editor.canUndo, isFalse);
    expect(identical(editor.notebook.pages.first.objects.single, target), isTrue);
  });
}

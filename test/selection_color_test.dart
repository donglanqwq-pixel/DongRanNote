import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test('multi-selection recolors only unlocked ink in one undo operation', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.addObjects([
      NoteObject(id: 'a', type: ObjectType.ink, color: 0xff112233),
      NoteObject(id: 'b', type: ObjectType.ink, color: 0xff445566),
      NoteObject(id: 'locked', type: ObjectType.ink, locked: true),
      NoteObject(id: 'image', type: ObjectType.image),
      NoteObject(id: 'text', type: ObjectType.text),
    ], select: true);
    final original = editor.page.objects.map((object) => object.color).toList();
    editor.recolorSelectedStrokes(0xff778899);
    expect(editor.page.objects.take(2).map((object) => object.color),
        [0xff778899, 0xff778899]);
    expect(editor.page.objects.skip(2).map((object) => object.color),
        original.skip(2));
    editor.undo();
    expect(editor.page.objects.map((object) => object.color), original);
  });

  test('same color and fully locked selection do not add undo entries', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.addObjects([
      NoteObject(id: 'a', type: ObjectType.ink, color: 0xff112233),
      NoteObject(id: 'b', type: ObjectType.ink, locked: true),
    ], select: true);
    editor.selectIds(['a']);
    final before = editor.undoCount;
    editor.recolorSelectedStrokes(0xff112233);
    expect(editor.undoCount, before);
    editor.selectIds(['b']);
    editor.recolorSelectedStrokes(0xffabcdef);
    expect(editor.undoCount, before);
  });

  test('linked page ink recolors together and undo restores both pages', () {
    final note = Notebook.blank();
    final first = NoteObject(id: 'a', type: ObjectType.ink,
        color: 0xff112233, crossPageId: 'link');
    final second = first.copyWith(id: 'b');
    final editor = EditorController(note.copyWith(pages: [
      NotePage(id: 'p1', objects: [first]),
      NotePage(id: 'p2', objects: [second]),
    ]));
    addTearDown(editor.dispose);
    editor.selectIds(['a']);
    editor.recolorSelectedStrokes(0xffabcdef);
    expect(editor.notebook.pages.map((page) => page.objects.single.color),
        [0xffabcdef, 0xffabcdef]);
    editor.undo();
    expect(editor.notebook.pages.map((page) => page.objects.single.color),
        [0xff112233, 0xff112233]);
  });

  test('duplicate remaps group ids without changing originals or clipboard', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.addObjects([
      NoteObject(id: 'a', type: ObjectType.ink, groupId: 'old'),
      NoteObject(id: 'b', type: ObjectType.ink, groupId: 'old'),
    ], select: true);
    editor.copySelection();
    editor.cloneSelection();
    expect(editor.page.objects.length, 4);
    expect(editor.page.objects.take(2).map((object) => object.groupId), ['old', 'old']);
    final copies = editor.selectedObjects;
    expect(copies.length, 2);
    expect(copies.first.groupId, isNot('old'));
    expect(copies.first.groupId, copies.last.groupId);
    expect(editor.clipboard.objects.map((object) => object.id), ['a', 'b']);
    editor.undo();
    expect(editor.page.objects.map((object) => object.id), ['a', 'b']);
  });
}

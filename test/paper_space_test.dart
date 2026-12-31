import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';

NoteObject _mark(String id, double y) => NoteObject(
  id: id,
  type: ObjectType.shape,
  position: Offset(10, y - 5),
  width: 12,
  height: 10,
);
NotePage _page() => NotePage(
  id: 'p',
  objects: [_mark('a', 78), _mark('b', 350), _mark('c', 640)],
);

void main() {
  test('two folds, order-independent restore, native round trip and source viewport', () {
    final opened = _page().insertFold(200, 110).insertFold(530, 160);
    expect(opened.height, 1112);
    expect(opened.sourceHeight, 842);
    expect(opened.folds.map((f) => f.y), [200, 420]);
    expect(opened.objects.map((o) => o.center.dy), [78, 460, 910]);
    expect(opened.paperBands.map((s) => s.offset), [0, 110, 270]);
    expect(
      opened.sourceRegion(const Rect.fromLTRB(0, 233, 100, 245)).isEmpty,
      isTrue,
    );
    expect(
      opened.sourceRegion(const Rect.fromLTRB(0, 180, 100, 733)),
      const Rect.fromLTRB(0, 180, 100, 463),
    );
    final edited = opened.appendObjects([
      _mark('d', 255),
      _mark('e', 540),
      _mark('f', 211),
      _mark('g', 847),
    ]);
    final closed = edited.withFoldsExpanded(false);
    expect(closed.objects.map((o) => o.id), ['a', 'b', 'c', 'g']);
    expect(closed.objects.map((o) => o.center.dy), [78, 350, 640, 577]);
    var result = NotePage.fromJson(closed.toJson());
    for (final f in edited.folds) {
      result = result.toggleFold(f.id);
    }
    expect(result.toJson(), edited.toJson());
    expect(closed.withFoldsExpanded(true).toJson(), edited.toJson());
  });

  test('answer faces share question and gap, independent writing and undo', () {
    final editor = EditorController(
      Notebook(id: 'n', title: 'test', pages: [_page()]),
    );
    addTearDown(editor.dispose);
    editor.changePaper(editor.page.insertFold(200, 120), '展开');
    editor.addObject(_mark('d', 230), select: true);
    editor.changePaper(editor.page.addFace(), '新建');
    expect(editor.hasSelection, isFalse);
    expect(editor.page.objects, isEmpty);
    expect(editor.page.height, 962);
    editor.addObject(_mark('e', 229));
    final first = editor.page.switchFace(0);
    expect(first.objects.last.id, 'd');
    expect(first.faces[1].objects.single.id, 'e');
    editor.changePaper(first.withFoldsExpanded(false), '收起');
    expect(editor.page.objects.map((o) => o.id), ['a', 'b', 'c']);
    expect(editor.page.switchFace(1).objects, isEmpty);
    expect(
      () => editor.page.removeEmptyFold(first.folds.first.id),
      throwsFormatException,
    );
    final second = editor.page.removeActiveFace().withFoldsExpanded(true);
    expect(second.objects.single.id, 'e');
    editor.undo();
    expect(editor.page.objects.single.id, 'e');
    editor.redo();
    expect(editor.page.withFoldsExpanded(true).toJson(), first.toJson());
  });

  test('the stroke growing a gap and the growth share one undo; new pages use base dimensions', () {
    final editor = EditorController(
      Notebook(id: 'n', title: 'test', pages: [_page().insertFold(210, 120)]),
    );
    addTearDown(editor.dispose);
    final initial = editor.page;
    editor.addInk([
      const InkPoint(20, 308),
      const InkPoint(48, 319),
    ], const BrushPreset());
    expect(editor.page.height, initial.height + 120);
    expect(editor.page.objects[1].center.dy, 590);
    expect(editor.page.objects.last.center.dy, closeTo(313.5, 1));
    editor.undo();
    expect(editor.page.toJson(), initial.toJson());
    editor.redo();
    editor.addPage();
    expect(editor.page.height, 842);
    expect(editor.page.folds, isEmpty);
  });

  test('resize preserves local positions in folded work and source coordinates elsewhere', () {
    final page = _page().insertFold(201, 90).appendObjects([_mark('d', 229)]);
    final shrunk = page.resizeSource(420, 595);
    expect(shrunk.height, 685);
    expect(
      shrunk.objects.last.center.dy - shrunk.folds.single.y,
      closeTo(28, .0001),
    );
    expect(shrunk.withFoldsExpanded(false).objects[1].center.dy, 350);
    final back = shrunk.resizeSource(595, 842);
    for (final (i, o) in page.objects.indexed) {
      expect(back.objects[i].center.dy, closeTo(o.center.dy, .001));
    }
  });
}

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/reusable_content.dart';

void main() {
  test(
    'template instances keep paper and content, remap identities and undo once',
    () {
      final template = Notebook(
        id: 'template',
        title: '公式页',
        kind: NotebookKind.template,
        pages: [
          NotePage(
            id: 'template-page',
            width: 420,
            height: 595,
            background: const PageBackground(
              kind: BackgroundKind.pdf,
              assetId: 'pdf',
            ),
            objects: [
              NoteObject(
                id: 'self',
                type: ObjectType.text,
                text: '返回本页',
                groupId: 'group',
                locked: true,
                link: NoteLink(
                  noteId: 'template',
                  pageId: 'template-page',
                  region: const Rect.fromLTWH(3, 4, 5, 6),
                ),
              ),
              NoteObject(
                id: 'external',
                type: ObjectType.text,
                text: '教材',
                groupId: 'group',
                link: NoteLink(noteId: 'book', pageId: 'chapter'),
              ),
            ],
          ),
        ],
      );
      final before = template.toJson();
      final target = EditorController(Notebook.blank());
      addTearDown(target.dispose);
      final page = instantiatePageTemplate(
        template,
        destinationNoteId: target.notebook.id,
      );
      final another = instantiatePageTemplate(
        template,
        destinationNoteId: target.notebook.id,
      );
      expect(page.id, isNot(template.pages.single.id));
      expect(another.id, isNot(page.id));
      expect(page.size, const Size(420, 595));
      expect(page.background, same(template.pages.single.background));
      expect(page.objects.first.locked, isTrue);
      expect(page.objects.first.groupId, page.objects.last.groupId);
      expect(page.objects.first.groupId, isNot('group'));
      expect(page.objects.first.link!.noteId, target.notebook.id);
      expect(page.objects.first.link!.pageId, page.id);
      expect(page.objects.last.link!.noteId, 'book');
      target.insertPages([page]);
      expect(target.page.id, page.id);
      expect(target.notebook.pages, hasLength(2));
      target.undo();
      expect(target.notebook.pages, hasLength(1));
      target.redo();
      expect(target.notebook.pages.last.id, page.id);
      expect(template.toJson(), before);
    },
  );

  test('cross-page selection becomes one editable material without altering clipboard', () {
    final object = NoteObject(
      id: 'first',
      type: ObjectType.shape,
      shape: ShapeKind.rectangle,
      width: 80,
      height: 60,
      position: const Offset(25, 40),
      groupId: 'original-group',
    );
    final second = object.copyWith(
      id: 'second',
      position: const Offset(40, 65),
    );
    final clipboard = EditorClipboard()..set([object]);
    final editor = EditorController(
      Notebook(
        id: 'source',
        title: 'source',
        pages: [
          NotePage(id: 'a', width: 300, height: 300, objects: [object]),
          NotePage(id: 'b', width: 300, height: 300, objects: [second]),
        ],
      ),
      clipboard: clipboard,
    );
    addTearDown(editor.dispose);
    editor.restoreSelection({
      'a': {'first'},
      'b': {'second'},
    });
    final selected = editor.selectedObjects;
    final original = editor.notebook;
    final material = captureMaterialPage(selected);
    expect(editor.notebook, same(original));
    expect(material.objects, hasLength(2));
    expect(unionBounds(material.objects)!.topLeft.distance, lessThan(1e-8));
    expect(
      material.objects.last.position - material.objects.first.position,
      selected.last.position - selected.first.position,
    );
    expect(material.objects.map((o) => o.crossPageId), everyElement(isNull));
    final before = material.toJson();
    final destination = EditorController(
      Notebook.blank(),
      clipboard: clipboard,
    );
    addTearDown(destination.dispose);
    final clipboardRevision = clipboard.revision;
    destination.insertMaterial(
      material.objects,
      center: const Offset(280, 400),
    );
    final copies = destination.selectedObjects;
    expect(copies, hasLength(2));
    expect(
      (unionBounds(copies)!.center - const Offset(280, 400)).distance,
      lessThan(1e-8),
    );
    expect(copies.first.groupId, copies.last.groupId);
    expect(copies.first.groupId, isNot('original-group'));
    expect(
      copies
          .map((o) => o.id)
          .toSet()
          .intersection(material.objects.map((o) => o.id).toSet()),
      isEmpty,
    );
    expect(clipboard.revision, clipboardRevision);
    expect(clipboard.objects.single, same(object));
    destination.undo();
    expect(destination.page.objects, isEmpty);
    destination.redo();
    expect(destination.page.objects, hasLength(2));
    expect(material.toJson(), before);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

// Count actual model reads, not elapsed time, to keep work bounds repeatable.
class _ObservedObject extends NoteObject {
  _ObservedObject(
    String id, {
    this.observedLink,
    String? group,
    super.position = Offset.zero,
  }) : super(
         id: id,
         type: ObjectType.shape,
         groupId: group,
         width: 10,
         height: 10,
       );

  final String? observedLink;
  static int linkReads = 0;
  static int positionReads = 0;

  @override
  Offset get position {
    positionReads++;
    return super.position;
  }

  @override
  String? get crossPageId {
    linkReads++;
    return observedLink;
  }
}

EditorController _fixture(int selectedCount, int unrelatedCount) =>
    EditorController(
      Notebook(
        id: 'batch-work',
        title: 'batch work',
        pages: [
          for (var page = 0; page < 2; page++)
            NotePage(
              id: 'p$page',
              width: 1000,
              height: 1000,
              objects: [
                for (var i = 0; i < selectedCount; i++)
                  _ObservedObject(
                    'selected$i',
                    observedLink: 'link$i',
                    position: Offset(i * 12, 30.0 + i - page * 1024),
                  ),
                for (var i = 0; i < unrelatedCount; i++)
                  _ObservedObject('other$i'),
              ],
            ),
        ],
      ),
    );

void main() {
  test(
    'selection reuses remote extents but sees new ink outside its paper',
    () {
      final remote = _ObservedObject(
        'remote',
        position: const Offset(100, 100),
      );
      final editor = EditorController(
        Notebook(
          id: 'hit',
          title: 'Hit',
          pages: [
            NotePage(id: 'a', width: 200, height: 200),
            NotePage(id: 'b', width: 200, height: 200, objects: [remote]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      // The second sheet starts at 224, but ink on it can extend above the gap.
      const point = Offset(30, 40);
      const around = [
        Offset(24, 35),
        Offset(45, 35),
        Offset(45, 55),
        Offset(24, 55),
      ];
      expect(editor.objectAtAcrossPages(point), isNull);
      _ObservedObject.positionReads = 0;
      editor.selectLassoAcrossPages(around);
      expect(editor.hasSelection, isFalse);
      expect(_ObservedObject.positionReads, 0);
      final outside = remote.copyWith(
        id: 'outside',
        position: const Offset(30, -184),
      );
      editor.addObjectsToPage('b', [outside]);
      expect(editor.objectAtAcrossPages(point), same(outside));
      editor.selectLassoAcrossPages(around);
      expect(editor.selectionForPage('b'), {'outside'});
      editor.undo();
      expect(editor.objectAtAcrossPages(point), isNull);
      editor.redo();
      expect(editor.objectAtAcrossPages(point), same(outside));
    },
  );

  test('drag previews do not revisit objects on unrelated papers', () {
    final distant = NotePage(
      id: 'distant',
      objects: [for (var i = 0; i < 100; i++) _ObservedObject('other$i')],
    );
    final object = NoteObject(
      id: 'target',
      type: ObjectType.shape,
      width: 10,
      height: 10,
    );
    final note = Notebook(
      id: 'drag',
      title: 'drag',
      pages: [
        NotePage(id: 'start', objects: [object]),
        NotePage(id: 'end'),
        distant,
      ],
    );
    final editor = EditorController(note);
    addTearDown(editor.dispose);
    editor.selectIds([object.id]);
    editor.beginTransaction();
    editor.moveSelectionAcrossPages(const Offset(0, 5));
    _ObservedObject.linkReads = 0;
    for (var i = 1; i <= 10; i++) {
      editor.moveSelectionAcrossPages(Offset(0, 90.0 * i));
    }
    editor.commitTransaction();
    expect(_ObservedObject.linkReads, 0);
    expect(editor.notebook.pages.last, same(distant));
    expect(
      editor.notebook.pages[1].objects.single.position,
      const Offset(0, 34),
    );
    editor.undo();
    expect(editor.page.objects.single, same(object));
    editor.deleteSelection();
    expect(editor.notebook.pages[1], same(note.pages[1]));
    expect(editor.notebook.pages.last, same(distant));
  });

  test('a local ID cannot hijack an unrelated cross-page link', () {
    final original = NoteObject(
      id: 'same',
      type: ObjectType.shape,
      width: 10,
      height: 10,
    );
    final other = original.copyWith(
      id: 'different',
      crossPageId: 'same',
      locked: true,
    );
    final editor = EditorController(
      Notebook(
        id: 'book',
        title: 'book',
        pages: [
          NotePage(id: 'a', objects: [original]),
          NotePage(id: 'b', objects: [other]),
        ],
      ),
    );
    addTearDown(editor.dispose);
    editor.selectIds(['same']);
    editor.beginTransaction();
    editor.moveSelectionAcrossPages(const Offset(0, 880));
    editor.commitTransaction();
    final target = editor.notebook.pages.last.objects;
    expect(target.first, same(other));
    expect(target.last.crossPageId, isNot('same'));
    editor.deleteSelection();
    expect(editor.notebook.pages.last.objects, [other]);
  });

  test('linked batch property edit scans the library once, not per object', () {
    const selectedCount = 64, unrelatedCount = 2000;
    final editor = _fixture(selectedCount, unrelatedCount);
    addTearDown(editor.dispose);
    editor.selectIds([for (var i = 0; i < selectedCount; i++) 'selected$i']);
    final before = editor.notebook;
    final replacements = [
      for (final object in editor.selectedObjects)
        object.copyWith(color: 0xff123456),
    ];
    _ObservedObject.linkReads = 0;
    editor.updateObjects(replacements);
    final reads = _ObservedObject.linkReads;
    // ignore: avoid_print
    print(
      'linked property: selected=$selectedCount unrelated=$unrelatedCount '
      'linkReads=$reads',
    );
    expect(reads, lessThan(30000));
    for (var page = 0; page < 2; page++) {
      final objects = editor.notebook.pages[page].objects;
      expect(
        objects.take(selectedCount).every((o) => o.color == 0xff123456),
        isTrue,
      );
      for (var i = selectedCount; i < objects.length; i++) {
        expect(identical(objects[i], before.pages[page].objects[i]), isTrue);
      }
    }
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.pages, before.pages);
    editor.redo();
    expect(editor.notebook.pages.last.objects.first.color, 0xff123456);
  });

  test('linked alignment filters removed objects in one pass', () {
    const selectedCount = 32, unrelatedCount = 1000;
    final editor = _fixture(selectedCount, unrelatedCount);
    addTearDown(editor.dispose);
    editor.selectIds([for (var i = 0; i < selectedCount; i++) 'selected$i']);
    final before = editor.notebook;
    _ObservedObject.linkReads = 0;
    editor.alignSelection('top');
    final reads = _ObservedObject.linkReads;
    // ignore: avoid_print
    print(
      'linked alignment: selected=$selectedCount unrelated=$unrelatedCount '
      'linkReads=$reads',
    );
    expect(reads, lessThan(30000));
    final top = objectBounds(before.pages.first.objects.first).top;
    expect(editor.selectedObjects.map((o) => objectBounds(o).top).toSet(), {
      top,
    });
    for (var page = 0; page < 2; page++) {
      for (final object in before.pages[page].objects.skip(selectedCount)) {
        expect(editor.notebook.pages[page].objects, contains(same(object)));
      }
    }
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.pages, before.pages);
    editor.redo();
    expect(editor.selectedObjects.map((o) => objectBounds(o).top).toSet(), {
      top,
    });
  });

  test('linked updates preserve last replacement and locked replica rules', () {
    final first = _ObservedObject('first', observedLink: 'shared');
    final locked = first.copyWith(id: 'locked', locked: true);
    final editor = EditorController(
      Notebook(
        id: 'locks',
        title: 'locks',
        pages: [
          NotePage(id: 'a', objects: [first]),
          NotePage(id: 'b', objects: [locked]),
        ],
      ),
    );
    addTearDown(editor.dispose);
    editor.updateObjects([
      first.copyWith(color: 0xff111111),
      first.copyWith(color: 0xff222222),
    ]);
    expect(editor.page.objects.single.color, 0xff222222);
    expect(editor.notebook.pages.last.objects.single, same(locked));
    editor.undo();
    editor.updateObjects([
      first.copyWith(locked: false, color: 0xff333333),
    ], allowLocked: true);
    expect(editor.notebook.pages.last.objects.single.locked, isFalse);
    expect(editor.notebook.pages.last.objects.single.color, 0xff333333);
  });

  test('group distribution computes each unit extent once', () {
    const groupCount = 64, groupSize = 32;
    final editor = EditorController(
      Notebook(
        id: 'groups',
        title: 'groups',
        pages: [
          NotePage(
            id: 'a',
            objects: [
              for (var group = 0; group < groupCount; group++)
                for (var member = 0; member < groupSize; member++)
                  _ObservedObject(
                    '$group-$member',
                    group: 'g$group',
                    position: Offset(group * group * 2.0, member * 12.0),
                  ),
            ],
          ),
        ],
      ),
    );
    addTearDown(editor.dispose);
    editor.selectAll();
    final before = editor.notebook;
    _ObservedObject.positionReads = 0;
    editor.distributeSelection();
    final reads = _ObservedObject.positionReads;
    // ignore: avoid_print
    print(
      'distribution: groups=$groupCount members=$groupSize '
      'positionReads=$reads',
    );
    expect(reads, lessThan(20000));
    final bounds = [
      for (var group = 0; group < groupCount; group++)
        unionBounds(editor.page.objects.where((o) => o.groupId == 'g$group'))!,
    ];
    final gap = bounds[1].left - bounds[0].right;
    for (var group = 1; group < groupCount; group++) {
      expect(bounds[group].left - bounds[group - 1].right, closeTo(gap, 1e-8));
      expect(bounds[group].height, bounds.first.height);
    }
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.pages, before.pages);
    editor.redo();
    expect(editor.page.objects, hasLength(groupCount * groupSize));
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

EditorController fixture({bool sameIds = false, bool grouped = false}) =>
    EditorController(
      Notebook(
        id: 'multi',
        title: 'multi',
        pages: [
          for (var i = 0; i < 3; i++)
            NotePage(
              id: 'p$i',
              width: 200,
              height: 200,
              objects: [
                NoteObject(
                  id: sameIds ? 'ink' : 'ink$i',
                  type: ObjectType.ink,
                  position: Offset(20 + i * 30, 30),
                  width: 40,
                  height: 40,
                  groupId: grouped ? 'group' : null,
                  points: const [
                    InkPoint(0, 0, time: 1, pressure: .3, tilt: .2),
                    InkPoint(40, 40, time: 7, pressure: .8, orientation: .4),
                  ],
                ),
                NoteObject(
                  id: 'neighbor$i',
                  type: ObjectType.shape,
                  position: const Offset(170, 150),
                  width: 10,
                  height: 10,
                ),
              ],
            ),
        ],
      ),
      clipboard: EditorClipboard(),
    );

void select(EditorController e) => e.selectLassoAcrossPages(const [
  Offset(-10, -10),
  Offset(150, -10),
  Offset(150, 560),
  Offset(-10, 560),
]);

void main() {
  for (final cut in [false, true]) {
    for (final linked in [false, true]) {
      test('${cut ? 'cut' : 'delete'} protects locked duplicate local IDs '
          '(linked: $linked) and restores history', () {
        final base = fixture(sameIds: true).notebook;
        final e = EditorController(
          base.copyWith(
            pages: [
              for (var i = 0; i < base.pages.length; i++)
                base.pages[i].copyWith(
                  objects: i == 2
                      ? []
                      : [
                          base.pages[i].objects.first.copyWith(
                            locked: i == 1,
                            crossPageId: linked ? 'shared' : null,
                          ),
                        ],
                ),
            ],
          ),
          clipboard: EditorClipboard(),
        );
        e.restoreSelection({
          'p0': {'ink'},
          'p1': {'ink'},
        });
        final before = e.notebook;
        if (cut) {
          e.cutSelection();
        } else {
          e.deleteSelection();
        }
        expect(e.notebook.pages[0].objects, isEmpty);
        expect(
          identical(
            e.notebook.pages[1].objects.single,
            before.pages[1].objects.single,
          ),
          isTrue,
        );
        expect(e.undoCount, 1);
        e.undo();
        expect(e.notebook.toJson(), before.toJson());
        e.redo();
        expect(e.notebook.pages[0].objects, isEmpty);
        expect(e.notebook.pages[1].objects.single.locked, isTrue);
        e.undo();
        e.deleteSelection(includeLocked: true);
        expect(e.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
        e.undo();
        expect(e.notebook.toJson(), before.toJson());
      });
    }
  }

  for (final update in [false, true]) {
    test('projection reserves original IDs without ghost objects '
        '(updateObjects: $update) through commit and history', () {
      final base = fixture().notebook;
      final first = base.pages[0].objects.first.copyWith(
        id: 'ink',
        position: const Offset(30, 30),
      );
      final second = base.pages[1].objects.first.copyWith(
        id: 'ink@p1',
        position: const Offset(30, 30),
      );
      final e = EditorController(
        base.copyWith(
          pages: [
            base.pages[0].copyWith(objects: [first]),
            base.pages[1].copyWith(objects: [second]),
            base.pages[2].copyWith(objects: []),
          ],
        ),
      );
      e.restoreSelection({
        'p0': {'ink'},
        'p1': {'ink@p1'},
      });
      final before = e.notebook;
      e.beginTransaction();
      if (update) {
        e.updateObjects(
          e.selectedObjects
              .map(
                (o) => o.copyWith(position: o.position + const Offset(0, 224)),
              )
              .toList(),
        );
      } else {
        e.moveSelectionAcrossPages(const Offset(0, 224));
        expect(
          e.notebook.pages[1].objects.map((o) => o.id).toSet(),
          hasLength(e.notebook.pages[1].objects.length),
        );
        expect(e.notebook.pages[0].objects, isEmpty);
        expect(e.notebook.pages[1].objects.single.id, isNot(second.id));
        expect(e.notebook.pages[1].objects.single.points, same(first.points));
        expect(e.notebook.pages[2].objects.single.points, same(second.points));
        expect(e.selectedObjects, hasLength(2));
      }
      e.commitTransaction();
      void checkMoved() {
        expect(e.notebook.pages[0].objects, isEmpty);
        expect(e.notebook.pages[1].objects, hasLength(1));
        expect(e.notebook.pages[2].objects, hasLength(1));
        expect(e.selectedObjects, hasLength(2));
        for (var i = 1; i <= 2; i++) {
          final original = i == 1 ? first : second;
          final moved = e.notebook.pages[i].objects.single;
          expect(moved.position, original.position);
          expect(identical(moved.points, original.points), isTrue);
          expect(
            moved.points.map((p) => p.toJson()),
            original.points.map((p) => p.toJson()),
          );
        }
      }

      checkMoved();
      expect(e.undoCount, 1);
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
      expect(e.notebook.pages.expand((p) => p.objects), hasLength(2));
      e.redo();
      checkMoved();
    });
  }

  test(
    'selection addresses resolve current stored objects without side effects',
    () {
      final e = fixture(sameIds: true);
      select(e);
      final views = e.selectedObjects;
      final note = e.notebook;
      final revision = e.revision;
      for (var i = 0; i < views.length; i++) {
        final address = e.resolveSelectionObject(views[i].id)!;
        expect(address.pageId, 'p$i');
        expect(address.objectId, 'ink');
        expect(identical(address.object, note.pages[i].objects.first), isTrue);
        expect(address.object.position.dy, 30);
      }
      expect(e.resolveSelectionObject('unknown'), isNull);
      expect(identical(e.notebook, note), isTrue);
      expect(e.revision, revision);
      expect(e.undoCount, 0);
      e.updateObject(views[1].copyWith(color: 0xff123456));
      expect(
        identical(
          e.resolveSelectionObject(views[1].id)!.object,
          e.notebook.pages[1].objects.first,
        ),
        isTrue,
      );
      e.deleteSelection();
      expect(e.resolveSelectionObject(views[1].id), isNull);
    },
  );

  test(
    'targeted additions keep page-local IDs and compose in one transaction',
    () {
      final e = fixture(sameIds: true);
      select(e);
      final before = e.notebook;
      final selection = e.selectionByPage;
      final object = NoteObject(
        id: 'new-image',
        type: ObjectType.image,
        position: const Offset(15, 25),
        width: 30,
        height: 40,
      );
      expect(
        () => e.addObjectsToPage('p1', [object, object]),
        throwsArgumentError,
      );
      expect(
        () => e.addObjectsToPage('p1', [before.pages[1].objects.first]),
        throwsArgumentError,
      );
      expect(
        () => e.addObjectsToPage('missing', [object]),
        throwsArgumentError,
      );
      expect(identical(e.notebook, before), isTrue);
      e.beginTransaction('批量插图');
      e.addObjectsToPage('p1', [object]);
      e.addObjectsToPage('p2', [object], select: true);
      expect(e.hasTransaction, isTrue);
      expect(e.undoCount, 0);
      expect(e.page.id, 'p0');
      expect(e.selectionByPage, {
        'p2': {'new-image'},
      });
      expect(identical(e.notebook.pages[1].objects.last, object), isTrue);
      expect(identical(e.notebook.pages[2].objects.last, object), isTrue);
      expect(
        e.notebook.pages
            .expand((p) => p.objects)
            .any((o) => o.id.startsWith('selection:')),
        isFalse,
      );
      e.commitTransaction();
      expect(e.undoCount, 1);
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
      expect(e.selectionByPage, selection);
      expect(e.page.id, 'p0');
      e.redo();
      expect(e.notebook.pages[1].objects.last.id, 'new-image');
    },
  );

  test('three-page selection is transient, page-addressed and immutable', () {
    final e = fixture();
    final note = e.notebook;
    select(e);
    expect(identical(note, e.notebook), isTrue);
    expect(e.undoCount, 0);
    expect(e.selectionByPage, {
      'p0': {'ink0'},
      'p1': {'ink1'},
      'p2': {'ink2'},
    });
    expect(e.selection, {'ink0'});
    expect(e.selectedObjects.map((o) => o.position.dy), [30, 254, 478]);
    expect(e.selectedHit(const Offset(80, 270)), isTrue);
    expect(() => e.selectionByPage['p1']!.clear(), throwsUnsupportedError);
    expect(() => e.selectionByPage.clear(), throwsUnsupportedError);
    final saved = e.selectionByPage;
    e.clearSelection();
    e.restoreSelection(saved);
    expect(e.selectedObjects, hasLength(3));
    e.selectLassoAcrossPages(
      const [
        Offset(-10, -10),
        Offset(150, -10),
        Offset(150, 560),
        Offset(-10, 560),
      ],
      allowedPageIds: {'p1'},
    );
    expect(e.selectionByPage, {
      'p1': {'ink1'},
    });
  });

  test(
    'same stored IDs stay distinct through editing, history and reopen',
    () async {
      final e = fixture(sameIds: true);
      select(e);
      expect(e.selectedObjects.map((o) => o.id).toSet(), hasLength(3));
      final before = e.notebook;
      e.recolorSelectedStrokes(0xffaa1122);
      expect(
        e.notebook.pages.every((p) => p.objects.first.color == 0xffaa1122),
        isTrue,
      );
      expect(
        e.notebook.pages.every((p) => p.objects.first.id == 'ink'),
        isTrue,
      );
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
      e.redo();
      e.setSelectionLocked(true);
      expect(e.notebook.pages.every((p) => p.objects.first.locked), isTrue);
      e.transformSelection(delta: const Offset(10, 0));
      expect(e.notebook.pages.first.objects.first.position.dx, 20);
      e.setSelectionLocked(false);
      final count = e.undoCount;
      e.beginTransaction();
      e.moveSelectionAcrossPages(const Offset(5, 0));
      e.commitTransaction();
      expect(e.undoCount, count + 1);
      for (var i = 0; i < 3; i++) {
        expect(e.notebook.pages[i].objects.first.position.dx, 25 + i * 30);
        expect(e.notebook.pages[i].objects.first.id, 'ink');
        expect(e.notebook.pages[i].objects.last.id, 'neighbor$i');
      }
      e.deleteSelection();
      expect(e.notebook.pages.every((p) => p.objects.length == 1), isTrue);
      e.undo();
      expect(e.selectedObjects, hasLength(3));
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveNotebook(e.notebook);
      final reopened = await LibraryRepository.open(store: store);
      final imported = reopened.notebook('multi')!;
      expect(imported.pages.every((p) => p.objects.first.id == 'ink'), isTrue);
      expect(
        imported.pages[1].objects.first.points.map((p) => p.toJson()),
        before.pages[1].objects.first.points.map((p) => p.toJson()),
      );
      await reopened.close();
      await repo.close();
    },
  );

  test('grouped multi-page transform cancels and undoes atomically', () {
    final e = fixture(grouped: true);
    e.selectIds({'ink0'});
    expect(e.selectedObjects, hasLength(3));
    final before = e.notebook;
    final saved = e.selectionByPage;
    e.beginTransaction();
    expect(e.transactionObjects.map((o) => o.position.dy), [30, 254, 478]);
    e.transformSelectionAcrossPages(
      delta: const Offset(7, 0),
      scale: .9,
      rotation: .1,
    );
    e.cancelTransaction();
    expect(e.notebook.toJson(), before.toJson());
    expect(e.selectionByPage, saved);
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(0, 20));
    e.commitTransaction();
    expect(e.selectedObjects, hasLength(3));
    expect(e.undoCount, 1);
    for (var i = 0; i < 3; i++) {
      expect(
        identical(
          e.notebook.pages[i].objects.first.points,
          before.pages[i].objects.first.points,
        ),
        isTrue,
      );
      expect(
        identical(
          e.notebook.pages[i].objects.last,
          before.pages[i].objects.last,
        ),
        isTrue,
      );
    }
    e.undo();
    expect(e.notebook.toJson(), before.toJson());
    e.redo();
    expect(e.selectedObjects, hasLength(3));
  });

  test('partial off-paper stored ink can be selected again outside paper', () {
    final e = fixture();
    e.selectIds({'ink0'});
    final points = e.page.objects.first.points;
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(-45, 0));
    e.commitTransaction();
    e.clearSelection();
    e.selectAtAcrossPages(const Offset(-20, 35));
    expect(e.selectedObjects, hasLength(1));
    e.clearSelection();
    e.selectLassoAcrossPages(const [
      Offset(-30, 20),
      Offset(-10, 20),
      Offset(-10, 50),
      Offset(-30, 50),
    ]);
    expect(e.selectedObjects, hasLength(1));
    expect(identical(e.selectedObjects.single.points, points), isTrue);
    final before = e.notebook;
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(-1000, 0));
    e.commitTransaction();
    expect(
      e.page.objects.first.toJson(),
      before.pages.first.objects.first.toJson(),
    );
  });

  test('linked views count once and move once alongside independent ink', () {
    final e = fixture();
    e.selectIds({'ink0'});
    e.beginTransaction();
    e.transformSelectionAcrossPages(scale: 10, pivot: const Offset(40, 50));
    e.commitTransaction();
    select(e);
    expect(e.selectedObjects, hasLength(3));
    final linked = e.notebook.pages
        .expand((p) => p.objects)
        .where((o) => o.crossPageId == 'ink0')
        .toList();
    expect(linked.length, greaterThan(1));
    final before = e.selectedObjects.map((o) => o.position).toList();
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(5, 0));
    e.commitTransaction();
    expect(
      e.selectedObjects.map((o) => o.position),
      before.map((p) => p + const Offset(5, 0)),
    );
  });

  test(
    'clone and clipboard preserve multi-page geometry and independent identity',
    () {
      final e = fixture();
      select(e);
      final before = e.notebook;
      e.copySelection();
      e.cloneSelection();
      expect(e.selectedObjects, hasLength(3));
      expect(e.notebook.pages.map((p) => p.objects.length), [3, 3, 3]);
      expect(
        e.selectedObjects.every(
          (o) => !{'ink0', 'ink1', 'ink2'}.contains(o.id),
        ),
        isTrue,
      );
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
      e.paste();
      expect(e.selectedObjects, hasLength(3));
      expect(e.notebook.pages.map((p) => p.objects.length), [3, 3, 3]);
      e.cutSelection();
      expect(e.notebook.pages.map((p) => p.objects.length), [2, 2, 2]);
      e.undo();
      expect(e.selectedObjects, hasLength(3));
    },
  );

  test(
    'multi-page alignment uses unified coordinates and leaves neighbors alone',
    () {
      final e = fixture();
      select(e);
      final before = e.notebook;
      e.alignSelection('left');
      for (final o in e.selectedObjects) {
        expect(
          objectBounds(o).left,
          closeTo(objectBounds(e.selectedObjects.first).left, 1e-9),
        );
      }
      for (var i = 0; i < 3; i++) {
        expect(
          identical(
            e.notebook.pages[i].objects.last,
            before.pages[i].objects.last,
          ),
          isTrue,
        );
      }
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
      e.alignSelection('top');
      for (final o in e.selectedObjects) {
        expect(
          objectBounds(o).top,
          closeTo(objectBounds(e.selectedObjects.first).top, 1e-9),
        );
      }
      expect(e.notebook.pages[1].objects.where((o) => o.id == 'ink1'), isEmpty);
      expect(
        e.notebook.pages[0].objects.where((o) => o.type == ObjectType.ink),
        hasLength(3),
      );
      e.undo();
      expect(e.notebook.toJson(), before.toJson());
    },
  );

  test('same IDs and synthetic-looking real IDs cannot collide or leak', () {
    final e = fixture(sameIds: true);
    final collision = 'selection:2:p0:2:p1:3:ink';
    e.addObject(
      NoteObject(
        id: collision,
        type: ObjectType.shape,
        position: const Offset(180, 180),
        width: 5,
        height: 5,
      ),
    );
    select(e);
    expect(e.selectedObjects.map((o) => o.id).toSet(), hasLength(3));
    final delayed = e.selectedObjects[1].copyWith(color: 0xff225588);
    e.clearSelection();
    e.updateObject(delayed);
    expect(e.notebook.pages[1].objects.first.color, 0xff225588);
    expect(e.notebook.pages[1].objects.first.id, 'ink');
    expect(e.page.objects.last.id, collision);
    final json = jsonEncode(e.notebook.toJson());
    expect(json.contains(':selection:'), isFalse);
  });
  test(
    'rotation-isolated lasso and restore never expand hidden group members',
    () {
      final e = fixture(grouped: true);
      e.selectLassoAcrossPages(
        const [Offset(0, 0), Offset(150, 0), Offset(150, 560), Offset(0, 560)],
        allowedPageIds: {'p1'},
      );
      expect(e.selectionByPage, {
        'p1': {'ink1'},
      });
      final saved = e.selectionByPage;
      e.clearSelection();
      e.restoreSelection(saved);
      expect(e.selectionByPage, saved);
    },
  );

  test('locked page members remain selected and collision neighbors survive projection', () {
    final e = fixture();
    e.setPage(1);
    final neighbor = NoteObject(
      id: 'ink0@p1',
      type: ObjectType.shape,
      position: const Offset(180, 180),
      width: 5,
      height: 5,
    );
    e.addObject(neighbor);
    e.selectIds({'ink1'});
    e.setSelectionLocked(true);
    e.setPage(0);
    select(e);
    expect(e.selectionByPage, {
      'p0': {'ink0'},
      'p2': {'ink2'},
    });
    e.restoreSelection({
      'p0': {'ink0'},
      'p1': {'ink1'},
      'p2': {'ink2'},
    });
    final original = e.notebook;
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(0, 180));
    e.commitTransaction();
    expect(e.selectionForPage('p1'), contains('ink1'));
    expect(
      e.notebook.pages[1].objects.firstWhere((o) => o.id == 'ink1').position,
      original.pages[1].objects.first.position,
    );
    expect(
      identical(
        e.notebook.pages[1].objects.firstWhere((o) => o.id == 'ink0@p1'),
        neighbor,
      ),
      isTrue,
    );
    expect(e.selectedObjects, hasLength(3));
    e.undo();
    expect(e.notebook.toJson(), original.toJson());
  });

  test('multi-page v1 exchange keeps exact ink metadata after selecting and moving', () async {
    final e = fixture();
    select(e);
    e.beginTransaction();
    e.moveSelectionAcrossPages(const Offset(5, 0));
    e.commitTransaction();
    final original = e.notebook;
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveNotebook(original);
    final bytes = await repo.exportNative(original.id);
    final imported = await repo.importNative(bytes);
    final remappedLinks = <String, String>{};
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < original.pages[i].objects.length; j++) {
        final sourceLink = original.pages[i].objects[j].crossPageId;
        final importedLink = imported.pages[i].objects[j].crossPageId;
        if (sourceLink == null) {
          expect(importedLink, isNull);
        } else {
          expect(importedLink, isNotNull);
          expect(
            remappedLinks.putIfAbsent(sourceLink, () => importedLink!),
            importedLink,
          );
        }
      }
      expect(
        imported.pages[i].objects.map(
          (o) => Map.of(o.toJson())
            ..remove('id')
            ..remove('crossPageId'),
        ),
        original.pages[i].objects.map(
          (o) => Map.of(o.toJson())
            ..remove('id')
            // Native import reassigns link IDs as well as object IDs.
            ..remove('crossPageId')
            // Native import evaluates legacy samples once. All their values
            // must remain exact for these short strokes, even after a move.
            ..addAll(o.type == ObjectType.ink ? {'inkCompacted': true} : {}),
        ),
      );
    }
    expect(remappedLinks.values.toSet().length, remappedLinks.length);
    await repo.close();
  });
}

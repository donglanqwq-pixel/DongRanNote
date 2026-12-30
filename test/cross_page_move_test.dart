import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

EditorController fixture() => EditorController(
  Notebook(
    id: 'book',
    title: 'test',
    pages: [
      NotePage(
        id: 'one',
        width: 200,
        height: 200,
        objects: [
          NoteObject(
            id: 'ink',
            type: ObjectType.ink,
            position: const Offset(20, 20),
            width: 40,
            height: 80,
            points: [
              InkPoint(0, 0, pressure: 0.25, tilt: 0.2, orientation: 0.3),
              InkPoint(
                40,
                80,
                time: 16,
                pressure: 0.75,
                tilt: 0.4,
                orientation: 0.6,
              ),
            ],
            groupId: 'group',
            opacity: 0.6,
            rotation: 0.1,
            scaleX: 1.2,
          ),
        ],
      ),
      NotePage(id: 'two', width: 200, height: 200),
    ],
  ),
);

void expectRestoredPages(Notebook actual, Notebook expected) {
  expect(
    actual.pages.map((page) => page.id),
    expected.pages.map((page) => page.id),
  );
  for (var pageIndex = 0; pageIndex < expected.pages.length; pageIndex++) {
    final actualPage = actual.pages[pageIndex];
    final expectedPage = expected.pages[pageIndex];
    final context = 'page ${expectedPage.id} at index $pageIndex';
    expect(actualPage.size, expectedPage.size, reason: context);
    expect(
      actualPage.objects.map((object) => object.id),
      expectedPage.objects.map((object) => object.id),
      reason: context,
    );
    for (var index = 0; index < expectedPage.objects.length; index++) {
      final actualObject = actualPage.objects[index];
      final expectedObject = expectedPage.objects[index];
      final objectContext = '$context, object ${expectedObject.id}';
      expect(
        actualObject.position,
        expectedObject.position,
        reason: objectContext,
      );
      expect(
        actualObject.crossPageId,
        expectedObject.crossPageId,
        reason: objectContext,
      );
      expect(
        actualObject.points.map((point) => point.toJson()),
        expectedObject.points.map((point) => point.toJson()),
        reason: objectContext,
      );
      expect(
        actualObject.toJson(),
        expectedObject.toJson(),
        reason: objectContext,
      );
    }
  }
}

void main() {
  test(
    'successive drag frames onto an automatic blank keep one logical stroke',
    () {
      final source = fixture();
      addTearDown(source.dispose);
      final editor = EditorController(
        source.notebook.copyWith(
          pages: [
            source.page,
            source.notebook.pages.last.copyWith(automaticBlank: true),
          ],
        ),
        automaticBlankPages: 1,
      );
      addTearDown(editor.dispose);
      editor.selectIds({'ink'});
      editor.beginTransaction();
      for (final dy in [160.0, 165.0, 170.0]) {
        editor.moveSelectionAcrossPages(Offset(0, dy));
        final pages = editor.notebook.pages;
        expect(pages, hasLength(3));
        expect(pages.last.automaticBlank, isTrue);
        expect(pages.take(2).map((p) => p.objects.single.crossPageId), [
          'ink',
          'ink',
        ]);
      }
      editor.commitTransaction();
      expect(editor.selectedObjects, hasLength(1));
      editor.undo();
      expect(editor.notebook.pages, hasLength(2));
      editor.redo();
      editor.deleteSelection();
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
    },
  );

  test('a cross-page stroke survives full backup and restore', () async {
    final editor = fixture();
    addTearDown(editor.dispose);
    editor.selectIds({'ink'});
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 160));
    editor.commitTransaction();
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    await source.saveNotebook(editor.notebook);
    final bytes = await source.exportBackup();
    final target = await LibraryRepository.open(store: MemoryKeyValueStore());
    await target.restoreBackup(bytes, replace: true);
    final pages = target.notebook('book')!.pages;
    expect(pages.map((page) => page.objects.single.id), ['ink', 'ink@two']);
    for (final page in pages) {
      expect(page.objects.single.crossPageId, 'ink');
      expect(page.objects.single.points, hasLength(2));
    }
    expectRestoredPages(target.notebook('book')!, editor.notebook);
  });

  test('page topology detaches links and preserves views through reopen and backup', () async {
    for (final operation in ['insert', 'reorder', 'resize']) {
      final editor = fixture();
      addTearDown(editor.dispose);
      editor.selectIds({'ink'});
      editor.beginTransaction('move');
      editor.moveSelectionAcrossPages(const Offset(0, 160));
      editor.commitTransaction();
      final positions = {
        for (final p in editor.notebook.pages) p.id: p.objects.single.position,
      };
      switch (operation) {
        case 'insert':
          editor.insertPage(
            NotePage(id: 'inserted', width: 200, height: 200),
            at: 1,
          );
        case 'reorder':
          editor.reorderPage(0, 1);
        case 'resize':
          editor.resizePage(220, 240);
      }
      for (final page in editor.notebook.pages.where(
        (p) => positions.containsKey(p.id),
      )) {
        expect(page.objects.single.position, positions[page.id]);
        expect(page.objects.single.crossPageId, isNull);
      }
      editor.undo();
      expect(editor.notebook.pages.first.objects.single.crossPageId, 'ink');
      editor.redo();
      final expected = editor.notebook;
      expect(expected.pages.map((page) => page.id), switch (operation) {
        'insert' => ['one', 'inserted', 'two'],
        'reorder' => ['two', 'one'],
        _ => ['one', 'two'],
      });
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      await repository.saveNotebook(editor.notebook);
      final reopened = await LibraryRepository.open(store: store);
      final saved = reopened.notebook('book')!;
      for (final page in saved.pages.where(
        (p) => positions.containsKey(p.id),
      )) {
        expect(page.objects.single.position, positions[page.id]);
        expect(page.objects.single.crossPageId, isNull);
        expect(page.objects.single.points, hasLength(2));
      }
      expectRestoredPages(saved, expected);
      final bytes = await reopened.exportBackup();
      final restored = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      await restored.restoreBackup(bytes, replace: true);
      expectRestoredPages(restored.notebook('book')!, expected);
    }
  });

  test('no-op and preview transforms preserve paint order', () {
    final editor = fixture();
    editor.addObjects([
      NoteObject(id: 'cover', type: ObjectType.shape),
    ], select: false);
    editor.selectIds({'ink'});
    final undo = editor.undoCount;
    editor.beginTransaction('zero');
    editor.moveSelectionAcrossPages(Offset.zero);
    editor.commitTransaction();
    expect(editor.undoCount, undo);
    expect(editor.page.objects.map((o) => o.id), ['ink', 'cover']);
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 10));
    editor.commitTransaction();
    expect(editor.page.objects.map((o) => o.id), ['ink', 'cover']);
  });

  test(
    'nonuniform scaling uses rotated local axes and preserves reflection',
    () {
      const angle = 1.5707963267948966;
      for (final continuous in [false, true]) {
        final editor = EditorController(
          Notebook(
            id: 'axis',
            title: 'axis',
            pages: [
              NotePage(
                id: 'one',
                width: 200,
                height: 200,
                objects: [
                  NoteObject(
                    id: 'shape',
                    type: ObjectType.shape,
                    position: const Offset(50, 95),
                    width: 100,
                    height: 10,
                    rotation: angle,
                    scaleX: -1,
                  ),
                ],
              ),
              NotePage(id: 'two', width: 200, height: 200),
            ],
          ),
        );
        editor.selectIds({'shape'});
        editor.beginTransaction('resize');
        if (continuous) {
          editor.transformSelectionAcrossPages(
            scaleX: 2,
            axisRotation: angle,
            pivot: const Offset(100, 50),
          );
        } else {
          editor.transformSelection(
            scaleX: 2,
            axisRotation: angle,
            pivot: const Offset(100, 50),
            fromTransactionStart: true,
          );
        }
        editor.commitTransaction();
        final shape = editor.page.objects.first;
        expect(shape.center.dx, closeTo(100, 1e-9));
        expect(shape.center.dy, closeTo(150, 1e-9));
        expect(shape.scaleX, -2);
        expect(shape.scaleY, 1);
        expect(shape.rotation, angle);
        if (continuous) expect(editor.notebook.pages[1].objects, hasLength(1));
      }
    },
  );

  test(
    'scale and rotation create and remove page views from absolute baseline',
    () {
      final object = NoteObject(
        id: 'wide',
        type: ObjectType.shape,
        position: const Offset(-50, 140),
        width: 300,
        height: 20,
        fillColor: 0xffff0000,
      );
      final editor = EditorController(
        Notebook(
          id: 'transforms',
          title: 'test',
          pages: [
            NotePage(id: 'one', width: 200, height: 200, objects: [object]),
            NotePage(id: 'two', width: 200, height: 200),
            NotePage(id: 'three', width: 200, height: 200),
          ],
        ),
      );
      editor.selectIds({'wide'});
      editor.beginTransaction('rotate');
      editor.transformSelectionAcrossPages(rotation: 1.5707963267948966);
      expect(editor.notebook.pages[1].objects, hasLength(1));
      editor.transformSelectionAcrossPages(rotation: 0);
      expect(editor.notebook.pages[1].objects, isEmpty);
      editor.transformSelectionAcrossPages(
        rotation: 1.5707963267948966,
        scale: 3,
      );
      expect(editor.notebook.pages[2].objects, hasLength(1));
      editor.commitTransaction();
      final reopened = EditorController(
        Notebook.fromJson(jsonDecode(jsonEncode(editor.notebook.toJson()))),
      );
      expect(reopened.notebook.pages[2].objects.single.scaleX, 3);
      expect(
        reopened.notebook.pages[2].objects.single.rotation,
        closeTo(1.5707963267948966, 1e-12),
      );
      editor.undo();
      expect(editor.notebook.pages[1].objects, isEmpty);
      expect(editor.notebook.pages[2].objects, isEmpty);
      editor.redo();
      expect(editor.notebook.pages[2].objects, hasLength(1));
      editor.beginTransaction('shrink');
      editor.transformSelectionAcrossPages(scale: 0.1);
      editor.commitTransaction();
      expect(editor.notebook.pages[1].objects, isEmpty);
      expect(editor.notebook.pages[2].objects, isEmpty);
    },
  );

  test('cross page preview, commit, JSON, undo and redo preserve metadata', () {
    final editor = fixture();
    final original = editor.page.objects.single;
    editor.selectIds({'ink'});
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 160));
    expect(editor.notebook.pages[0].objects, hasLength(1));
    expect(editor.notebook.pages[1].objects, hasLength(1));
    final a = editor.notebook.pages[0].objects.single;
    final b = editor.notebook.pages[1].objects.single;
    expect(a.position.dy - b.position.dy, 224);
    expect(a.crossPageId, b.crossPageId);
    expect(identical(a.points, original.points), isTrue);
    expect(b.rotation, original.rotation);
    expect(b.scaleX, original.scaleX);
    expect(b.groupId, original.groupId);
    editor.commitTransaction();
    final restored = Notebook.fromJson(
      jsonDecode(jsonEncode(editor.notebook.toJson())),
    );
    expect(restored.pages[1].objects.single.crossPageId, 'ink');
    expect(restored.pages[1].objects.single.opacity, 0.6);
    editor.undo();
    expect(editor.notebook.pages[1].objects, isEmpty);
    expect(editor.page.objects.single.position, original.position);
    editor.redo();
    expect(editor.notebook.pages[1].objects, hasLength(1));
  });
  test('moving fully to next page retains selection and removes carrier', () {
    final editor = fixture();
    editor.selectIds({'ink'});
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 224));
    expect(editor.pageIndex, 0); // Input coordinates remain stable during drag.
    editor.commitTransaction();
    expect(editor.notebook.pages[0].objects, isEmpty);
    expect(editor.pageIndex, 0);
    expect(editor.selectedObjects, hasLength(1));
    editor.beginTransaction('move back');
    editor.moveSelectionAcrossPages(const Offset(0, -224));
    editor.commitTransaction();
    expect(editor.notebook.pages[1].objects, isEmpty);
    expect(editor.notebook.pages[0].objects, hasLength(1));
  });
  test('linked delete and whole erase remove both page views atomically', () {
    for (final erase in [false, true]) {
      final editor = fixture();
      editor.selectIds({'ink'});
      editor.beginTransaction('move');
      editor.moveSelectionAcrossPages(const Offset(0, 160));
      editor.commitTransaction();
      if (erase) {
        editor.erase(
          [const Offset(20, 180), const Offset(60, 200)],
          radius: 30,
          wholeStroke: true,
        );
      } else {
        editor.deleteSelection();
      }
      expect(editor.notebook.pages[0].objects, isEmpty);
      expect(editor.notebook.pages[1].objects, isEmpty);
      editor.undo();
      expect(editor.notebook.pages[1].objects, hasLength(1));
    }
  });
  test('partial erase splits linked geometry without reusing one identity', () {
    final editor = fixture();
    editor.selectIds({'ink'});
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 160));
    editor.commitTransaction();
    expect(editor.erase([const Offset(40, 220)], radius: 9), isTrue);
    final objects = editor.notebook.pages.expand((p) => p.objects).toList();
    expect(objects, isNotEmpty);
    expect(objects.every((o) => o.crossPageId != 'ink'), isTrue);
    for (final page in editor.notebook.pages) {
      final links = page.objects
          .map((o) => o.crossPageId)
          .whereType<String>()
          .toList();
      expect(links.toSet().length, links.length);
    }
    editor.undo();
    expect(editor.notebook.pages[1].objects.single.crossPageId, 'ink');
  });
  test('cancel restores all pages, outside-paper drop never loses content', () {
    final editor = fixture();
    editor.selectIds({'ink'});
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(0, 160));
    editor.cancelTransaction();
    expect(editor.notebook.pages[1].objects, isEmpty);
    expect(editor.page.objects.single.position, const Offset(20, 20));
    editor.beginTransaction('move');
    editor.moveSelectionAcrossPages(const Offset(-1000, 0));
    editor.commitTransaction();
    expect(editor.page.objects.single.position, const Offset(20, 20));
  });
}

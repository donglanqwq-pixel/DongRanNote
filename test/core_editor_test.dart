import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

NoteObject object(String id, {bool locked = false, String? group}) =>
    NoteObject(
      id: id,
      type: ObjectType.image,
      position: const Offset(20, 30),
      width: 60,
      height: 40,
      assetId: 'original',
      locked: locked,
      groupId: group,
    );

void main() {
  test('unlocking mixed selection only changes locked members in one undo', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.addObjects([
      object('locked', locked: true),
      object('editable').copyWith(position: const Offset(200, 30)),
    ]);
    final editable = editor.page.objects.last;
    editor.selectAll();
    final undoCount = editor.undoCount;
    editor.setSelectionLocked(false);
    expect(editor.page.objects.first.locked, isFalse);
    expect(identical(editor.page.objects.last, editable), isTrue);
    expect(editor.undoCount, undoCount + 1);
    editor.setSelectionLocked(false);
    expect(editor.undoCount, undoCount + 1);
    editor.undo();
    expect(editor.page.objects.first.locked, isTrue);
    expect(identical(editor.page.objects.last, editable), isTrue);
  });

  test('mixed selection move hit excludes locked background bounds', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.addObjects([
      object(
        'background',
        locked: true,
      ).copyWith(position: Offset.zero, width: 350, height: 350),
      object('left'),
      object('right').copyWith(position: const Offset(140, 30)),
    ]);
    editor.selectAll();

    expect(editor.selectedHit(const Offset(300, 300)), isFalse);
    expect(editor.selectedHit(const Offset(40, 50)), isTrue);
    expect(editor.selectedHit(const Offset(110, 50)), isTrue);
    editor.selectIds(['background']);
    expect(editor.selectedHit(const Offset(40, 50)), isFalse);
    editor.clearSelection();
    expect(editor.selectedHit(const Offset(40, 50)), isFalse);
  });

  const lasso = [
    Offset(10, 20),
    Offset(90, 20),
    Offset(90, 80),
    Offset(10, 80),
  ];

  for (final acrossPages in [false, true]) {
    void circle(EditorController editor, {bool additive = false}) {
      if (acrossPages) {
        editor.selectLassoAcrossPages(lasso, additive: additive);
      } else {
        editor.selectLasso(lasso, additive: additive);
      }
    }

    test('lasso acrossPages=$acrossPages excludes a locked background', () {
      final editor = EditorController(Notebook.blank());
      addTearDown(editor.dispose);
      editor.addObjects([
        object(
          'background',
          locked: true,
        ).copyWith(position: Offset.zero, width: 350, height: 350),
        object('foreground').copyWith(type: ObjectType.text, text: 'text'),
      ]);

      circle(editor);

      expect(editor.selection, {'foreground'});
      expect(editor.selectionBounds, objectBounds(editor.page.objects.last));
    });

    test('lasso acrossPages=$acrossPages filters locked group and link members', () {
      final editor = EditorController(
        Notebook(
          id: 'lasso-groups',
          title: 'lasso',
          pages: [
            NotePage(
              id: 'a',
              objects: [
                object('hit', group: 'g').copyWith(crossPageId: 'link'),
                object(
                  'locked-group',
                  locked: true,
                  group: 'g',
                ).copyWith(position: const Offset(200, 30)),
                object(
                  'group',
                  group: 'g',
                ).copyWith(position: const Offset(300, 30)),
              ],
            ),
            NotePage(
              id: 'b',
              objects: [
                object(
                  'locked-link',
                  locked: true,
                ).copyWith(crossPageId: 'link'),
                object('link').copyWith(crossPageId: 'link'),
                object('other-group', group: 'g'),
              ],
            ),
          ],
        ),
      );
      addTearDown(editor.dispose);

      circle(editor);

      expect(editor.selectionForPage('a'), {'hit', 'group'});
      expect(editor.selectionForPage('b'), {'link', 'other-group'});
      // Explicit selection and select-all retain their original lock semantics.
      editor.selectIds(['hit']);
      expect(editor.selectionForPage('a'), {'hit', 'group', 'locked-group'});
      expect(editor.selectionForPage('b'), {
        'link',
        'locked-link',
        'other-group',
      });
      editor.selectAll();
      expect(editor.selectionForPage('a'), contains('locked-group'));
    });

    test(
      'lasso acrossPages=$acrossPages selects locked-only hits and supports undo',
      () {
        final editor = EditorController(Notebook.blank());
        addTearDown(editor.dispose);
        editor.addObjects([
          object('locked', locked: true, group: 'g'),
          object(
            'outside',
            group: 'g',
          ).copyWith(position: const Offset(200, 30)),
        ]);

        circle(editor);
        expect(editor.selection, {'locked', 'outside'});
        if (acrossPages) {
          editor.selectAtAcrossPages(const Offset(40, 50));
        } else {
          editor.selectAt(const Offset(40, 50));
        }
        expect(editor.selection, {'locked'});
        editor.setSelectionLocked(false);
        editor.clearSelection();
        circle(editor);
        expect(editor.selection, {'locked', 'outside'});
        editor.undo();
        expect(editor.page.objects.first.locked, isTrue);
        circle(editor);
        expect(editor.selection, {'locked', 'outside'});
      },
    );

    for (final lockedCount in [0, 1, 2, 3]) {
      test(
        'lasso acrossPages=$acrossPages uses strict locked majority $lockedCount/3',
        () {
          final editor = EditorController(Notebook.blank());
          addTearDown(editor.dispose);
          editor.addObjects([
            for (var i = 0; i < 3; i++)
              object('hit$i', locked: i < lockedCount),
            for (var i = 0; i < 4; i++)
              object(
                'old$i',
                locked: lockedCount < 2,
              ).copyWith(position: const Offset(250, 250)),
          ]);
          editor.selectIds(['old0', 'old1', 'old2', 'old3']);
          circle(editor, additive: true);
          expect(editor.selection, {
            'old0',
            'old1',
            'old2',
            'old3',
            for (var i = 0; i < 3; i++)
              if (lockedCount > 1 || i >= lockedCount) 'hit$i',
          });
        },
      );
    }

    test('lasso acrossPages=$acrossPages preserves additive selection', () {
      final editor = EditorController(Notebook.blank());
      addTearDown(editor.dispose);
      editor.addObjects([
        object(
          'locked',
          locked: true,
        ).copyWith(position: const Offset(200, 30)),
        object('foreground'),
      ]);
      editor.selectIds(['locked']);

      circle(editor, additive: true);
      expect(editor.selection, {'locked', 'foreground'});
      circle(editor);
      expect(editor.selection, {'foreground'});
    });
  }

  test('cross-page lasso respects allowed pages and scratchpad scope', () {
    final notebook = Notebook(
      id: 'lasso-scope',
      title: 'lasso',
      pages: [
        NotePage(
          id: 'a',
          objects: [
            object('hit', group: 'g').copyWith(crossPageId: 'link'),
            object('locked', locked: true, group: 'g'),
          ],
        ),
        NotePage(
          id: 'b',
          objects: [
            object('linked').copyWith(crossPageId: 'link'),
            object('grouped', group: 'g'),
            object('locked', locked: true, group: 'g'),
          ],
        ),
      ],
    );
    final layout = ContinuousPageLayout(notebook.pages);
    final allPages = [
      Offset.zero,
      Offset(layout.size.width, 0),
      Offset(layout.size.width, layout.size.height),
      Offset(0, layout.size.height),
    ];
    final editor = EditorController(notebook);
    addTearDown(editor.dispose);
    editor.selectLassoAcrossPages(allPages, allowedPageIds: {'a'});
    expect(editor.selectionByPage, {
      'a': {'hit'},
    });
    editor.selectLassoAcrossPages(allPages, allowedPageIds: {'b'});
    expect(editor.selectionByPage, {
      'b': {'linked', 'grouped'},
    });

    final scratchpad = EditorController(
      notebook.copyWith(scratchpadMode: true),
    );
    addTearDown(scratchpad.dispose);
    scratchpad.selectLassoAcrossPages(allPages);
    expect(scratchpad.selectionByPage, {
      'a': {'hit'},
    });
    scratchpad.setPage(1);
    scratchpad.selectLassoAcrossPages(allPages);
    expect(scratchpad.selectionByPage, {
      'b': {'linked', 'grouped'},
    });
    scratchpad.selectLasso(lasso);
    expect(scratchpad.selectionByPage, {
      'b': {'linked', 'grouped'},
    });
  });

  test('cross-page locked majority is global and scoped before expansion', () {
    final notebook = Notebook(
      id: 'majority',
      title: 'majority',
      pages: [
        NotePage(
          id: 'a',
          objects: [object('locked-a', locked: true, group: 'g')],
        ),
        NotePage(
          id: 'b',
          objects: [object('locked-b', locked: true), object('editable-b')],
        ),
        NotePage(
          id: 'c',
          objects: [
            object('editable-c1'),
            object('editable-c2'),
            for (var i = 0; i < 4; i++)
              object(
                'outside$i',
                group: 'g',
              ).copyWith(position: const Offset(250, 250)),
          ],
        ),
      ],
    );
    final layout = ContinuousPageLayout(notebook.pages);
    final polygon = [
      Offset.zero,
      const Offset(100, 0),
      Offset(100, layout.size.height),
      Offset(0, layout.size.height),
    ];
    final editor = EditorController(notebook);
    addTearDown(editor.dispose);
    editor.selectLassoAcrossPages(polygon);
    expect(editor.selectionByPage, {
      'b': {'editable-b'},
      'c': {'editable-c1', 'editable-c2'},
    });
    editor.selectLassoAcrossPages(polygon, allowedPageIds: {'a', 'b'});
    expect(editor.selectionByPage, {
      'a': {'locked-a'},
      'b': {'locked-b', 'editable-b'},
    });
    editor.selectLassoAcrossPages(polygon, allowedPageIds: {'b', 'c'});
    expect(editor.selectionByPage, {
      'b': {'editable-b'},
      'c': {'editable-c1', 'editable-c2'},
    });
    final scratchpad = EditorController(
      notebook.copyWith(scratchpadMode: true),
    );
    addTearDown(scratchpad.dispose);
    scratchpad.selectLassoAcrossPages(polygon);
    expect(scratchpad.selectionByPage, {
      'a': {'locked-a'},
    });
    scratchpad.setPage(1);
    scratchpad.selectLassoAcrossPages(polygon);
    expect(scratchpad.selectionByPage, {
      'b': {'editable-b'},
    });
  });

  test('editing history keeps changes made in the library window', () {
    final editor = EditorController(Notebook.blank());
    addTearDown(editor.dispose);
    editor.insertPage(NotePage(id: 'inserted'));
    editor.undo();
    editor.refreshLibraryMetadata(
      editor.notebook.copyWith(title: '课堂笔记', favorite: true, folderId: 'math'),
    );

    void checkLibrary() {
      expect(editor.notebook.title, '课堂笔记');
      expect(editor.notebook.favorite, isTrue);
      expect(editor.notebook.folderId, 'math');
    }

    editor.redo();
    expect(editor.notebook.pages.last.id, 'inserted');
    checkLibrary();
    editor.undo();
    expect(editor.notebook.pages, hasLength(1));
    checkLibrary();
  });

  test(
    'history preserves an existing current page but relocates removed pages',
    () {
      final editor = EditorController(
        Notebook(
          id: 'history',
          title: 'history',
          pages: [
            NotePage(id: 'a'),
            NotePage(id: 'b'),
          ],
        ),
      );
      addTearDown(editor.dispose);
      editor.addInk(const [
        InkPoint(10, 10),
        InkPoint(20, 20),
      ], const BrushPreset());
      editor.setPage(1);
      editor.undo();
      expect(editor.page.id, 'b');
      expect(editor.notebook.pages.first.objects, isEmpty);
      editor.redo();
      expect(editor.page.id, 'b');
      expect(editor.notebook.pages.first.objects, hasLength(1));
      editor.insertPage(NotePage(id: 'new'));
      expect(editor.page.id, 'new');
      editor.undo();
      expect(editor.page.id, 'b');
      expect(editor.notebook.pages.any((p) => p.id == 'new'), false);
      editor.redo();
      expect(editor.page.id, 'b');
      expect(editor.notebook.pages.any((p) => p.id == 'new'), true);
    },
  );
  test(
    'alignment and spacing preserve the arrangement inside selected groups',
    () {
      final editor = EditorController(Notebook.blank());
      editor.addObjects([
        object('a', group: 'group').copyWith(position: const Offset(100, 50)),
        object('b', group: 'group').copyWith(position: const Offset(120, 70)),
        object('c').copyWith(position: const Offset(300, 200)),
        object('d').copyWith(position: const Offset(500, 300)),
      ], select: true);
      editor.alignSelection('top');
      expect(
        editor.page.objects[1].position - editor.page.objects[0].position,
        const Offset(20, 20),
      );
      expect(editor.page.objects[2].position.dy, 50);
      editor.distributeSelection();
      expect(
        editor.page.objects[1].position - editor.page.objects[0].position,
        const Offset(20, 20),
      );
      final grouped = unionBounds(editor.page.objects.take(2))!;
      final middle = objectBounds(editor.page.objects[2]),
          last = objectBounds(editor.page.objects[3]);
      expect(
        middle.left - grouped.right,
        closeTo(last.left - middle.right, 1e-8),
      );
      editor.undo();
      editor.undo();
      expect(editor.page.objects[2].position, const Offset(300, 200));
    },
  );
  test(
    'native geometry rejects extreme finite values and underflow crop scales',
    () {
      final base = object('i').toJson();
      for (final payload in [
        {
          ...base,
          'position': [1e308, 0],
        },
        {
          ...base,
          'position': [1e10, 0],
        },
        {...base, 'rotation': 1e308},
        {...base, 'scaleX': 1e15},
        {...base, 'scaleY': 1e-300},
        {...base, 'width': 1e-300},
        {...base, 'height': 1e308},
        {
          ...base,
          'crop': [0, 0, 1e-300, 1],
        },
        {...base, 'textAlign': 'unexpected'},
      ]) {
        expect(() => NoteObject.fromJson(payload), throwsFormatException);
      }
      expect(() => InkPoint.fromJson([1e308, 0]), throwsFormatException);
      expect(() => InkPoint.fromJson([0, -1e10]), throwsFormatException);
      expect(
        () => PageBackground.fromJson({'sourcePage': -1}),
        throwsFormatException,
      );
      expect(
        () => PageBackground.fromJson({'sourcePage': 1000001}),
        throwsFormatException,
      );
      for (final alignment in ['left', 'center', 'right']) {
        expect(
          NoteObject.fromJson({...base, 'textAlign': alignment}).textAlign,
          alignment,
        );
      }
    },
  );
  test(
    'native model roundtrip preserves mixed page backgrounds and editability',
    () {
      final note = Notebook(
        id: 'n',
        title: '笔记',
        pages: [
          NotePage(
            id: 'p',
            objects: [
              object('i'),
              NoteObject(
                id: 't',
                type: ObjectType.text,
                text: '你好\nα + β',
                fontSize: 24,
              ),
            ],
            background: const PageBackground(
              kind: BackgroundKind.pdf,
              assetId: 'pdf',
              sourcePage: 3,
            ),
          ),
          NotePage(
            id: 'q',
            width: 400,
            height: 300,
            background: const PageBackground(
              kind: BackgroundKind.image,
              assetId: 'photo',
            ),
          ),
        ],
      );
      final decoded = Notebook.fromJson(
        jsonDecode(jsonEncode(note.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.toJson(), note.toJson());
      expect(decoded.pages.first.objects.last.text, '你好\nα + β');
    },
  );

  test('unknown format and invalid geometry fail explicitly', () {
    final json = Notebook.blank().toJson();
    expect(
      () => Notebook.fromJson({...json, 'schemaVersion': 500}),
      throwsFormatException,
    );
    expect(
      () => NoteObject.fromJson({...object('i').toJson(), 'scaleX': 0}),
      throwsFormatException,
    );
    expect(() => cropFromJson([-0.1, 0, 1, 1]), throwsFormatException);
    expect(() => finiteNumber(double.nan), throwsFormatException);
  });

  test('editing transactions publish only committed results and cancellation rolls back', () {
    var persisted = 0;
    final editor = EditorController(
      Notebook.blank(),
      onChanged: (_) => persisted++,
    );
    editor.addObject(object('i'), select: true);
    expect(persisted, 1);
    final original = editor.page.objects.first;
    editor.beginTransaction('拖动');
    editor.transformSelection(delta: const Offset(100, 50));
    expect(persisted, 1);
    expect(editor.page.objects.first.position, const Offset(120, 80));
    editor.cancelTransaction();
    expect(identical(editor.page.objects.first, original), isTrue);
    expect(editor.undoCount, 1);
    editor.beginTransaction('拖动');
    editor.transformSelection(delta: const Offset(20, 0));
    editor.transformSelection(delta: const Offset(20, 0));
    editor.commitTransaction();
    expect(persisted, 2);
    expect(editor.undoCount, 2);
    editor.undo();
    expect(editor.page.objects.first.position, original.position);
    editor.redo();
    expect(editor.page.objects.first.position, const Offset(60, 30));
  });

  test('control-handle absolute preview avoids compounded transformation', () {
    final editor = EditorController(Notebook.blank());
    editor.addObject(object('i'), select: true);
    editor.beginTransaction();
    editor.transformSelection(
      delta: const Offset(20, 0),
      fromTransactionStart: true,
    );
    editor.transformSelection(
      delta: const Offset(30, 0),
      fromTransactionStart: true,
    );
    editor.commitTransaction();
    expect(editor.page.objects.single.position, const Offset(50, 30));
  });

  test(
    'clone and cross-page paste use new IDs and share original image assets',
    () {
      final editor = EditorController(
        Notebook.blank(),
        clipboard: EditorClipboard(),
      );
      editor.addObject(object('source'), select: true);
      editor.copySelection();
      editor.cloneSelection();
      expect(editor.page.objects.length, 2);
      expect(editor.page.objects.last.id, isNot('source'));
      expect(editor.page.objects.last.assetId, 'original');
      editor.addPage();
      editor.paste();
      expect(editor.page.objects.length, 1);
      expect(editor.page.objects.first.id, isNot('source'));
      expect(editor.page.objects.first.assetId, 'original');
      editor.undo();
      expect(editor.page.objects, isEmpty);
      editor.redo();
      expect(editor.page.objects, hasLength(1));
    },
  );

  test('crop is non-destructive, atomic and reversible', () {
    final editor = EditorController(Notebook.blank());
    editor.addObject(object('i'), select: true);
    editor.cropSelection(const Rect.fromLTWH(0.25, 0.1, 0.5, 0.8));
    expect(editor.page.objects.single.assetId, 'original');
    expect(editor.page.objects.single.crop.width, 0.5);
    editor.undo();
    expect(editor.page.objects.single.crop, const Rect.fromLTWH(0, 0, 1, 1));
    editor.redo();
    expect(editor.page.objects.single.crop.width, 0.5);
  });

  test(
    'locked objects cannot be moved, erased, cropped, reordered or deleted',
    () {
      final editor = EditorController(Notebook.blank());
      final locked = object('locked', locked: true);
      editor.addObject(locked, select: true);
      editor.transformSelection(delta: const Offset(100, 100));
      editor.cropSelection(const Rect.fromLTWH(0, 0, 0.5, 0.5));
      editor.deleteSelection();
      editor.bringToFront();
      expect(identical(editor.page.objects.single, locked), isTrue);
      editor.setSelectionLocked(false);
      editor.deleteSelection();
      expect(editor.page.objects, isEmpty);
    },
  );

  test('group selection is atomic and cloning remaps group identity', () {
    final editor = EditorController(Notebook.blank());
    editor.addObjects([
      object('a'),
      object('b').copyWith(position: const Offset(200, 30)),
    ], select: true);
    editor.groupSelection();
    final group = editor.page.objects.first.groupId;
    editor.clearSelection();
    editor.selectIds(['a']);
    expect(editor.selection, {'a', 'b'});
    editor.cloneSelection();
    expect(editor.selectedObjects, hasLength(2));
    expect(editor.selectedObjects.first.groupId, isNot(group));
    expect(
      editor.selectedObjects.first.groupId,
      editor.selectedObjects.last.groupId,
    );
  });

  test('page reordering preserves current page identity and duplication preserves grouping', () {
    final editor = EditorController(Notebook.blank());
    final firstId = editor.page.id;
    editor.addObject(object('a', group: 'g'));
    editor.addObject(object('b', group: 'g'));
    editor.duplicatePage();
    expect(editor.page.objects.first.groupId, editor.page.objects.last.groupId);
    expect(editor.page.objects.first.groupId, isNot('g'));
    editor.addPage();
    final thirdId = editor.page.id;
    editor.reorderPage(0, 2);
    expect(editor.page.id, thirdId);
    expect(editor.notebook.pages.last.id, firstId);
    editor.undo();
    expect(editor.notebook.pages.first.id, firstId);
    editor.deletePage();
    editor.deletePage();
    expect(editor.deletePage(), isFalse);
    expect(editor.notebook.pages, hasLength(1));
  });

  test(
    'selection, viewport-independent navigation do not enter content history',
    () {
      final editor = EditorController(Notebook.blank());
      editor.addObject(object('i'));
      editor.addPage();
      final count = editor.undoCount;
      editor.setPage(0);
      editor.selectAll();
      editor.clearSelection();
      expect(editor.undoCount, count);
    },
  );

  test('history is bounded and new edits invalidate redo branch', () {
    final editor = EditorController(Notebook.blank(), historyLimit: 3);
    for (var i = 0; i < 8; i++) {
      editor.addObject(object('$i'));
    }
    expect(editor.undoCount, 3);
    editor.undo();
    expect(editor.canRedo, isTrue);
    editor.addObject(object('new'));
    expect(editor.canRedo, isFalse);
  });

  test('align and distribution operate on page-space bounds', () {
    final editor = EditorController(Notebook.blank());
    editor.addObjects([
      object('a').copyWith(position: const Offset(0, 0)),
      object('b').copyWith(position: const Offset(100, 50)),
      object('c').copyWith(position: const Offset(300, 90)),
    ], select: true);
    editor.alignSelection('top');
    expect(
      editor.page.objects.map((o) => objectBounds(o).top).toSet().length,
      1,
    );
    editor.distributeSelection();
    final b = editor.page.objects.map(objectBounds).toList();
    expect(b[1].left - b[0].right, closeTo(b[2].left - b[1].right, 1e-8));
  });

  test(
    'undo cancels in-flight edit before undoing preceding committed command',
    () {
      final editor = EditorController(Notebook.blank());
      editor.addObject(object('i'), select: true);
      editor.beginTransaction();
      editor.transformSelection(delta: const Offset(30, 20));
      editor.undo();
      expect(editor.page.objects, isEmpty);
      expect(editor.hasTransaction, isFalse);
    },
  );
}

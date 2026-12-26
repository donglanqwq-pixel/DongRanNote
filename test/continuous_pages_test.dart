import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test('automatic tail has stable IDs and is not an edit on open', () {
    var saved = 0;
    final editor = EditorController(
      Notebook.blank(),
      automaticBlankPages: 2,
      onChanged: (_) => saved++,
    );
    expect(editor.notebook.pages, hasLength(3));
    expect(
      editor.notebook.pages.skip(1).every((p) => p.automaticBlank),
      isTrue,
    );
    final ids = editor.notebook.pages.map((p) => p.id).toList();
    editor.rename('新标题');
    expect(editor.notebook.pages.map((p) => p.id), ids);
    expect(saved, 1);
    expect(editor.undoCount, 1);
    editor.dispose();
  });

  test(
    'writing tail promotes it and undo restores the original tail exactly',
    () {
      final editor = EditorController(Notebook.blank(), automaticBlankPages: 2);
      final before = jsonEncode(editor.notebook.toJson());
      editor.setPage(2);
      editor.addInk(const [
        InkPoint(20, 20),
        InkPoint(40, 40),
      ], const BrushPreset());
      expect(editor.notebook.pages, hasLength(5));
      expect(editor.page.automaticBlank, isFalse);
      expect(
        editor.notebook.pages.skip(3).every((p) => p.automaticBlank),
        isTrue,
      );
      final writtenIds = editor.notebook.pages.map((p) => p.id).toList();
      editor.undo();
      expect(jsonEncode(editor.notebook.toJson()), before);
      editor.redo();
      expect(editor.notebook.pages.map((p) => p.id), writtenIds);
      expect(editor.page.objects, hasLength(1));
      editor.dispose();
    },
  );

  test(
    'automatic metadata is backward compatible and survives JSON reopen',
    () {
      final editor = EditorController(Notebook.blank(), automaticBlankPages: 2);
      final reopened = Notebook.fromJson(
        jsonDecode(jsonEncode(editor.notebook.toJson())),
      );
      final second = EditorController(reopened, automaticBlankPages: 2);
      expect(
        second.notebook.pages.map((p) => p.id),
        editor.notebook.pages.map((p) => p.id),
      );
      expect(second.notebook.pages, hasLength(3));
      expect(NotePage.fromJson({'id': 'legacy'}).automaticBlank, isFalse);
      second.dispose();
      editor.dispose();
    },
  );

  test(
    'erasing a used page does not remove its identity or an explicit page',
    () {
      final editor = EditorController(Notebook.blank(), automaticBlankPages: 2);
      editor.setPage(1);
      editor.addInk(const [
        InkPoint(20, 20),
        InkPoint(40, 40),
      ], const BrushPreset());
      final id = editor.page.id;
      editor.selectAll();
      editor.deleteSelection();
      expect(editor.page.id, id);
      expect(editor.page.isBlank, isTrue);
      expect(editor.page.automaticBlank, isFalse);
      expect(editor.notebook.pages, hasLength(4));
      editor.addPage();
      expect(editor.page.automaticBlank, isFalse);
      expect(editor.notebook.pages, hasLength(5));
      editor.dispose();
    },
  );

  test(
    'PDF, Markdown and image backgrounds count as content while paper rules do not',
    () {
      for (final kind in BackgroundKind.values) {
        final page = NotePage(
          id: kind.name,
          background: PageBackground(
            kind: kind,
            markdownRange: kind == BackgroundKind.markdown
                ? (firstBlock: 0, firstLine: 0, lastBlock: 0, endLine: 1)
                : null,
          ),
        );
        expect(
          page.isBlank,
          !const {BackgroundKind.pdf, BackgroundKind.image, BackgroundKind.markdown}.contains(kind),
        );
      }
    },
  );

  test(
    'mixed sizes are centred, gaps miss, and document coordinates round trip',
    () {
      final layout = ContinuousPageLayout([
        NotePage(id: 'a', width: 200, height: 300),
        NotePage(id: 'b', width: 400, height: 100),
      ]);
      expect(layout.bounds[0], const Rect.fromLTWH(100, 0, 200, 300));
      expect(layout.bounds[1], const Rect.fromLTWH(0, 324, 400, 100));
      expect(layout.size, const Size(400, 424));
      expect(layout.pageAt(const Offset(200, 312)), isNull);
      expect(layout.pageAt(const Offset(80, 100)), isNull);
      expect(layout.pageAt(const Offset(80, 350)), 1);
      expect(
        layout.toPage(1, layout.toDocument(1, const Offset(5, 8))),
        const Offset(5, 8),
      );
      expect(
        layout.visiblePages(const Rect.fromLTWH(0, 330, 400, 50), margin: 0),
        [1],
      );
    },
  );

  test(
    'sparse cross-page samples interpolate boundaries and undo together',
    () {
      final editor = EditorController(
        Notebook.blank(width: 400, height: 400),
        automaticBlankPages: 2,
      );
      final layout = ContinuousPageLayout(editor.notebook.pages);
      final parts = layout.splitInk(const [
        InkPoint(100, 380, time: 0, pressure: .2),
        InkPoint(100, 470, time: 90, pressure: .8),
      ]);
      expect(parts.keys, [0, 1]);
      expect(parts[0]!.single.last.offset, const Offset(100, 400));
      expect(parts[1]!.single.first.offset, const Offset(100, 0));
      expect(parts[1]!.single.last.offset, const Offset(100, 46));
      expect(parts[0]!.single.last.time, 20);
      expect(parts[1]!.single.first.pressure, closeTo(.2 + .6 * 44 / 90, 1e-9));
      editor.addInkAcrossPages(parts, const BrushPreset());
      expect(editor.notebook.pages[0].objects, hasLength(1));
      expect(editor.notebook.pages[1].objects, hasLength(1));
      expect(editor.undoCount, 1);
      expect(editor.notebook.pages, hasLength(4));
      final stroke = editor.notebook.pages[1].objects.single;
      expect(
        objectToPage(stroke, stroke.points.last.offset),
        const Offset(100, 46),
      );
      editor.undo();
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      expect(editor.notebook.pages, hasLength(3));
      editor.redo();
      expect(editor.notebook.pages[1].objects, hasLength(1));
      editor.dispose();
    },
  );

  test(
    'leave and reenter a page never connects separated stroke fragments',
    () {
      final layout = ContinuousPageLayout([
        NotePage(id: 'a', width: 100, height: 100),
      ]);
      final parts = layout.splitInk(const [
        InkPoint(20, 20),
        InkPoint(140, 20, time: 10),
        InkPoint(140, 80, time: 20),
        InkPoint(20, 80, time: 30),
      ]);
      expect(parts[0], hasLength(2));
      expect(parts[0]![0].last.offset, const Offset(100, 20));
      expect(parts[0]![1].first.offset, const Offset(100, 80));
      expect(layout.splitInk(const [InkPoint(20, 120)]), isEmpty);
    },
  );

  test('rotation capture uses the viewport polygon without prefetch pages', () {
    final layout = ContinuousPageLayout([
      NotePage(id: 'a', width: 100, height: 100),
      NotePage(id: 'b', width: 100, height: 100),
      NotePage(id: 'c', width: 100, height: 100),
    ]);
    expect(
      layout.pagesIntersectingPolygon(const [
        Offset(0, 0),
        Offset(100, 0),
        Offset(100, 130),
        Offset(0, 130),
      ]),
      [0, 1],
    );
    // The triangle's bounds overlap page b, but the visible polygon does not.
    expect(
      layout.pagesIntersectingPolygon(const [
        Offset(90, 90),
        Offset(220, 90),
        Offset(220, 220),
      ]),
      [0],
    );
    expect(
      layout.pagesIntersectingPolygon(const [
        Offset(0, 100),
        Offset(100, 100),
        Offset(100, 124),
        Offset(0, 124),
      ]),
      isEmpty,
    );
  });

  test('isolated page identities filter sparse strokes without changing coordinates', () {
    final layout = ContinuousPageLayout([
      NotePage(id: 'a', width: 100, height: 100),
      NotePage(id: 'b', width: 100, height: 100),
      NotePage(id: 'c', width: 100, height: 100),
    ]);
    final parts = layout.splitInk(
      const [InkPoint(50, 80), InkPoint(50, 300, time: 220)],
      allowedPageIds: {'a', 'b'},
    );
    expect(parts.keys, [0, 1]);
    expect(parts[1]!.single.first.offset, const Offset(50, 0));
    expect(parts[1]!.single.last.offset, const Offset(50, 100));
    expect(
      layout.splitInk(const [InkPoint(50, 260)], allowedPageIds: {'a', 'b'}),
      isEmpty,
    );
  });

  test('late viewport and strokes visit only intersecting pages in a long notebook', () {
    final layout = ContinuousPageLayout([
      for (var i = 0; i < 10000; i++)
        NotePage(id: 'p$i', width: 100, height: 100),
    ]);
    const top = 9900 * 124.0;
    expect(
      layout.visiblePages(
        const Rect.fromLTWH(0, top + 20, 100, 180),
        margin: 0,
      ),
      [9900, 9901],
    );
    expect(
      layout.splitInk(const [
        InkPoint(50, top + 80),
        InkPoint(50, top + 180, time: 100),
      ]).keys,
      [9900, 9901],
    );
  });
}

import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  setUpAll(() async {
    await loadTestFonts();
  });
  testWidgets('page menu deletes directly and multi-delete is one undo', (
    tester,
  ) async {
    tester.useView(const Size(1100, 1500));
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('多选页面');
    await repo.saveNotebook(
      note.copyWith(
        pages: [
          for (final (id, label) in [
            (note.pages.first.id, '首页'),
            ('page-second', '第二页'),
            ('page-third', '第三页'),
          ])
            NotePage(
              id: id,
              label: label,
              objects: [
                NoteObject(id: 'text-$id', type: ObjectType.text, text: label),
              ],
            ),
        ],
      ),
    );
    final capture = GlobalKey();
    Future<void> render(String name) async {
      await tester.runAsync(() async {
        final image =
            await (capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final frame = img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: bytes!.buffer,
          numChannels: 4,
        );
        image.dispose();
        final outputFile = File(
          'artifacts/reports/verification/note-snapshots-ui/$name.jpg',
        );
        await outputFile.parent.create(recursive: true);
        await outputFile.writeAsBytes(img.encodeJpg(frame, quality: 83));
      });
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(note.title));
    await tester.pumpAndSettle();
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('页面导航'));
    await tester.pumpAndSettle();
    final initial = editor.notebook.pages.map((p) => p.id).toList();
    final first = find.byKey(ValueKey('page-thumbnail-${initial.first}'));
    final second = find.byKey(const ValueKey('page-thumbnail-page-second'));
    await tester.ensureVisible(second);
    await tester.longPress(second);
    await tester.pumpAndSettle();
    final third = find.byKey(const ValueKey('page-thumbnail-page-third'));
    final rail = find.byKey(const ValueKey('page-navigation-rail'));
    // The surrounding scroll view can re-anchor the panel while it shrinks.
    // Measure the gap that actually closes between the surviving thumbnails.
    double spacing() => tester.getTopLeft(third).dy - tester.getTopLeft(first).dy;
    final beforeDeletion = spacing();
    expect(beforeDeletion, 492.0);
    double railHeight() => tester.getSize(rail).height;
    final originalHeight = railHeight();
    expect(originalHeight, 3 * 246.0);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('note-command-menu-entries')),
        matching: find.byWidgetPredicate(
          (w) => w is FractionallySizedBox && w.widthFactor == .85,
        ),
      ),
      findsNWidgets(3),
    );
    await render('page-navigation-delete-before');
    await tester.tap(find.text('删除第 2 页'));
    // The menu closes before dispatching the command. Observe the first
    // document-change frame rather than skipping the entire page transition.
    for (
      var frame = 0;
      frame < 24 && editor.notebook.pages.any((p) => p.id == 'page-second');
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final departure = find.byKey(
      const ValueKey('page-removal-opacity-page-second'),
    );
    await tester.pump();
    expect(departure, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget<Opacity>(departure).opacity, inExclusiveRange(0, 1));
    expect(
      railHeight(),
      inExclusiveRange(originalHeight - 246, originalHeight),
    );
    final whileDeleting = spacing();
    await render('page-navigation-delete-moving');
    expect(whileDeleting, inExclusiveRange(246.0, beforeDeletion));
    await tester.pumpAndSettle();
    expect(departure, findsNothing);
    expect(railHeight(), originalHeight - 246);
    expect(spacing(), 246.0);
    await render('page-navigation-delete-after');
    expect(find.byType(NoteDialog), findsNothing);
    expect(editor.page.id, initial.first);
    expect(
      editor.notebook.pages.map((p) => p.id),
      initial.where((id) => id != 'page-second'),
    );
    editor.undo();
    await tester.pumpAndSettle();
    expect(editor.notebook.pages.map((p) => p.id), initial);

    await Scrollable.ensureVisible(tester.element(first), alignment: .4);
    await tester.pumpAndSettle();
    await tester.longPress(first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 页'), findsOneWidget);
    final paper = tester.getRect(first);
    final checkbox = tester.getRect(
      find.byKey(ValueKey('page-select-${initial.first}')),
    );
    final grip = tester.getRect(
      find.byKey(ValueKey('page-grip-${initial.first}')),
    );
    final title = tester.getRect(find.text('1 · 首页'));
    expect(checkbox.left, closeTo(paper.left + 2, .01));
    expect(grip.right, closeTo(paper.right - 2, .01));
    expect(checkbox.top, closeTo(grip.top, .01));
    expect(title.center.dx, closeTo(paper.center.dx, .01));
    expect(title.top, greaterThan(paper.bottom));
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(editor.page.id, initial.first);
    expect(find.text('已选 2 页'), findsOneWidget);
    final undoBefore = editor.undoCount;
    await tester.ensureVisible(find.byTooltip('删除'));
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    expect(find.text('已选 2 页'), findsNothing);
    expect(editor.notebook.pages.map((p) => p.id), initial.skip(2));
    expect(editor.page.id, initial[2]);
    expect(editor.undoCount, undoBefore + 1);
    expect(railHeight(), originalHeight - 492);
    await render('page-navigation-delete-multiple');
    editor.undo();
    await tester.pumpAndSettle();
    expect(editor.notebook.pages.map((p) => p.id), initial);
    expect(editor.deletePages(initial.toSet()), isFalse);
    expect(editor.notebook.pages.map((p) => p.id), initial);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  });

  for (final size in [
    const Size(390, 844),
    const Size(844, 390),
    const Size(1100, 850),
  ]) {
    testWidgets('left page rail works at $size', (tester) async {
      tester.useView(const Size(1100, 850), textScale: 1.0);
      await tester.runAsync(loadTestFonts);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('导航验证');
      await repo.saveNotebook(
        note.copyWith(
          pages: [
            NotePage(
              id: 'first',
              objects: [
                NoteObject(id: 'title', type: ObjectType.text, text: '导航验证'),
              ],
            ),
          ],
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(note.title));
      await tester.tap(find.text(note.title));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'editor opening');
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'more tools');
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('页面导航'));
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      final rail = find.byKey(const ValueKey('page-navigation-rail'));
      expect(rail, findsOneWidget);
      expect(tester.getSize(rail).width, greaterThan(240));
      final utility = tester.getRect(
        find.byKey(const ValueKey('editor-utility-panel')),
      );
      final railRect = tester.getRect(rail);
      final padding = MediaQuery.paddingOf(tester.element(rail));
      expect(utility.left, padding.left + 12);
      expect(railRect.left, greaterThan(utility.left));
      expect(railRect.top, greaterThan(utility.top));
      expect(railRect.top, greaterThanOrEqualTo(padding.top + 12));
      expect(
        railRect.right,
        lessThanOrEqualTo(size.width - padding.right - 12),
      );
      expect(
        tester
            .widget<ReorderableListView>(find.byType(ReorderableListView))
            .scrollDirection,
        Axis.vertical,
      );
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final before = editor.notebook.pages.length;
      final thumbnail = find.byKey(
        ValueKey('page-thumbnail-${editor.notebook.pages.first.id}'),
      );
      await tester.ensureVisible(thumbnail);
      await tester.longPress(thumbnail);
      await tester.pumpAndSettle();
      await tester.tap(find.text('新增页面').last);
      await tester.pumpAndSettle();
      expect(editor.notebook.pages.length, greaterThan(before));
      final current = editor.pageIndex;
      await tester.ensureVisible(
        find.byKey(const ValueKey('page-jump-previous')),
      );
      await tester.tap(find.byKey(const ValueKey('page-jump-previous')));
      await tester.pumpAndSettle();
      expect(editor.pageIndex, current - 1);
      await tester.tap(find.byKey(const ValueKey('page-jump-next')));
      await tester.pumpAndSettle();
      expect(editor.pageIndex, current);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await saveTestFrame(
          boundary,
          'artifacts/reports/verification/donglan/page-navigation-${size.width.toInt()}x${size.height.toInt()}.jpg',
          jpegQuality: 85,
        );
      });
      await tester.ensureVisible(find.byTooltip('页面导航'));
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      expect(rail.hitTestable(), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

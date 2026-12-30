import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/page_jump_control.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

import 'support/test_view.dart';
import 'support/font_fixtures.dart';

Notebook _notebook({bool scratchpadMode = true}) => Notebook(
  id: 'scratch-test',
  title: '草稿练习',
  scratchpadMode: scratchpadMode,
  pages: [
    NotePage(id: 'one', width: 400, height: 500),
    NotePage(id: 'two', width: 500, height: 400),
  ],
);

void main() {
  setUpAll(() async {
    await loadTestFonts();
  });

  test('scratchpad creates only requested pages and shares paper/undo', () {
    final editor = EditorController(_notebook(), automaticBlankPages: 2);
    addTearDown(editor.dispose);
    expect(editor.notebook.pages, hasLength(2));
    editor.applyPaperStyle(
      PaperStyle(width: 300, height: 400, kind: BackgroundKind.grid),
      scope: PaperStyleScope.newPages,
    );
    editor.addPage();
    expect(editor.notebook.pages.map((p) => p.id).last, 'two');
    expect(editor.pageIndex, 1);
    expect(editor.page.width, 300);
    expect(editor.page.background.kind, BackgroundKind.grid);
    expect(editor.page.objects, isEmpty);
    expect(editor.notebook.pages, hasLength(3));
    editor.undo();
    expect(editor.notebook.pages.map((p) => p.id), ['one', 'two']);
    editor.redo();
    expect(editor.notebook.pages, hasLength(3));
    editor.setScratchpadMode(false);
    expect(editor.notebook.pages.take(3).map((p) => p.id), [
      'one',
      editor.notebook.pages[1].id,
      'two',
    ]);
    final ids = editor.notebook.pages.map((p) => p.id).toList();
    editor.setScratchpadMode(true);
    expect(editor.notebook.pages.map((p) => p.id), ids);
  });

  test(
    'page-local selection, transforms and erase preserve hidden linked views',
    () {
      final ink = NoteObject(
        id: 'ink',
        type: ObjectType.ink,
        position: const Offset(20, 20),
        width: 80,
        height: 80,
        points: [InkPoint(0, 0), InkPoint(80, 80)],
        crossPageId: 'linked',
        groupId: 'group',
      );
      final hidden = ink.copyWith(id: 'hidden');
      final editor = EditorController(
        Notebook(
          id: 'linked',
          title: 'Linked views',
          scratchpadMode: true,
          pages: [
            NotePage(id: 'a', objects: [ink]),
            NotePage(id: 'b', objects: [hidden]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      editor.selectLasso([
        const Offset(0, 0),
        const Offset(120, 0),
        const Offset(120, 120),
        const Offset(0, 120),
      ]);
      expect(editor.selectionByPage.keys, ['a']);
      editor.deleteSelection();
      expect(editor.page.objects, isEmpty);
      expect(editor.notebook.pages[1].objects.single, same(hidden));
      editor.undo();
      editor.selectIds({'ink'});
      editor.transformSelection(delta: const Offset(0, 50), rotation: .2);
      expect(editor.notebook.pages[1].objects.single, same(hidden));
      expect(editor.page.objects.single.crossPageId, isNull);
      editor.undo();
      expect(editor.page.objects.single.crossPageId, 'linked');
      editor.erase([const Offset(60, 60)], radius: 12, wholeStroke: true);
      expect(editor.page.objects, isEmpty);
      expect(editor.notebook.pages[1].objects.single, same(hidden));
      editor.undo();
      expect(editor.page.objects.single, same(ink));
    },
  );

  testWidgets('single-page canvas isolates input and restores per-page views', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final editor = EditorController(_notebook(), automaticBlankPages: 2);
    final media = MediaService(repo);
    final viewport = ViewportController();
    final key = GlobalKey<NoteCanvasState>();
    final coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.move,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoteCanvas(
            key: key,
            editor: editor,
            media: media,
            viewport: viewport,
            coordinator: coordinator,
            brush: const BrushPreset(),
            settings: const {},
            recognizer: null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-view-one')), findsOneWidget);
    expect(find.byKey(const ValueKey('page-view-two')), findsNothing);
    viewport.setTransform(
      scale: 2,
      rotation: .3,
      translation: const Offset(-100, -140),
    );
    await tester.pumpAndSettle();
    final first = viewport.snapshot;
    editor.setPage(1);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-view-one')), findsNothing);
    expect(find.byKey(const ValueKey('page-view-two')), findsOneWidget);
    viewport.setTransform(
      scale: 1.5,
      rotation: -.2,
      translation: const Offset(40, 60),
    );
    await tester.pumpAndSettle();
    final second = viewport.snapshot;
    editor.setPage(0);
    await tester.pumpAndSettle();
    expect(viewport.translation, first.translation);
    expect(viewport.scale, first.scale);
    expect(viewport.rotation, first.rotation);
    editor.setPage(1);
    await tester.pumpAndSettle();
    expect(viewport.translation, second.translation);
    expect(viewport.scale, second.scale);
    expect(viewport.rotation, second.rotation);
    editor.setPage(0);
    editor.setPage(1);
    await tester.pumpAndSettle();
    expect(viewport.translation, second.translation);
    expect(viewport.scale, second.scale);
    editor.setPage(0);
    await tester.pumpAndSettle();
    expect(viewport.translation, first.translation);
    editor.setPage(1);
    await tester.pumpAndSettle();
    // Mode changes keep the current paper at the same screen position even
    // when the current page is not first and the view is rotated.
    final anchor = viewport.documentToScreen(const Offset(80, 90));
    editor.setScratchpadMode(false);
    await tester.pumpAndSettle();
    final continuousAnchor = key.currentState!.screenToPage(anchor);
    expect((continuousAnchor - const Offset(80, 90)).distance, lessThan(1e-6));
    editor.setScratchpadMode(true);
    await tester.pumpAndSettle();
    expect(
      (viewport.documentToScreen(const Offset(80, 90)) - anchor).distance,
      lessThan(1e-6),
    );
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pumpAndSettle();
    final writing = await tester.startGesture(
      const Offset(100, 100),
      kind: PointerDeviceKind.stylus,
    );
    await writing.moveBy(const Offset(60, 30));
    await writing.up();
    await tester.pumpAndSettle();
    expect(editor.page.objects, hasLength(1));
    expect(editor.page.objects.single.type, ObjectType.ink);
    expect(editor.notebook.pages.first.objects, isEmpty);
    editor.undo();
    await tester.pumpAndSettle();
    expect(editor.page.id, 'two');
    expect(editor.page.objects, isEmpty);
    final retainedPages = editor.notebook.pages.map((p) => p.id).toList();
    // The old continuous position of page one is outside this paper. Panning
    // there cannot navigate to it, and a new stroke cannot reach a hidden page.
    viewport.setTransform(
      scale: 1,
      rotation: 0,
      translation: const Offset(0, -525),
    );
    await tester.pumpAndSettle();
    expect(editor.page.id, 'two');
    final pen = await tester.startGesture(
      const Offset(100, 100),
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(60, 30));
    await pen.up();
    await tester.pumpAndSettle();
    expect(editor.notebook.pages.first.objects, isEmpty);
    expect(editor.notebook.pages.map((p) => p.id), retainedPages);
    editor.setScratchpadMode(false);
    await tester.pumpAndSettle();
    editor.setScratchpadMode(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-view-two')), findsOneWidget);
    expect(find.byKey(const ValueKey('page-view-one')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await repo.close();
  });

  for (final spec in [
    (name: 'light', dark: false, size: const Size(1120, 900), text: 1.0),
    (name: 'dark', dark: true, size: const Size(700, 1000), text: 1.5),
    (name: 'phone', dark: false, size: const Size(390, 844), text: 1.3),
  ]) {
    testWidgets('ordinary entry scratchpad ${spec.name}', (tester) async {
      if (spec.name != 'phone') {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
      }
      tester.useView(
        spec.size,
        safeArea: const FakeViewPadding(top: 24, bottom: 20),
        textScale: spec.text,
      );
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({
        'theme': spec.dark ? 'dark' : 'light',
        'toolbarDock': 'bottom',
      });
      await repo.saveNotebook(_notebook());
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('草稿练习'));
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      expect(
        MediaQuery.sizeOf(tester.element(find.byType(NoteCanvas))),
        spec.size,
      );
      expect(
        tester.widget<FloatingToolbar>(find.byType(FloatingToolbar)).scale,
        1.0,
      );
      final editor = canvas.editor;
      expect(editor.notebook.pages, hasLength(2));
      Future<void> tapTool(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      final previous = find.byKey(const ValueKey('toolbar-previous'));
      final next = find.byKey(const ValueKey('toolbar-next'));
      await tapTool(previous);
      expect(editor.pageIndex, 0);
      await tapTool(next);
      expect(editor.pageIndex, 1);
      await tapTool(next);
      expect(editor.pageIndex, 2);
      expect(editor.notebook.pages, hasLength(3));
      await tapTool(find.byTooltip('撤销'));
      expect(editor.notebook.pages, hasLength(2));
      await tapTool(previous);
      expect(editor.pageIndex, 0);
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('新建页'), findsOneWidget);
      await tapTool(find.byTooltip('新建页'));
      final newId = editor.page.id;
      expect(editor.pageIndex, 1);
      expect(editor.notebook.pages, hasLength(3));
      expect(find.byKey(ValueKey('page-view-$newId')), findsOneWidget);
      await tapTool(find.byTooltip('笔记与页面'));
      final toggle = find.byKey(const ValueKey('scratchpad-mode'));
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      final row = ['适合页面', '缩放 100%', '旋转归零']
          .map(
            (label) => tester.getRect(
              find.ancestor(
                of: find.text(label),
                matching: find.byType(TextButton),
              ),
            ),
          )
          .toList();
      expect(row.map((r) => r.top).toSet(), hasLength(1));
      expect(row.map((r) => r.bottom).toSet(), hasLength(1));
      final fit = find.ancestor(
        of: find.text('适合页面'),
        matching: find.byType(TextButton),
      );
      final icon = tester.getRect(
        find.descendant(of: fit, matching: find.byType(Icon)),
      );
      final label = tester.getRect(find.text('适合页面'));
      expect(icon.top - row.first.top, greaterThanOrEqualTo(7.9));
      expect(row.first.bottom - label.bottom, greaterThanOrEqualTo(7.9));
      if (spec.name != 'phone') {
        expect(icon.center.dy, closeTo(label.center.dy, 1));
      }
      Future<void> capturePanel(String suffix) async {
        await tester.runAsync(() async {
          await Directory('artifacts/reports/verification/scratchpad')
              .create(recursive: true);
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            'artifacts/reports/verification/scratchpad/${spec.name}$suffix.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      // With no content the panel lists only the current writing sheet.
      List<int>? numbers() => tester
          .widget<PageJumpControl>(find.byType(PageJumpControl))
          .pageNumbers;
      expect(numbers(), [2]);
      for (final page in editor.notebook.pages) {
        editor.addObjectsToPage(page.id, [
          NoteObject(
            id: 'mark-${page.id}',
            type: ObjectType.ink,
            points: const [InkPoint(40, 40), InkPoint(80, 70)],
          ),
        ]);
      }
      await tester.pumpAndSettle();
      expect(numbers(), [1, 2, 3]);
      await capturePanel('');
      final toggleNavigation = find.byKey(
        const ValueKey('page-navigation-toggle'),
      );
      final panel = find.byKey(const ValueKey('editor-utility-panel'));
      final rail = find.byKey(const ValueKey('page-navigation-rail'));
      final bounds = tester.getRect(panel);
      expect(bounds.top, closeTo(36, .1));
      expect(bounds.bottom, closeTo(spec.size.height - 32, .1));
      expect(bounds.left, closeTo(12, .1));
      expect(bounds.width, closeTo(spec.name == 'phone' ? 280 : 340, .1));
      for (final opening in [true, false]) {
        await tester.tap(toggleNavigation);
        for (var i = 0; i <= 16; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull);
          expect(tester.getRect(panel), bounds);
          if (i == 6 || i == 16 && opening) {
            await capturePanel('-nav-${opening ? 'in' : 'out'}-$i');
          }
        }
        await tester.pumpAndSettle();
        if (opening) {
          expect(
            find.byKey(const ValueKey('page-thumbnail-one')).hitTestable(),
            findsOneWidget,
          );
        }
      }
      expect(rail.hitTestable(), findsNothing);
      await tester.tap(find.byKey(const ValueKey('page-jump-previous')));
      await tester.pumpAndSettle();
      expect(editor.page.id, 'one');
      await tester.tap(find.byKey(const ValueKey('page-jump-next')));
      await tester.pumpAndSettle();
      expect(editor.page.id, newId);
      final panelNext = find.byKey(const ValueKey('page-jump-next'));
      await tester.tap(panelNext);
      await tester.pumpAndSettle();
      expect(editor.page.id, 'two');
      await tester.tap(panelNext);
      await tester.pumpAndSettle();
      expect(editor.pageIndex, 3);
      expect(editor.notebook.pages, hasLength(4));
      await tapTool(find.byTooltip('撤销'));
      expect(editor.notebook.pages, hasLength(3));
      await tester.tap(find.byKey(const ValueKey('page-jump-previous')));
      await tester.pumpAndSettle();
      expect(editor.page.id, newId);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await capturePanel('-bottom');
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(previous, findsNothing);
      expect(next, findsNothing);
      await capturePanel('-ordinary');
      expect(editor.notebook.scratchpadMode, isFalse);
      expect(find.byTooltip('新建页'), findsNothing);
      expect(editor.notebook.pages.take(3).map((p) => p.id), [
        'one',
        newId,
        'two',
      ]);
      double spacing(String end, String start) =>
          tester.getCenter(find.byTooltip(end)).dx -
          tester.getCenter(find.byTooltip(start)).dx;
      // On mobile More stays pinned while the tool strip scrolls.
      double primary() => spec.name == 'phone'
          ? tester.getCenter(find.byTooltip('更多工具')).dx
          : spacing('更多工具', '调笔');
      double secondary() => spacing('收起工具栏', '笔记与页面');
      final before = [primary(), secondary()];
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump();
      expect(primary(), closeTo(before.first, .1));
      expect(secondary(), closeTo(before.last, .1));
      Future<void> halfTransition() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 11));
          if (spec.name == 'phone') {
            expect(primary(), closeTo(before.first, .1));
          }
        }
      }

      await halfTransition();
      final middle = [primary(), secondary()];
      await capturePanel('-moving');
      await halfTransition();
      await tester.pumpAndSettle();
      final after = [primary(), secondary()];
      for (var i = 0; i < 2; i++) {
        if (spec.name == 'phone' && i == 0) {
          expect(middle[i], closeTo(before[i], .1));
          expect(after[i], closeTo(before[i], .1));
          continue;
        }
        expect(middle[i], greaterThan(before[i]));
        expect(middle[i], lessThan(after[i]));
      }
      if (spec.name == 'phone') {
        await tester.tap(toggle);
        await tester.pump();
        await halfTransition();
        await tester.tap(toggle);
        await tester.pump();
        await halfTransition();
        await capturePanel('-reversed');
        await halfTransition();
        await tester.pumpAndSettle();
        expect(primary(), closeTo(before.first, .1));
      }
      expect(previous, findsOneWidget);
      expect(next, findsOneWidget);
      expect(editor.notebook.scratchpadMode, isTrue);
      expect(find.byTooltip('新建页'), findsOneWidget);
      expect(find.byKey(ValueKey('page-view-$newId')), findsOneWidget);
      expect(find.byKey(const ValueKey('page-view-one')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}

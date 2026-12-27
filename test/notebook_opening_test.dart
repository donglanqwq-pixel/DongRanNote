import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import 'support/font_fixtures.dart';

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final frame =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    final rgba = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final image = img.Image.fromBytes(
      width: frame.width,
      height: frame.height,
      bytes: rgba.buffer,
      numChannels: 4,
    );
    final file = File(
      'artifacts/reports/verification/notebook-opening/$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(image, quality: 75));
    frame.dispose();
  });
}

class _DelayedPages extends MemoryKeyValueStore {
  final pageReads = <String>[];
  Completer<void>? gate;
  Completer<void>? failureGate;
  String? failure;
  bool blocked = false;
  int notebookCommits = 0;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (writes.containsKey('notebook/long')) notebookCommits++;
    await super.commit(writes, deletes: deletes);
  }

  @override
  Future<Uint8List?> read(String key) async {
    if (key.startsWith('page/')) {
      pageReads.add(key);
      if (key == failure) {
        await failureGate?.future;
        throw StateError('page unavailable');
      }
      if (gate != null && key != 'page/long/p20' && key != 'page/long/p0') {
        blocked = true;
        await gate!.future;
      }
    }
    return super.read(key);
  }
}

class _ShareCapture extends SharePlatform {
  final calls = <ShareParams>[];
  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    return const ShareResult('', ShareResultStatus.success);
  }
}

Notebook _longNote() => Notebook(
  id: 'long',
  title: '长笔记',
  pages: [
    for (var i = 0; i < 40; i++)
      NotePage(
        id: 'p$i',
        objects: [
          NoteObject(id: 'original-$i', type: ObjectType.text, text: '原页 $i'),
        ],
      ),
  ],
);

Future<LibraryRepository> _cold(
  _DelayedPages store, {
  bool linked = false,
}) async {
  final writer = await LibraryRepository.open(store: store);
  final note = _longNote();
  await writer.saveNotebook(
    linked
        ? note.copyWith(
            pages: [
              for (var i = 0; i < note.pages.length; i++)
                i == 19 || i == 20
                    ? note.pages[i].copyWith(
                        objects: [
                          ...note.pages[i].objects,
                          NoteObject(
                            id: 'linked-$i',
                            type: ObjectType.ink,
                            crossPageId: 'initial-shared',
                            points: [InkPoint(30, 90), InkPoint(90, 90)],
                          ),
                        ],
                      )
                    : note.pages[i],
            ],
          )
        : note,
  );
  await writer.saveSettings({'shapeAssist': false});
  await writer.rememberNotebookPage('long', 'p20');
  await writer.close();
  store.pageReads.clear();
  store.notebookCommits = 0;
  return LibraryRepository.openCatalog(store: store);
}

void main() {
  for (final initialPage in [0, 20, 39]) {
    testWidgets('backfill visits nearest pages once from page $initialPage', (
      tester,
    ) async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      final opening = await repo.openNotebookPage(
        'long',
        initialPageId: 'p$initialPage',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
          ),
        ),
      );
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      expect(editor.page.id, 'p$initialPage');
      expect(editor.notebookComplete, isFalse);
      for (var i = 0; i < 100 && !editor.notebookComplete; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(editor.notebookComplete, isTrue);
      final expected = <String>['page/long/p$initialPage'];
      for (var distance = 1; distance < 40; distance++) {
        if (initialPage - distance >= 0) {
          expected.add('page/long/p${initialPage - distance}');
        }
        if (initialPage + distance < 40) {
          expected.add('page/long/p${initialPage + distance}');
        }
      }
      expect(store.pageReads, expected);
      expect(editor.page.id, 'p$initialPage');
      expect(editor.notebook.pages.take(40).map((page) => page.id), [
        for (var i = 0; i < 40; i++) 'p$i',
      ]);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  testWidgets('backfill retry keeps admitted pages and current edits', (
    tester,
  ) async {
    final store = _DelayedPages();
    final repo = await _cold(store);
    final opening = await repo.openNotebookPage('long');
    store.failure = 'page/long/p18';
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(
          repository: repo,
          notebook: opening.notebook,
          opening: opening,
        ),
      ),
    );
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    editor.addObject(
      NoteObject(id: 'retry-edit', type: ObjectType.text, text: '保留编辑'),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(editor.notebookComplete, isFalse);
    expect(store.pageReads, [
      'page/long/p20',
      'page/long/p19',
      'page/long/p21',
      'page/long/p18',
    ]);
    expect(find.textContaining('其余页面读取失败'), findsOneWidget);
    store.failure = null;
    // Saving retries completion through the same user-facing recovery action.
    await tester.tap(find.text('重试保存').hitTestable());
    for (var i = 0; i < 100 && !editor.notebookComplete; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(editor.notebookComplete, isTrue);
    expect(editor.page.id, 'p20');
    expect(editor.page.objects.last.id, 'retry-edit');
    expect(
      store.pageReads.where((key) => key == 'page/long/p19'),
      hasLength(1),
    );
    expect(
      store.pageReads.where((key) => key == 'page/long/p21'),
      hasLength(1),
    );
    expect(
      store.pageReads.where((key) => key == 'page/long/p18'),
      hasLength(2),
    );
    expect(store.pageReads.toSet(), hasLength(40));
    await tester.pumpAndSettle();
    expect(repo.notebook('long')!.pages[20].objects.last.id, 'retry-edit');
    editor.undo();
    expect(editor.page.objects.single.id, 'original-20');
    editor.redo();
    expect(editor.page.objects.last.id, 'retry-edit');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('input during a page read retries that page before advancing', (
    tester,
  ) async {
    final store = _DelayedPages();
    final repo = await _cold(store);
    final opening = await repo.openNotebookPage('long');
    final gate = store.gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(
          repository: repo,
          notebook: opening.notebook,
          opening: opening,
        ),
      ),
    );
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    await tester.pump(const Duration(milliseconds: 550));
    expect(store.blocked, isTrue);
    expect(store.pageReads, ['page/long/p20', 'page/long/p19']);
    final pen = await tester.startGesture(
      const Offset(420, 360),
      kind: ui.PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(20, 10));
    gate.complete();
    await tester.pump(const Duration(milliseconds: 200));
    expect(editor.notebookComplete, isFalse);
    expect(store.pageReads, ['page/long/p20', 'page/long/p19']);
    await pen.up();
    for (var i = 0; i < 100 && !editor.notebookComplete; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(editor.notebookComplete, isTrue);
    expect(store.pageReads.take(4), [
      'page/long/p20',
      'page/long/p19',
      'page/long/p19',
      'page/long/p21',
    ]);
    expect(store.pageReads.toSet(), hasLength(40));
    expect(editor.page.id, 'p20');
    expect(editor.page.objects.last.type, ObjectType.ink);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('complete opening is immediately usable without backfill reads', (
    tester,
  ) async {
    final store = _DelayedPages();
    final repo = await _cold(store);
    await repo.loadNotebook('long');
    final opening = await repo.openNotebookPage('long');
    expect(opening.complete, isTrue);
    store.pageReads.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(
          repository: repo,
          notebook: opening.notebook,
          opening: opening,
        ),
      ),
    );
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    expect(editor.notebookComplete, isTrue);
    expect(editor.page.id, 'p20');
    await tester.pump(const Duration(seconds: 2));
    expect(store.pageReads, isEmpty);
    expect(editor.notebook.pages[39].objects.single.id, 'original-39');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets(
    'cold editor completes without opening navigation while mouse is hovering',
    (tester) async {
      final repo = await _cold(_DelayedPages());
      final opening = await repo.openNotebookPage('long');
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
          ),
        ),
      );
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      expect(canvas.editor.notebookComplete, isFalse);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(300, 280));
      for (var i = 0; i < 75; i++) {
        await mouse.moveTo(Offset(320 + (i % 2) * 4, 330));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(canvas.editor.notebookComplete, isTrue);
      expect(canvas.editor.page.id, 'p20');
      expect(canvas.editor.notebook.pages[21].objects.single.id, 'original-21');
      expect(find.byKey(const ValueKey('page-navigation-rail')), findsNothing);
      // Scroll the canvas itself; verify the newly admitted neighbouring
      // page has an actual render subtree, not only a hydrated model.
      canvas.viewport.setTransform(
        scale: 1,
        translation: const Offset(0, -21 * (842 + 24)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 221));
      expect(canvas.editor.page.id, 'p21');
      final visiblePage = find.byKey(const ValueKey('page-view-p21'));
      expect(visiblePage, findsOneWidget);
      expect(tester.getRect(visiblePage).height, closeTo(842, .01));
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets(
    'page workspace and current-page actions do not wait for the other 39 pages',
    (t) async {
      t.view.physicalSize = const Size(1180, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final store = _DelayedPages(),
          repo = await _cold(store),
          opening = await repo.openNotebookPage('long');
      store.gate = Completer<void>();
      await t.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('更多工具'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('笔记与页面'));
      await t.pumpAndSettle();
      final canvas = t.widget<NoteCanvas>(find.byType(NoteCanvas));
      final editor = canvas.editor;
      expect(store.blocked, true);
      expect(editor.notebookComplete, false);
      expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsOneWidget);
      final jump = find.byKey(const ValueKey('page-jump-input'));
      expect(t.widget<TextField>(jump).controller!.text, '21');
      expect(find.text('/ 40'), findsOneWidget);
      canvas.viewport.setTransform(scale: 1.4, rotation: .2);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('视口 100%'));
      await t.pumpAndSettle();
      expect(canvas.viewport.scale, 1);
      await t.tap(find.byTooltip('画布归正 0°'));
      await t.pumpAndSettle();
      expect(canvas.viewport.rotation, 0);
      await t.tap(find.byKey(const ValueKey('page-jump-next')));
      await t.pump();
      expect(editor.page.id, 'p20');
      expect(editor.notebookComplete, false);
      store.gate!.complete();
      // Memory reads have completed. A foreground jump must yield to input
      // without paying the background throttle once per remaining page.
      for (var i = 0; i < 200 && editor.page.id != 'p21'; i++) {
        await t.pump(const Duration(milliseconds: 1));
      }
      expect(editor.notebookComplete, true);
      expect(editor.page.id, 'p21');
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test(
    'invalid local navigation is ignored without hiding authoritative failures',
    () async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      for (final bytes in [
        Uint8List.fromList([0xff]),
        encodeJson([]),
        encodeJson({'pageId': 'removed'}),
      ]) {
        store.records['navigation/last-page/long'] = bytes;
        final opening = await repo.openNotebookPage('long');
        expect(opening.initialPageId, 'p0');
      }
      store.failure = 'page/long/p0';
      await expectLater(repo.openNotebookPage('long'), throwsStateError);
      await repo.close();
    },
  );

  for (final narrow in [true, false]) {
    testWidgets(
      'clean read failure allows return and does not rewrite the note narrow=$narrow',
      (tester) async {
        final size = narrow ? const Size(390, 844) : const Size(1100, 820);
        final padding = FakeViewPadding(
          top: narrow ? 44 : 0,
          bottom: narrow ? 34 : 0,
        );
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.6 : 1;

        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });

        final store = _DelayedPages();
        final repo = await _cold(store);
        await repo.saveSettings({'theme': narrow ? 'dark' : 'light'});
        store.failure = 'page/long/p19';
        final failureGate = store.failureGate = Completer<void>();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('长笔记'));
        await tester.pumpAndSettle();
        final warning = find.textContaining('其余页面读取失败');
        final retry = find.text('重试读取');
        await tester.pump(const Duration(milliseconds: 550));
        expect(warning, findsNothing);
        failureGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        expect(warning, findsOneWidget);
        expect(retry.hitTestable(), findsNothing, reason: 'Still entering');
        await tester.pumpAndSettle();
        expect(retry.hitTestable(), findsOneWidget);
        expect(find.textContaining('当前修改尚未保存'), findsNothing);
        expect(find.text('导出当前编辑'), findsNothing);
        expect(repo.hasUnsavedChanges, isFalse);
        expect(appCloseGuards.hasPendingChanges, isFalse);
        await appCloseGuards.prepareToClose();
        expect(store.notebookCommits, 0);
        final surface = find
            .ancestor(of: warning, matching: find.byType(NoteGlassSurface))
            .first;
        if (narrow) {
          final more = find.byTooltip('更多工具');
          await tester.ensureVisible(more);
          await tester.pumpAndSettle();
          await tester.tap(more.hitTestable());
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byTooltip('返回笔记库'));
          await tester.pumpAndSettle();
        }
        final panelBounds = tester.getRect(surface);
        final toolbarBounds = tester.getRect(
          find.byKey(const ValueKey('floating-toolbar')),
        );
        expect(panelBounds.overlaps(toolbarBounds.inflate(7.9)), isFalse);
        expect(panelBounds.left, greaterThanOrEqualTo(0));
        expect(panelBounds.right, lessThanOrEqualTo(size.width));
        expect(panelBounds.top, greaterThanOrEqualTo(padding.top));
        expect(
          panelBounds.bottom,
          lessThanOrEqualTo(size.height - padding.bottom),
        );
        final label = narrow ? 'narrow-dark-large' : 'wide-light';
        await _capture(tester, boundary, 'reading-error-$label');

        if (narrow) {
          final back = find.byTooltip('返回笔记库').hitTestable();
          expect(back, findsOneWidget);
          await tester.tap(back);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 64));
        expect(
          find.byType(EditorScreen),
          findsOneWidget,
          reason: 'Normal route transition',
        );
        await _capture(tester, boundary, 'reading-error-return-$label-mid');
        await tester.pumpAndSettle();
        expect(find.byType(EditorScreen), findsNothing);
        expect(find.text('长笔记').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(store.notebookCommits, 0);
        if (!narrow) {
          await tester.tap(find.text('长笔记'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 550));
          await tester.pumpAndSettle();
          expect(retry.hitTestable(), findsOneWidget);
          store.failure = null;
          await tester.tap(retry);
          for (var i = 0; i < 200 && repo.notebook('long') == null; i++) {
            await tester.pump(const Duration(milliseconds: 1));
          }
          final loaded = repo.notebook('long');
          expect(loaded?.pages.length, 40);
          expect(loaded?.pages[19].objects.single.id, 'original-19');
          expect(retry.hitTestable(), findsNothing);
          await tester.pumpAndSettle();
          expect(warning, findsNothing);
          expect(store.notebookCommits, 0);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }

  testWidgets(
    '64 early edits trigger original autosave checkpoint and the 65th edit drains afterward',
    (tester) async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      final opening = await repo.openNotebookPage('long');
      store.gate = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
          ),
        ),
      );
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      for (var i = 0; i < 64; i++) {
        editor.addObject(
          NoteObject(id: 'checkpoint-$i', type: ObjectType.text, text: '$i'),
        );
      }
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(
        store.blocked,
        isTrue,
        reason: '64th operation requests completion without waiting for the background timer',
      );
      expect(store.notebookCommits, 0);
      editor.addObject(
        NoteObject(id: 'checkpoint-64', type: ObjectType.text, text: '65th'),
      );
      store.gate!.complete();
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(store.notebookCommits, 1);
      expect(repo.notebook('long')!.pages[20].objects, hasLength(65));
      await appCloseGuards.prepareToClose();
      expect(store.notebookCommits, 2);
      expect(repo.notebook('long')!.pages[20].objects, hasLength(66));
      expect(
        repo.notebook('long')!.pages.map((p) => p.id),
        editor.notebook.pages.map((p) => p.id),
      );
      expect(repo.notebook('long')!.pages[39].objects.single.id, 'original-39');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  test(
    'linked page views are temporarily protected while new ink stays writable',
    () async {
      final store = _DelayedPages();
      final writer = await LibraryRepository.open(store: store);
      await writer.saveNotebook(
        Notebook(
          id: 'linked',
          title: '跨页',
          pages: [
            for (var i = 0; i < 2; i++)
              NotePage(
                id: 'linked-$i',
                objects: [
                  NoteObject(
                    id: 'view-$i',
                    crossPageId: 'shared',
                    type: ObjectType.ink,
                    points: [InkPoint(20, 30), InkPoint(40, 50)],
                  ),
                ],
              ),
          ],
        ),
      );
      await writer.close();
      final repo = await LibraryRepository.openCatalog(store: store);
      final opening = await repo.openNotebookPage('linked');
      expect(opening.complete, isFalse);
      expect(opening.notebook.pages, hasLength(1));
      expect(repo.notebook('linked'), isNull);
      final original = opening.notebook.pages.single.objects.single;
      final editor = EditorController(
        opening.notebook,
        notebookComplete: false,
      );
      expect(editor.page.objects.single.locked, isTrue);
      editor.selectAll();
      editor.setSelectionLocked(false);
      editor.deleteSelection(includeLocked: true);
      editor.erase([const Offset(20, 30)], radius: 30, wholeStroke: true);
      expect(editor.page.objects.single.id, original.id);
      editor.addInk([
        InkPoint(100, 100),
        InkPoint(120, 120),
      ], const BrushPreset());
      expect(
        editor.recoverableNotebook.pages.single.objects.first,
        same(original),
      );
      final neighbour = (await repo.readOpeningPage(
        opening,
        'linked-1',
        shouldContinue: () => true,
      ))!;
      final full = await repo.finishNotebookOpening(opening, {
        'linked-0': opening.notebook.pages.single,
        'linked-1': neighbour,
      });
      editor.completeOpening(full);
      expect(editor.page.objects.first, same(original));
      expect(editor.page.objects.first.locked, isFalse);
      expect(editor.page.objects.last.type, ObjectType.ink);
      editor.undo();
      expect(editor.page.objects.single, same(original));
      editor.redo();
      await repo.saveNotebook(editor.notebook);
      expect(
        repo.notebook('linked')!.pages.first.objects.first.locked,
        isFalse,
      );
      expect(
        repo.notebook('linked')!.pages[1].objects.single.crossPageId,
        'shared',
      );
      editor.dispose();
      await repo.close();
    },
  );

  testWidgets(
    'failed backfill retains edits and exports an explicitly separate recovery page',
    (tester) async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      final opening = await repo.openNotebookPage('long');
      store.failure = 'page/long/p19';
      final originalShare = SharePlatform.instance;
      final share = _ShareCapture();
      SharePlatform.instance = share;
      addTearDown(() => SharePlatform.instance = originalShare);
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: opening.notebook,
            opening: opening,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      editor.addObject(
        NoteObject(id: 'rescue-edit', type: ObjectType.text, text: '保留编辑'),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('其余页面读取失败'), findsOneWidget);
      expect(repo.notebook('long'), isNull);
      expect(editor.page.objects.last.id, 'rescue-edit');
      expect(appCloseGuards.hasPendingChanges, isTrue);
      expect(find.textContaining('当前修改尚未保存'), findsOneWidget);
      expect(find.text('重试读取'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(editor.page.objects.last.id, 'rescue-edit');
      await tester.tap(find.text('导出当前编辑').hitTestable());
      await tester.pumpAndSettle();
      expect(share.calls, isEmpty);
      await tester.tap(find.text('分享'));
      for (var i = 0; i < 100 && share.calls.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(share.calls, hasLength(1));
      final bytes = await tester.runAsync(
        () => share.calls.single.files!.single.readAsBytes(),
      );
      final rescued = repo.archiveCodec
          .decode(bytes!)
          .snapshot
          .notebooks
          .single;
      expect(rescued.id, isNot('long'));
      expect(rescued.title, contains('当前页编辑恢复副本'));
      expect(rescued.pages.single.objects.last.id, 'rescue-edit');
      expect(repo.notebook('long'), isNull);
      final persisted = NotePage.fromJson(
        decodeJsonMap(store.records['page/long/p20']!),
      );
      expect(persisted.objects.single.id, 'original-20');
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      var closeDone = false;
      final closing = repo.close().then((_) => closeDone = true);
      for (var i = 0; i < 100 && !closeDone; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(closeDone, isTrue);
      await closing;
    },
  );

  test(
    'opening reads only the remembered page and never caches a partial book',
    () async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      final opening = await repo.openNotebookPage('long');
      expect(opening.initialPageId, 'p20');
      expect(opening.notebook.pages.map((p) => p.id), ['p20']);
      expect(store.pageReads, ['page/long/p20']);
      expect(repo.notebook('long'), isNull);
      final bytes = await repo.exportNative('long');
      expect(repo.inspectArchive(bytes).pageCount, 40);
      expect(repo.archiveCodec.decode(bytes).snapshot.settings, isEmpty);
      await repo.close();
    },
  );

  test(
    'completion preserves edits, undo, redo, page identity and untouched pages',
    () async {
      final store = _DelayedPages();
      final repo = await _cold(store);
      final opening = await repo.openNotebookPage('long');
      final editor = EditorController(
        opening.notebook,
        notebookComplete: false,
        automaticBlankPages: 2,
      );
      editor.addInk([InkPoint(20, 30), InkPoint(40, 50)], const BrushPreset());
      editor.addObject(
        NoteObject(id: 'second-edit', type: ObjectType.text, text: 'redo'),
      );
      editor.undo();
      final pages = {for (final p in opening.notebook.pages) p.id: p};
      for (final id in opening.entry.pageIds) {
        pages.putIfAbsent(id, () => NotePage(id: id));
        if (id != opening.initialPageId) {
          pages[id] = (await repo.readOpeningPage(
            opening,
            id,
            shouldContinue: () => true,
          ))!;
        }
      }
      final baseline = await repo.finishNotebookOpening(opening, pages);
      final earlyPage = editor.page;
      editor.completeOpening(baseline);
      expect(editor.page, same(earlyPage)); // No cross-page locks to restore.
      expect(editor.spatialIndex.length, editor.page.objects.length);
      for (final object in editor.page.objects) {
        expect(editor.spatialIndex.containsId(object.id), isTrue);
      }
      expect(editor.page.id, 'p20');
      expect(editor.pageIndex, 20);
      expect(editor.page.objects, hasLength(2));
      expect(editor.notebook.pages, hasLength(42));
      editor.redo();
      expect(editor.page.objects.last.id, 'second-edit');
      editor.undo();
      editor.undo();
      expect(editor.page.objects.single.id, 'original-20');
      expect(editor.notebook.pages[39].objects.single.id, 'original-39');
      editor.redo();
      await repo.saveNotebook(
        editor.notebook,
        expectedRestoreEpoch: opening.restoreEpoch,
      );
      await repo.close();
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook('long')!.pages, hasLength(42));
      expect(
        reopened.notebook('long')!.pages[20].objects.last.type,
        ObjectType.ink,
      );
      expect(
        reopened.notebook('long')!.pages[39].objects.single.id,
        'original-39',
      );
      editor.dispose();
      await reopened.close();
    },
  );

  for (final narrow in [false, true]) {
    testWidgets(
      'long-book library entry is writable before blocked remaining reads; close waits and saves whole book narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = narrow
            ? const Size(390, 844)
            : const Size(1100, 850);
        tester.view.padding = FakeViewPadding(
          top: narrow ? 44 : 0,
          bottom: narrow ? 34 : 0,
        );
        tester.view.viewPadding = FakeViewPadding(
          top: narrow ? 44 : 0,
          bottom: narrow ? 34 : 0,
        );
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.5 : 1;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = _DelayedPages();
        final repo = await _cold(store, linked: narrow);
        if (narrow) {
          await repo.saveSettings({...repo.settings, 'theme': 'dark'});
        }
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final renderKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: renderKey,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        final dynamic library = tester.state(find.byType(LibraryScreen));
        final closed = library.open(_longNote()) as Future<void>;
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(EditorScreen), findsOneWidget);
        final dynamic screen = tester.state(find.byType(EditorScreen));
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        expect(canvas.editor.page.id, 'p20');
        expect(canvas.editor.notebookComplete, isFalse);
        if (narrow) expect(canvas.editor.page.objects[1].locked, isTrue);
        expect(store.pageReads.where((k) => k != 'page/long/p0'), [
          'page/long/p20',
        ]);
        store.gate = Completer<void>();
        final pen = await tester.startGesture(
          narrow ? const Offset(145, 300) : const Offset(420, 360),
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveBy(const Offset(50, 20));
        await tester.pump(const Duration(seconds: 1));
        expect(
          store.blocked,
          isFalse,
          reason: 'a held first stroke preempts backfill',
        );
        await pen.up();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 100));
        expect(canvas.editor.page.objects.last.type, ObjectType.ink);
        expect(store.blocked, isTrue);
        expect(repo.notebook('long'), isNull);
        expect(appCloseGuards.hasPendingChanges, isTrue);
        await _capture(
          tester,
          renderKey,
          narrow
              ? 'first-page-writable-narrow-dark-large'
              : 'first-page-writable-wide-light',
        );
        final leaving = screen.leave() as Future<void>;
        await tester.pump();
        expect(find.byType(EditorScreen), findsOneWidget);
        expect(store.records['page/long/p39'], isNotNull);
        store.gate!.complete();
        for (var i = 0; i < 70; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        await leaving;
        await closed;
        expect(find.byType(EditorScreen), findsNothing);
        final saved = repo.notebook('long')!;
        expect(saved.pages, hasLength(42));
        expect(saved.pages[20].objects.last.type, ObjectType.ink);
        expect(saved.pages[39].objects.single.id, 'original-39');
        if (narrow) {
          expect(saved.pages[20].objects[1].locked, isFalse);
          expect(saved.pages[19].objects[1].crossPageId, 'initial-shared');
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
        final reopened = await LibraryRepository.open(store: store);
        expect(
          reopened.notebook('long')!.pages[20].objects.last.type,
          ObjectType.ink,
        );
        expect(
          reopened.notebook('long')!.pages[39].objects.single.id,
          'original-39',
        );
        await reopened.close();
      },
    );
  }
}

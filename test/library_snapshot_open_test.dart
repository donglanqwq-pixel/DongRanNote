import 'support/editor_navigation.dart';
import 'support/library_actions.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

class _OpeningStore extends MemoryKeyValueStore {
  Completer<void>? nextCommit;

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    final gate = nextCommit;
    nextCommit = null;
    await gate?.future;
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  final captureKey = GlobalKey();
  Future<void> capture(
    WidgetTester tester,
    String name, {
    bool expectInk = false,
  }) async {
    await tester.runAsync(() async {
      final frame =
          await (captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final rgba = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (expectInk) {
        final pixels = rgba!.buffer.asUint8List();
        var blueInkPixels = 0;
        for (var i = 0; i < pixels.length; i += 4) {
          final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
          if (r < 90 && b > r + 40 && b > g + 20) blueInkPixels++;
        }
        expect(
          blueInkPixels,
          greaterThan(30),
          reason: 'restored blue ink is visible',
        );
      }
      final bytes = img.encodeJpg(
        img.Image.fromBytes(
          width: frame.width,
          height: frame.height,
          bytes: rgba!.buffer,
          numChannels: 4,
        ),
        quality: 72,
      );
      final file = File('artifacts/reports/verification/snapshot-ipad-20261116/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      frame.dispose();
    });
  }

  // Repository operations can cooperatively yield on a zero-delay timer.
  // Advance the widget clock while awaiting them instead of stalling setup
  // before the first frame (or moving a fake-zone store into runAsync).
  Future<void> driveStorage(WidgetTester tester, Future<void> operation) async {
    var done = false;
    operation.then<void>(
      (_) => done = true,
      onError: (Object _) {
        done = true;
      },
    );
    for (var i = 0; !done && i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(done, isTrue, reason: 'fixture storage did not settle');
    await operation;
  }

  Future<LibraryRepository> mount(
    WidgetTester tester,
    _OpeningStore raw,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy.standard,
    );
    final repo = await LibraryRepository.open(store: store);
    await driveStorage(
      tester,
      repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '快照笔记',
          pages: [
            NotePage(
              id: 'old',
              label: '快照正文',
              objects: [
                NoteObject(
                  id: 'saved-ink',
                  type: ObjectType.ink,
                  position: const Offset(70, 250),
                  color: 0xff326ea5,
                  strokeWidth: 4,
                  points: const [
                    InkPoint(0, 35, time: 0),
                    InkPoint(35, 5, time: 40),
                    InkPoint(70, 35, time: 80),
                    InkPoint(105, 5, time: 120),
                    InkPoint(140, 35, time: 160),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await driveStorage(
      tester,
      repo.saveNotebook(
        repo
            .notebook('n')!
            .copyWith(
              pages: [NotePage(id: 'current', label: '当前正文')],
            ),
      ),
    );
    await tester.runAsync(() async {
      await (FontLoader('NotoSansSC')
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> leave(WidgetTester tester) async {
    await tapReturnToLibrary(tester);
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsNothing);
  }

  testWidgets('snapshot restored through library opens and reopens its pages', (
    tester,
  ) async {
    final raw = _OpeningStore();
    final repo = await mount(tester, raw);
    try {
      await tester.tap(find.text('快照笔记'));
      await tester.pumpAndSettle();
      await leave(tester);
      final snapshot = (await repo.noteSnapshots('n')).single;
      await openLibraryCardMenu(
        tester,
        find.byKey(const ValueKey('note-card-n')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('快照'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('note-snapshot-${snapshot.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('快照操作').hitTestable().first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复至此'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭快照'));
      await tester.pumpAndSettle();
      await repo.flush();
      expect(repo.notebook('n')!.pages.single.label, '快照正文');
      await capture(tester, 'restored-library');
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('快照笔记'));
        await tester.pumpAndSettle();
        final editor = tester.state(find.byType(EditorScreen)) as dynamic;
        expect(editor.editor.notebook.pages.first.label, '快照正文');
        await leave(tester);
      }
      expect(find.textContaining('返回后可打开'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    }
  });

  testWidgets(
    'selected snapshot page replaces the original and opens in the real editor',
    (tester) async {
      final repo = await mount(tester, _OpeningStore());
      try {
        final snapshot = (await repo.noteSnapshots('n')).single;
        final later = NotePage(
          id: 'later',
          label: '保留的后页',
          objects: [
            NoteObject(
              id: 'later-text',
              type: ObjectType.text,
              position: const Offset(80, 120),
              text: '后页内容保持不变',
              width: 300,
              height: 60,
            ),
          ],
        );
        final tail = [
          NotePage(id: 'tail-one', automaticBlank: true),
          NotePage(id: 'tail-two', automaticBlank: true),
        ];
        await driveStorage(
          tester,
          repo.saveNotebook(
            repo
                .notebook('n')!
                .copyWith(
                  pages: [
                    NotePage(id: 'old', label: '已擦掉笔迹的第一页'),
                    later,
                    ...tail,
                  ],
                ),
          ),
        );
        await tester.pumpAndSettle();
        const pageIds = ['old', 'later', 'tail-one', 'tail-two'];
        final expectedLater = repo.notebook('n')!.pages[1].toJson();
        expect(repo.notebook('n')!.pages.first.objects, isEmpty);

        await openLibraryCardMenu(
          tester,
          find.byKey(const ValueKey('note-card-n')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('快照'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('note-snapshot-${snapshot.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('snapshot-select-pages')));
        await tester.pumpAndSettle();
        final firstPage = find.byKey(const ValueKey('snapshot-page-old'));
        expect(firstPage.hitTestable(), findsOneWidget);
        await tester.tap(firstPage);
        await tester.pumpAndSettle();
        expect(find.text('已选 1 页'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('snapshot-recover-pages')));
        await tester.pumpAndSettle();
        expect(find.text('已取回所选页面'), findsOneWidget);
        await capture(tester, 'selected-snapshot-page-recovered-before-return');
        // System back exits without the selection-mode 完成 action.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('snapshot-select-pages')),
          findsNothing,
        );
        expect(find.byType(LibraryScreen), findsOneWidget);
        expect(repo.notebook('n')!.pages.map((page) => page.id), pageIds);

        for (var opening = 0; opening < 2; opening++) {
          await tester.tap(find.text('快照笔记'));
          await tester.pumpAndSettle();
          expect(find.byType(EditorScreen), findsOneWidget);
          final editor = tester.state(find.byType(EditorScreen)) as dynamic;
          final Notebook notebook = editor.editor.notebook as Notebook;
          expect(notebook.pages.map((page) => page.id), pageIds);
          expect(notebook.pages, hasLength(4));
          final restored = notebook.pages.first;
          expect(restored.id, 'old');
          expect(restored.label, '快照正文');
          expect(restored.objects, hasLength(1));
          expect(restored.objects.single.type, ObjectType.ink);
          expect(restored.objects.single.color, 0xff326ea5);
          expect(restored.objects.single.position, const Offset(70, 250));
          expect(
            restored.objects.single.points.map((point) => [point.x, point.y]),
            [
              [0, 35],
              [35, 5],
              [70, 35],
              [105, 5],
              [140, 35],
            ],
          );
          expect(notebook.pages[1].toJson(), expectedLater);
          for (var index = 0; index < tail.length; index++) {
            expect(notebook.pages[index + 2].toJson(), tail[index].toJson());
          }
          await capture(
            tester,
            'selected-snapshot-page-editor-opening-$opening',
            expectInk: true,
          );
          await leave(tester);
          await driveStorage(tester, repo.flushOrThrow());
          expect(repo.notebook('n')!.pages.map((page) => page.id), pageIds);
          expect(repo.notebook('n')!.pages[1].toJson(), expectedLater);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      }
    },
  );

  testWidgets('recent timestamp write cannot prevent opening a restored note', (
    tester,
  ) async {
    final raw = _OpeningStore();
    final repo = await mount(tester, raw);
    final snapshot = (await repo.noteSnapshots('n')).single;
    await driveStorage(tester, repo.restoreNoteSnapshot('n', snapshot.id));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    raw.nextCommit = gate;
    try {
      await tester.tap(find.text('快照笔记'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(EditorScreen), findsOneWidget);
      final editor = tester.state(find.byType(EditorScreen)) as dynamic;
      expect(editor.editor.notebook.pages.first.label, '快照正文');
      expect(find.textContaining('返回后可打开'), findsNothing);
      await capture(tester, 'opened-while-recent-write-waits', expectInk: true);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    }
  });

  testWidgets('quick open never paints a loading overlay through entry', (
    tester,
  ) async {
    final repo = await mount(tester, _OpeningStore());
    final spinner = find.text('正在打开笔记', skipOffstage: false);
    try {
      await tester.tap(find.text('快照笔记'));
      for (var frame = 0; frame < 25; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(spinner, findsNothing);
        if (frame == 0 || frame == 5) {
          await capture(tester, 'quick-open-frame-$frame');
        }
      }
      expect(find.byType(EditorScreen), findsOneWidget);
      await leave(tester);
      expect(spinner, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    }
  });

  testWidgets(
    'Escape unwinds editor panels before saving and closing the note',
    (tester) async {
      final repo = await mount(tester, _OpeningStore());
      final editor = find.byType(EditorScreen);
      Future<void> pressEscape() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }

      try {
        await tester.tap(find.text('快照笔记'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('笔记与页面'));
        await tester.pumpAndSettle();
        final workspace = find.byKey(const ValueKey('editor-utility-panel'));
        expect(workspace.hitTestable(), findsOneWidget);
        await pressEscape();
        expect(workspace.hitTestable(), findsNothing);
        expect(editor, findsOneWidget);
        final toolbarBack = find.descendant(
          of: find.byType(FloatingToolbar),
          matching: find.byTooltip('返回笔记库'),
        );
        expect(toolbarBack.hitTestable(), findsOneWidget);
        await pressEscape();
        expect(toolbarBack.hitTestable(), findsNothing);
        expect(
          find.byKey(const ValueKey('tablet-entry-back')).hitTestable(),
          findsOneWidget,
        );
        expect(editor, findsOneWidget);

        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        canvas.editor.addObject(
          NoteObject(
            id: 'saved-by-escape',
            type: ObjectType.text,
            position: const Offset(40, 60),
            text: '退出保存',
            width: 150,
            height: 40,
          ),
        );
        canvas.editor.clearSelection();
        await tester.pump();
        await pressEscape();
        expect(editor, findsNothing);
        final note = await repo.loadNotebook('n');
        expect(note.pages.first.objects.single.id, 'saved-by-escape');

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.text('设置与备份'), findsOneWidget);
        await pressEscape();
        expect(find.text('设置与备份'), findsNothing);
        expect(find.text('快照笔记'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );

  testWidgets(
    'opening just after the loader appears has a multi-frame handoff',
    (tester) async {
      final raw = _OpeningStore();
      final repo = await mount(tester, raw);
      final snapshot = (await repo.noteSnapshots('n')).single;
      final gate = Completer<void>();
      raw.nextCommit = gate;
      final restore = repo.restoreNoteSnapshot('n', snapshot.id);
      final indicator = find.byKey(const ValueKey('library-opening-overlay'));
      final opacity = find.descendant(
        of: indicator,
        matching: find.byType(Opacity),
      );
      double alpha() => tester.widget<Opacity>(opacity.first).opacity;
      try {
        await tester.pump();
        await tester.tap(find.text('快照笔记'));
        await tester.pump(const Duration(milliseconds: 179));
        expect(opacity, findsNothing);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(const Duration(milliseconds: 16));
        final firstPaint = alpha();
        expect(firstPaint, inExclusiveRange(0, 1));
        await capture(tester, 'threshold-open-loader');

        gate.complete();
        await tester.pump();
        final editor = find.byType(EditorScreen);
        for (var i = 0; i < 15 && editor.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(editor, findsOneWidget);
        final route = ModalRoute.of(tester.element(editor))!.animation!;
        expect(route.isAnimating, isTrue);
        final handoff = alpha();
        expect(handoff, inInclusiveRange(firstPaint - .02, .45));
        await tester.pump(const Duration(milliseconds: 16));
        expect(route.value, greaterThan(0));
        expect(alpha(), inExclusiveRange(0, handoff));
        await capture(tester, 'threshold-open-overlap-16ms');
        await tester.pump(const Duration(milliseconds: 32));
        expect(alpha(), inExclusiveRange(0, handoff));
        await capture(tester, 'threshold-open-overlap-48ms');
        await tester.pumpAndSettle();
        expect(opacity, findsNothing);
        await restore;
        await leave(tester);
        expect(tester.takeException(), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );

  testWidgets('failed recent timestamp does not prevent opening or reopening', (
    tester,
  ) async {
    final backing = _OpeningStore();
    final reopened = await mount(tester, backing);
    try {
      backing.failNextCommit = true;
      await tester.tap(find.text('快照笔记'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(find.textContaining('操作未完成：'), findsOneWidget);
      await leave(tester);
      await tester.tap(find.text('快照笔记'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(reopened.notebook('n')!.pages.first.label, '当前正文');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await reopened.close();
    }
  });

  testWidgets(
    'opening during restore waits for restored content without a false open notice',
    (tester) async {
      final raw = _OpeningStore();
      final repo = await mount(tester, raw);
      final snapshot = (await repo.noteSnapshots('n')).single;
      final gate = Completer<void>();
      raw.nextCommit = gate;
      final restore = repo.restoreNoteSnapshot('n', snapshot.id);
      try {
        await tester.pump();
        final library = tester.state(find.byType(LibraryScreen)) as dynamic;
        final opening = library.open(repo.notebook('n'));
        await tester.pump();
        await library.open(repo.notebook('n'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(EditorScreen), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 170));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.textContaining('返回后可打开'), findsNothing);
        await capture(tester, 'waiting-for-restore');
        final indicator = find.byKey(
          const ValueKey('library-opening-overlay'),
          skipOffstage: false,
        );
        double? alpha() {
          final findOpacity = find.descendant(
            of: indicator,
            matching: find.byType(Opacity, skipOffstage: false),
            skipOffstage: false,
          );
          return findOpacity.evaluate().isEmpty
              ? null
              : tester.widget<Opacity>(findOpacity.first).opacity;
        }

        expect(alpha(), greaterThan(.99));
        gate.complete();
        for (
          var frame = 0;
          frame < 15 && find.byType(EditorScreen).evaluate().isEmpty;
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 4));
        }
        final editorView = find.byType(EditorScreen);
        expect(editorView, findsOneWidget);
        final animation = ModalRoute.of(tester.element(editorView))!.animation!;
        expect(animation.isAnimating, isTrue);
        expect(
          alpha(),
          greaterThan(.95),
          reason: 'handoff must not blank the loader',
        );
        await capture(tester, 'slow-open-handoff');
        await tester.pump(const Duration(milliseconds: 48));
        expect(animation.value, greaterThan(0));
        expect(
          alpha(),
          inExclusiveRange(0, 1),
          reason: 'loader fades during route entry',
        );
        await capture(tester, 'slow-open-overlap-48ms');
        await tester.pumpAndSettle();
        expect(find.text('正在打开笔记', skipOffstage: false), findsNothing);
        await restore;
        final editor = tester.state(find.byType(EditorScreen)) as dynamic;
        expect(editor.editor.notebook.pages.first.label, '快照正文');
        // A stale epoch here would reject the first edit after restoration.
        editor.editor.addObject(
          NoteObject(
            id: 'after-restore',
            type: ObjectType.text,
            text: '恢复后可编辑',
            position: const Offset(20, 20),
            width: 180,
            height: 40,
          ),
        );
        await tester.pumpAndSettle();
        await leave(tester);
        await repo.flushOrThrow();
        expect(repo.notebook('n')!.pages.first.objects.last.text, '恢复后可编辑');
        await opening;
        expect(tester.takeException(), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      }
    },
  );

  testWidgets(
    'restored note opens on a narrow dark large-text safe-area view',
    (tester) async {
      final raw = _OpeningStore();
      final repo = await mount(tester, raw);
      try {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await repo.saveSettings({...repo.settings, 'theme': 'dark'});
        final snapshot = (await repo.noteSnapshots('n')).single;
        await driveStorage(tester, repo.restoreNoteSnapshot('n', snapshot.id));
        await tester.pumpAndSettle();
        await capture(tester, 'restored-library-dark-narrow');
        await tester.tap(find.text('快照笔记'));
        await tester.pumpAndSettle();
        expect(find.byType(EditorScreen), findsOneWidget);
        await capture(tester, 'restored-editor-dark-narrow', expectInk: true);
        expect(tester.takeException(), isNull);
        await leave(tester);
        expect(find.textContaining('返回后可打开'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      }
    },
  );
}

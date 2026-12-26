import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

const _backKey = ValueKey('tablet-entry-back');
const _title = '返回按钮验收';

Future<void> _closeRepository(
  WidgetTester tester,
  LibraryRepository repo,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  var closed = false;
  final closing = repo.close().whenComplete(() => closed = true);
  // Editor disposal may start an autosave that crosses worker-isolate I/O
  // and repository idle yields. Drain real work and virtual timers together.
  for (var i = 0; i < 200 && !closed; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(
    closed,
    isTrue,
    reason: 'repository cleanup drains fake and real async',
  );
  await closing;
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  if (Platform.environment['TABLET_BACK_CAPTURE'] != '1') return;
  await tester.runAsync(() async {
    final image =
        await (boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('artifacts/reports/tablet-entry-back/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<LibraryRepository> _open(
  WidgetTester tester, {
  required TargetPlatform platform,
  Size size = const Size(1024, 768),
  bool dark = false,
  double scale = 1,
  bool leftHanded = false,
  String dock = 'top',
  GlobalKey? boundary,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = const FakeViewPadding(top: 24, left: 12, bottom: 20);
  tester.view.viewPadding = const FakeViewPadding(
    top: 24,
    left: 12,
    bottom: 20,
  );
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
  await tester.runAsync(() async {
    for (final font in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(font.key)..addFont(loadFontFixture(font.value))).load();
    }
  });
  final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  await repo.saveSettings({
    'theme': dark ? 'dark' : 'light',
    'leftHanded': leftHanded,
    'toolbarDock': dock,
  });
  await repo.createNotebook(_title);
  addTearDown(() => _closeRepository(tester, repo));
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: NotesApp(repository: repo),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(_title));
  await tester.pumpAndSettle();
  expect(find.byType(EditorScreen), findsOneWidget);
  return repo;
}

void main() {
  testWidgets(
    'entry deadline is 15 seconds and removes hit testing immediately',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.reset();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('15 秒');
      final start = tester.binding.clock.now();
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final back = find.byKey(_backKey);
      final elapsed = tester.binding.clock.now().difference(start);
      await tester.pump(const Duration(milliseconds: 14999) - elapsed);
      expect(back.hitTestable(), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(back.hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(back, findsNothing);
      await _closeRepository(tester, repo);
      expect(tester.takeException(), isNull);
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final dark in [false, true]) {
      for (final narrow in [false, true]) {
        testWidgets(
          'tablet entry back ${platform.name} dark=$dark narrow=$narrow',
          (tester) async {
            final boundary = GlobalKey();
            final repo = await _open(
              tester,
              platform: platform,
              size: narrow ? const Size(600, 900) : const Size(1024, 768),
              dark: dark,
              scale: narrow ? 2 : 1,
              leftHanded: narrow,
              dock: narrow ? 'left' : 'top',
              boundary: boundary,
            );
            final semantics = tester.ensureSemantics();
            try {
              final back = find.byKey(_backKey);
              expect(back.hitTestable(), findsOneWidget);
              expect(find.byTooltip('返回笔记库').hitTestable(), findsOneWidget);
              final rect = tester.getRect(back);
              expect(rect.left, greaterThanOrEqualTo(24));
              expect(rect.top, greaterThanOrEqualTo(36));
              expect(rect.size.shortestSide, greaterThanOrEqualTo(44));
              final toolbar = tester.widget<FloatingToolbar>(
                find.byType(FloatingToolbar),
              );
              final toolbarBox =
                  toolbar.geometry!.surfaceKey.currentContext!
                          .findRenderObject()!
                      as RenderBox;
              final toolbarRect =
                  toolbarBox.localToGlobal(Offset.zero) & toolbarBox.size;
              expect(rect.overlaps(toolbarRect), isFalse);
              final name =
                  '${platform.name}-${dark ? 'dark' : 'light'}-'
                  '${narrow ? 'narrow-large-left' : 'wide'}';
              await _capture(tester, boundary, '$name-visible');
              final editor = tester
                  .widget<NoteCanvas>(find.byType(NoteCanvas))
                  .editor;
              editor.addObject(
                NoteObject(
                  id: 'selected-object',
                  type: ObjectType.shape,
                  position: const Offset(80, 180),
                  width: 100,
                  height: 60,
                ),
              );
              editor.selectIds(['selected-object']);
              await tester.pumpAndSettle();
              expect(back.hitTestable(), findsOneWidget);
              await _capture(tester, boundary, '$name-selection');
              editor.clearSelection();
              await tester.pumpAndSettle();

              await tester.pump(const Duration(seconds: 10));
              // A preference-driven rebuild must not restart the entry deadline.
              await repo.saveSettings({'leftHanded': !narrow});
              await tester.pumpAndSettle();
              expect(back.hitTestable(), findsOneWidget);
              await tester.pump(const Duration(seconds: 6));
              await tester.pumpAndSettle();
              expect(back.hitTestable(), findsNothing);
              expect(find.bySemanticsLabel('返回笔记库'), findsNothing);
              await _capture(tester, boundary, '$name-hidden');
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }
  }

  for (final scenario in [
    (TargetPlatform.android, const Size(390, 844)),
    (TargetPlatform.iOS, const Size(390, 844)),
    (TargetPlatform.windows, const Size(1024, 768)),
  ]) {
    testWidgets('no tablet back on ${scenario.$1.name} ${scenario.$2}', (
      tester,
    ) async {
      await _open(tester, platform: scenario.$1, size: scenario.$2);
      expect(find.byKey(_backKey), findsNothing);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.byKey(_backKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'tablet return saves edits, reentry restarts once, no duplicate',
    (tester) async {
      final repo = await _open(tester, platform: TargetPlatform.android);
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final id = canvas.editor.notebook.id;
      canvas.editor.addObject(
        NoteObject(id: 'entry-back-edit', type: ObjectType.text, text: '保存返回'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_backKey));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsNothing);
      expect(repo.notebook(id)!.pages.first.objects.single.text, '保存返回');
      await tester.tap(find.text(_title));
      await tester.pumpAndSettle();
      expect(find.byKey(_backKey).hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      expect(find.byKey(_backKey).hitTestable(), findsNothing);
      expect(find.byTooltip('返回笔记库').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('split tablet return keeps the existing save-both exit path', (
    tester,
  ) async {
    final repo = await _open(tester, platform: TargetPlatform.android);
    await repo.createNotebook('分屏返回');
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('更多工具'));
    await tap(find.byTooltip('笔记与页面'));
    await tap(find.text('分屏打开'));
    await tap(find.text('分屏返回').last);
    expect(find.byType(NoteCanvas), findsNWidgets(2));
    final ids = <String>[];
    for (final canvas in tester.widgetList<NoteCanvas>(
      find.byType(NoteCanvas),
    )) {
      ids.add(canvas.editor.notebook.id);
      canvas.editor.addObject(
        NoteObject(
          id: 'split-edit-${canvas.editor.notebook.id}',
          type: ObjectType.text,
          text: canvas.editor.notebook.title,
        ),
      );
    }
    await tap(find.byTooltip('关闭笔记与页面'));
    final toolbarBack = find.byTooltip('返回笔记库');
    await tester.ensureVisible(toolbarBack);
    await tester.pumpAndSettle();
    expect(find.byKey(_backKey).hitTestable(), findsNothing);
    expect(toolbarBack.hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '返回笔记库',
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tap(find.byTooltip('更多工具'));
    expect(find.byKey(_backKey).hitTestable(), findsOneWidget);
    await tap(find.byKey(_backKey));
    expect(find.byType(EditorScreen), findsNothing);
    for (final id in ids) {
      expect(repo.notebook(id)!.pages.first.objects, hasLength(1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('tablet search positioning retains the entry return control', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 900);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.reset();
    });
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final created = await repo.createNotebook('搜索返回');
    final note = created.copyWith(
      pages: [
        created.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'searchable-text',
              type: ObjectType.text,
              position: const Offset(80, 180),
              text: '检索文本',
            ),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: note,
            initialSearchQuery: '检索',
            initialSearchHit: NoteSearchHit(
              noteId: note.id,
              noteTitle: note.title,
              pageId: note.pages.first.id,
              pageIndex: 0,
              source: NoteSearchSource.text,
              objectId: 'searchable-text',
              text: '检索文本',
              start: 0,
              end: 2,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭搜索定位'), findsOneWidget);
    expect(find.byKey(_backKey).hitTestable(), findsOneWidget);
    await _capture(tester, boundary, 'ios-search-position');
    await _closeRepository(tester, repo);
    expect(tester.takeException(), isNull);
  });
}

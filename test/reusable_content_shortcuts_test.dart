import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  registerReusableShortcutTests();
}

void registerReusableShortcutTests({
  String evidenceRoot = 'artifacts/reports/verification/reusable-shortcuts',
  bool nativeDesktop = false,
  bool nativeMobile = false,
}) {
  setUpAll(() async {
    if (nativeDesktop || nativeMobile) return;
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  for (final variant in [
    (const Size(1180, 900), false, 1.0),
    (const Size(1180, 900), true, 1.6),
    (const Size(390, 844), false, 1.6),
    (const Size(390, 844), true, 1.6),
  ]) {
    if (nativeDesktop && (variant.$1.width != 1180 || variant.$2)) continue;
    if (nativeMobile && variant.$1.width != 390) continue;
    final size = variant.$1;
    final tag = '${size.width.toInt()}-${variant.$2 ? 'dark' : 'light'}';
    testWidgets('template shortcut and unified material insert $tag', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(
        top: 24,
        bottom: 20,
        left: 8,
        right: 8,
      );
      tester.platformDispatcher.textScaleFactorTestValue = variant.$3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': variant.$2 ? 'dark' : 'light'});
      final note = Notebook(
        id: 'lesson',
        title: '线性代数',
        pages: [
          NotePage(
            id: 'first',
            label: '定义',
            objects: [
              NoteObject(
                id: 'heading',
                type: ObjectType.text,
                text: '线性变换',
                position: const Offset(60, 80),
                width: 280,
                height: 60,
                fontSize: 28,
              ),
            ],
          ),
          NotePage(id: 'second', label: '例题'),
        ],
      );
      final template = Notebook(
        id: 'template',
        title: '推导页',
        kind: NotebookKind.template,
        pages: [
          NotePage(
            id: 'template-page',
            background: const PageBackground(kind: BackgroundKind.grid),
          ),
        ],
      );
      final material = Notebook(
        id: 'material',
        title: '向量箭头',
        kind: NotebookKind.material,
        pages: [
          NotePage(
            id: 'material-page',
            width: 140,
            height: 80,
            objects: [
              NoteObject(
                id: 'arrow',
                type: ObjectType.shape,
                shape: ShapeKind.arrow,
                position: const Offset(0, 5),
                width: 100,
                height: 40,
                groupId: 'vector',
                color: 0xff3b82f6,
              ),
              NoteObject(
                id: 'label',
                type: ObjectType.text,
                text: 'u + v',
                position: const Offset(20, 48),
                width: 110,
                height: 30,
                fontSize: 18,
                groupId: 'vector',
              ),
            ],
          ),
        ],
      );
      for (final value in [note, template, material]) {
        await repo.saveNotebook(value);
      }
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder, kind: ui.PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
      }

      Future<void> shot(String name) async {
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File('$evidenceRoot/$tag-$name.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes);
          image.dispose();
        });
      }

      Future<void> workspace() async {
        if (find.byTooltip('关闭笔记与页面').hitTestable().evaluate().isNotEmpty) {
          return;
        }
        if (find.byTooltip('笔记与页面').hitTestable().evaluate().isEmpty) {
          await tap(find.byTooltip('更多工具'));
        }
        await tap(find.byTooltip('笔记与页面'));
      }

      await tap(find.text(note.title));
      final canvasFinder = find.byType(NoteCanvas);
      final canvas = tester.state<NoteCanvasState>(canvasFinder);
      final editor = tester.widget<NoteCanvas>(canvasFinder).editor;
      final viewport = tester.widget<NoteCanvas>(canvasFinder).viewport;
      final initialIds = editor.notebook.pages.map((p) => p.id).toList();
      await workspace();
      await tap(find.byTooltip('页面导航'));
      final second = find.byKey(const ValueKey('page-thumbnail-second'));
      await Scrollable.ensureVisible(tester.element(second), alignment: .5);
      await tester.pumpAndSettle();
      await tester.longPress(second);
      await tester.pumpAndSettle();
      await shot('page-menu');
      await tap(find.text('从模板新增'));
      await tap(find.text('推导页'));
      await tap(find.text('插入模板'));
      expect(editor.notebook.pages.map((p) => p.id).take(2), [
        'first',
        'second',
      ]);
      expect(editor.notebook.pages[2].background.kind, BackgroundKind.grid);
      expect(editor.notebook.pages[2].id, isNot('template-page'));
      expect(editor.notebook.pages.length, initialIds.length + 1);
      editor.undo();
      editor.setPage(0);
      await tester.pumpAndSettle();
      expect(editor.notebook.pages.map((p) => p.id), initialIds);

      await workspace();
      await tap(find.byTooltip('适合页面'));
      expect(
        find.byKey(const ValueKey('page-materials-section')),
        findsNothing,
      );
      expect(find.byTooltip('素材'), findsNothing);
      await shot('workspace');
      final beforeView = viewport.snapshot;
      final beforePage = editor.page.id;
      final beforeCount = editor.notebook.pages.expand((p) => p.objects).length;
      final expected = canvas.screenToPage(
        canvas.viewportSize.center(Offset.zero),
      );
      await tap(find.byTooltip('模板与素材'));
      await tap(find.text('素材'));
      await tap(find.text('向量箭头'));
      await tap(find.text('插入素材'));
      expect(
        editor.notebook.pages.expand((p) => p.objects).length,
        beforeCount + 2,
      );
      expect(editor.page.id, beforePage);
      expect(viewport.translation, beforeView.translation);
      expect(viewport.scale, beforeView.scale);
      expect(viewport.rotation, beforeView.rotation);
      expect(
        (unionBounds(editor.selectedObjects)!.center - expected).distance,
        lessThan(.01),
      );
      expect(
        editor.selectedObjects.map((o) => o.id).toSet().intersection({
          'arrow',
          'label',
        }),
        isEmpty,
      );
      expect(
        (await repo.loadNotebook(material.id)).toJson(),
        material.toJson(),
      );
      await shot('inserted');
      editor.undo();
      await tester.pumpAndSettle();
      expect(
        editor.notebook.pages.expand((p) => p.objects).length,
        beforeCount,
      );
      editor.redo();
      await tester.pumpAndSettle();
      expect(
        editor.notebook.pages.expand((p) => p.objects).length,
        beforeCount + 2,
      );
      editor.clearSelection();
      await tester.pumpAndSettle();

      expect(
        (await repo.loadNotebook(template.id)).toJson(),
        template.toJson(),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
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
    (const Size(844, 600), false, 1.6),
  ]) {
    final size = variant.$1;
    final tag = '${size.width.toInt()}-${variant.$2 ? 'dark' : 'light'}';
    testWidgets('save and insert reusable content $tag', (tester) async {
      final previousErrorHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        debugPrint(details.toString());
        previousErrorHandler?.call(details);
      };
      addTearDown(() => FlutterError.onError = previousErrorHandler);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = FakeViewPadding(
        top: 24,
        bottom: 20,
        left: size.width == 844 ? 44 : 0,
        right: size.width == 844 ? 20 : 0,
      );
      tester.platformDispatcher.textScaleFactorTestValue = variant.$3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveSettings({'theme': variant.$2 ? 'dark' : 'light'});
      final note = Notebook(
        id: 'lesson',
        title: '线性代数 · 课堂',
        pages: [
          NotePage(
            id: 'lesson-page',
            background: const PageBackground(kind: BackgroundKind.grid),
            objects: [
              NoteObject(
                id: 'heading',
                type: ObjectType.text,
                text: '线性变换\n保持向量的线性组合',
                position: const Offset(64, 90),
                width: 450,
                height: 150,
                fontSize: 27,
              ),
              NoteObject(
                id: 'arrow',
                type: ObjectType.shape,
                shape: ShapeKind.arrow,
                position: const Offset(110, 290),
                width: 230,
                height: 85,
                strokeWidth: 3,
                color: 0xff3b82f6,
                groupId: 'vectors',
              ),
              NoteObject(
                id: 'formula',
                type: ObjectType.text,
                text: 'T(au + bv) = aT(u) + bT(v)',
                position: const Offset(64, 390),
                width: 470,
                height: 70,
                fontSize: 22,
                groupId: 'vectors',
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

      Future<void> shot(String stage) async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/reusable-content/$tag-$stage.png',
          );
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

      Future<void> name(String title) async {
        await tester.enterText(find.byType(TextField).last, title);
        await tap(find.widgetWithText(FilledButton, '确定'));
      }

      Future<void> undo({bool redo = false}) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(
          redo ? LogicalKeyboardKey.keyY : LogicalKeyboardKey.keyZ,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await tap(find.text(note.title));
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final initialPages = editor.notebook.pages.length;
      await workspace();
      await tap(find.byTooltip('保存为模板'));
      await name('课堂推导页');
      final template = repo
          .queryCatalog(kind: NotebookKind.template, allFolders: true)
          .single;
      final originalTemplate = (await repo.loadNotebook(template.id)).toJson();
      expect(editor.notebook.pages.length, initialPages);
      await tap(find.byTooltip('模板与素材'));
      await tap(find.text('课堂推导页'));
      await shot('template-picker');
      await tap(find.text('插入模板'));
      expect(editor.notebook.pages.length, initialPages + 1);
      expect(editor.page.id, isNot('lesson-page'));
      expect(editor.page.objects, hasLength(3));
      await shot('template-inserted');
      await undo();
      expect(editor.notebook.pages.length, initialPages);
      editor.setPage(0);
      editor.selectIds(['arrow', 'formula']);
      await tester.pumpAndSettle();
      final clipboardRevision = editor.clipboard.revision;
      await tap(find.byTooltip('保存为素材'));
      await name('向量与公式');
      expect(editor.clipboard.revision, clipboardRevision);
      final material = repo
          .queryCatalog(kind: NotebookKind.material, allFolders: true)
          .single;
      final originalMaterial = (await repo.loadNotebook(material.id)).toJson();
      await workspace();
      await tap(find.byTooltip('模板与素材'));
      await tap(find.text('向量与公式'));
      await shot('material-picker');
      await tap(find.text('插入素材'));
      expect(editor.page.objects, hasLength(5));
      expect(editor.selectedObjects, hasLength(2));
      expect(editor.selectedObjects.every((object) => !object.locked), isTrue);
      expect(editor.clipboard.revision, clipboardRevision);
      await shot('material-inserted');
      await undo();
      expect(editor.page.objects, hasLength(3));
      await undo(redo: true);
      expect(editor.page.objects, hasLength(5));
      expect((await repo.loadNotebook(template.id)).toJson(), originalTemplate);
      expect((await repo.loadNotebook(material.id)).toJson(), originalMaterial);
      if (find.byTooltip('返回笔记库').hitTestable().evaluate().isEmpty) {
        await tap(find.byTooltip('更多工具'));
      }
      await tap(find.byTooltip('返回笔记库'));
      expect(
        (await repo.loadNotebook(note.id)).pages.first.objects,
        hasLength(5),
      );
      expect(repo.queryCatalog(allFolders: true).map((entry) => entry.id), [
        note.id,
      ]);
      if (size.width < 900) await tap(find.byTooltip('打开导航'));
      await shot('library-navigation');
      await tester.ensureVisible(find.widgetWithText(ListTile, '设置'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '设置').hitTestable(), findsOneWidget);
      await tap(find.text('模板与素材'));
      await shot('library-manager');
      expect(find.text('课堂推导页'), findsOneWidget);
      await tap(find.text('关闭'));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect(
        (await reopened.loadNotebook(note.id)).pages.first.objects,
        hasLength(5),
      );
      expect(
        reopened.queryCatalog(kind: NotebookKind.template, allFolders: true),
        hasLength(1),
      );
      expect(
        reopened.queryCatalog(kind: NotebookKind.material, allFolders: true),
        hasLength(1),
      );
      await reopened.close();
    });
  }
}

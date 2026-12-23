import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/reusable_content.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/library_screen.dart' show PageThumbnail;
import 'package:lightweight_notes/ui/builtin_template_examples.dart';
import 'package:lightweight_notes/ui/reusable_content_dialog.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  test('blank templates keep guides locked through insertion, serialization and undo', () {
    final examples = createBuiltinTemplateExamples();
    expect(examples.map((e) => e.title).toSet(), hasLength(12));
    for (final example in examples.where(
      (item) => item.id != builtinSnowNightTemplateId,
    )) {
      final before = example.toJson();
      final restored = Notebook.fromJson(before);
      final page = restored.pages.single;
      for (final label in page.objects.where(
        (o) => o.type == ObjectType.text,
      )) {
        expect(label.text.length, lessThanOrEqualTo(5));
      }
      expect(page.objects.any((o) => o.type == ObjectType.shape), isTrue);
      expect(page.objects.every((o) => o.locked && o.assetId == null), isTrue);
      for (final o in page.objects) {
        expect(o.position.dx, greaterThanOrEqualTo(17));
        expect(o.position.dy, greaterThanOrEqualTo(17));
        expect(o.position.dy + o.height, lessThanOrEqualTo(page.height - 17));
        expect(o.position.dx + o.width, lessThanOrEqualTo(page.width - 17));
      }
      final editor = EditorController(Notebook.blank());
      final inserted = instantiatePageTemplate(
        example,
        destinationNoteId: editor.notebook.id,
      );
      final second = instantiatePageTemplate(
        example,
        destinationNoteId: editor.notebook.id,
      );
      expect(inserted.id, isNot(second.id));
      expect(inserted.objects.every((o) => o.locked), isTrue);
      expect(
        inserted.objects
            .map((o) => o.id)
            .toSet()
            .intersection(page.objects.map((o) => o.id).toSet()),
        isEmpty,
      );
      editor.insertPages([inserted]);
      expect(editor.notebook.pages, hasLength(2));
      editor.undo();
      expect(editor.notebook.pages, hasLength(1));
      editor.redo();
      expect(editor.notebook.pages.last.id, inserted.id);
      expect(example.toJson(), before);
      editor.dispose();
    }
  });

  testWidgets('render each writing sheet with the editor painter', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    for (final template in createBuiltinTemplateExamples()) {
      if (template.id == builtinSnowNightTemplateId) continue;
      final page = template.pages.single;
      final recorder = ui.PictureRecorder();
      NotePainter(page: page, media: media).paint(Canvas(recorder), page.size);
      final picture = recorder.endRecording();
      await tester.runAsync(() async {
        final image = await picture.toImage(
          page.width.toInt(),
          page.height.toInt(),
        );
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/builtin-templates/${template.id}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      picture.dispose();
    }
    media.dispose();
    await repo.close();
  });

  for (final variant in [
    (const Size(1180, 900), false, 1.0),
    (const Size(390, 844), false, 1.6),
    (const Size(390, 844), true, 1.6),
  ]) {
    testWidgets(
      'examples search, preview and pick ${variant.$1.width} dark=${variant.$2}',
      (tester) async {
        tester.view.physicalSize = variant.$1;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveNotebook(
          Notebook(
            id: 'personal',
            title: '我的课堂模板',
            kind: NotebookKind.template,
            pages: [NotePage(id: 'personal-page')],
          ),
        );
        final originalCatalog = repo
            .queryCatalog(kind: NotebookKind.template, allFolders: true)
            .map((e) => e.id)
            .toList();
        Notebook? picked;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                brightness: variant.$2 ? Brightness.dark : Brightness.light,
                fontFamily: 'sans-serif',
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(variant.$3)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      picked = await showReusableContentLibrary(
                        context,
                        repository: repo,
                        picking: true,
                      );
                    },
                    child: const Text('打开'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        Future<void> shot(String name, {bool settle = true}) async {
          if (settle) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pumpAndSettle();
          }
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/builtin-templates/${variant.$1.width.toInt()}-${variant.$2 ? "dark" : "light"}-$name.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes);
            image.dispose();
          });
        }

        await shot('catalog');
        double height() =>
            tester.getSize(find.byType(NoteGlassSurface).first).height;
        final full = height();
        Future<void> switchTo(String label) async {
          await tester.tap(find.text(label));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 85));
        }

        await switchTo('素材');
        final shrinking = height();
        await shot('shrinking', settle: false);
        await tester.pumpAndSettle();
        final small = height();
        expect(shrinking, inExclusiveRange(small, full));
        expect(find.text('还没有素材'), findsOneWidget);
        await shot('empty');
        await switchTo('模板');
        expect(height(), inExclusiveRange(small, full));
        await shot('growing', settle: false);
        await switchTo('素材');
        expect(height(), inExclusiveRange(small, full));
        await switchTo('模板');
        await tester.pumpAndSettle();
        expect(height(), closeTo(full, .01));
        expect(find.text('我的课堂模板'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('我的课堂模板')).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.text('康奈尔笔记')).dy),
        );
        expect(find.text('个人模板'), findsNothing);
        expect(find.text('内置示例'), findsNothing);
        expect(repo.assets, isEmpty);
        if (variant.$1.width > 900) {
          for (final title in ['康奈尔笔记', '分栏比较']) {
            await tester.enterText(find.byType(TextField), title);
            await tester.pumpAndSettle();
            await shot(title);
          }
        }
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer();
        for (final title in ['雪夜', '日计划']) {
          await tester.enterText(find.byType(TextField), title);
          await tester.pumpAndSettle();
          final name = find.text(title, findRichText: false).last;
          final card = find
              .ancestor(of: name, matching: find.byType(InkWell))
              .first;
          final highlight = tester.getRect(card);
          final preview = find
              .descendant(of: card, matching: find.byType(AnimatedContainer))
              .first;
          final sheet = tester.getRect(preview);
          await mouse.moveTo(sheet.center);
          await tester.pumpAndSettle();
          await shot('hover-$title');
          expect(tester.getRect(preview), sheet);
          for (final rect in [sheet, tester.getRect(name)]) {
            expect(rect.left - highlight.left, greaterThanOrEqualTo(7.99));
            expect(highlight.right - rect.right, greaterThanOrEqualTo(7.99));
            expect(rect.top - highlight.top, greaterThanOrEqualTo(7.99));
            expect(highlight.bottom - rect.bottom, greaterThanOrEqualTo(7.99));
          }
        }
        await mouse.removePointer();
        await tester.enterText(find.byType(TextField), '周计划');
        await tester.pumpAndSettle();
        expect(find.text('康奈尔笔记'), findsNothing);
        expect(find.text('周计划', findRichText: false).last, findsOneWidget);
        await tester.longPress(find.text('周计划', findRichText: false).last);
        await tester.pumpAndSettle();
        expect(find.text('重命名'), findsNothing);
        expect(find.text('删除'), findsNothing);
        await tester.tap(find.text('周计划', findRichText: false).last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '插入模板'))
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);
        await shot('weekly');
        await tester.tap(find.text('插入模板'));
        await tester.pumpAndSettle();
        expect(picked?.title, '周计划');
        expect(picked?.pages.single.objects, isNotEmpty);
        expect(
          repo
              .queryCatalog(kind: NotebookKind.template, allFolders: true)
              .map((e) => e.id)
              .toList(),
          originalCatalog,
        );
        expect(repo.catalogEntry(picked!.id), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await repo.close();
      },
    );
  }

  testWidgets(
    'snow photo is imported only on insertion and persists as a real page background',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      Notebook? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await showReusableContentLibrary(
                    context,
                    repository: repo,
                    picking: true,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '雪夜');
      await tester.pumpAndSettle();
      expect(repo.assets, isEmpty);
      await tester.tap(find.text('雪夜', findRichText: false).last);
      await tester.pumpAndSettle();
      expect(repo.assets, isEmpty);
      await tester.tap(find.text('插入模板'));
      await tester.pump();
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && picked == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pumpAndSettle();
      expect(picked?.pages.single.background.kind, BackgroundKind.image);
      final assetId = picked!.pages.single.background.assetId!;
      expect(repo.assets, hasLength(1));
      await tester.runAsync(() async {
        expect(
          await repo.readAsset(assetId),
          (await rootBundle.load(builtinSnowNightAsset)).buffer.asUint8List(),
        );
      });
      final editor = EditorController(Notebook.blank());
      final page = instantiatePageTemplate(
        picked!,
        destinationNoteId: editor.notebook.id,
      );
      editor.insertPages([page]);
      expect(page.width / page.height, closeTo(16 / 9, 1e-9));
      expect(page.background.crop, const Rect.fromLTWH(0, 0, 1, 1));
      expect(page.background.assetId, assetId);
      final media = MediaService(repo);
      final photoBoundary = GlobalKey();
      var photoReady = false;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: photoBoundary,
                child: SizedBox(
                  width: 768,
                  height: 432,
                  child: PageThumbnail(
                    page: page,
                    media: media,
                    onPaintReady: () => photoReady = true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 60 && !photoReady; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }
      expect(photoReady, isTrue);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image =
            await (photoBoundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        await File(
          'artifacts/reports/verification/builtin-templates/snow-night-inserted.png',
        ).writeAsBytes(bytes);
        image.dispose();
      });
      editor.undo();
      expect(editor.notebook.pages, hasLength(1));
      editor.redo();
      await repo.saveNotebook(editor.notebook);
      final noteId = editor.notebook.id;
      editor.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      media.dispose();
      await repo.close();
      final reopened = await LibraryRepository.openCatalog(store: store);
      expect(
        (await reopened.loadNotebook(noteId)).pages.last.background.assetId,
        assetId,
      );
      await tester.runAsync(() async {
        expect(await reopened.readAsset(assetId), isNotEmpty);
      });
      await reopened.close();
    },
  );
}

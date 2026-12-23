import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  Future<void> mount(
    WidgetTester tester,
    LibraryRepository repo, {
    Size size = const Size(1400, 1100),
    Brightness brightness = Brightness.light,
    double scale = 1,
    GlobalKey? boundary,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness).copyWith(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              padding: const EdgeInsets.only(top: 24, bottom: 16),
            ),
            child: child!,
          ),
          home: LibraryScreen(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder folderCard(String id) => find.byKey(ValueKey('folder-card-$id'));
  Finder noteCard(String id) => find.byKey(ValueKey('note-card-$id'));

  Future<void> capture(
    WidgetTester tester,
    GlobalKey key,
    String name,
  ) => tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('artifacts/reports/verification/library-flow/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      img.encodeJpg(img.decodePng(data!.buffer.asUint8List())!, quality: 88),
    );
    image.dispose();
  });

  setUpAll(() async {
    for (final font in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(font)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  for (final phone in [false, true]) {
    testWidgets('selection, favorites and folder picker phone=$phone', (
      tester,
    ) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final base = await repo.createFolder('微积分');
      final child = await repo.createFolder('导数', parentId: base.id);
      final first = await repo.createNotebook('极限');
      final second = await repo.createNotebook('连续性');
      await repo.setFavorite(first.id, true);
      final boundary = GlobalKey();
      await mount(
        tester,
        repo,
        size: phone ? const Size(390, 844) : const Size(1116, 712),
        brightness: phone ? Brightness.light : Brightness.dark,
        scale: phone ? 1.3 : 1,
        boundary: boundary,
      );
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Future<void> select() async {
        await tap(find.byKey(const ValueKey('library-select')));
        await tap(noteCard(first.id));
        await tap(noteCard(second.id));
      }

      if (!phone) {
        final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final settings = find.byKey(const ValueKey('sidebar-settings'));
        await hover.addPointer(location: tester.getCenter(settings));
        await tester.pumpAndSettle();
        await capture(tester, boundary, 'settings-hover');
        await hover.removePointer();
        await tester.pumpAndSettle();
        await select();
        final drag = await tester.startGesture(
          tester.getCenter(noteCard(first.id)),
        );
        await tester.pump(const Duration(milliseconds: 510));
        await drag.moveBy(const Offset(0, 65));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('library-drag-count')),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );
        await capture(tester, boundary, 'count');
        await drag.moveTo(
          tester.getCenter(find.byKey(const ValueKey('sidebar-favorite'))),
        );
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();
        for (final n in [first, second]) {
          expect(repo.catalogEntry(n.id)!.favorite, isTrue);
          expect(repo.catalogEntry(n.id)!.folderId, isNull);
        }
      }
      await select();
      await capture(tester, boundary, 'selected-$phone');
      await tap(find.text('移动'));
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '移到这里'))
            .onPressed,
        isNull,
      );
      await tap(folderCard(base.id));
      await capture(tester, boundary, 'picker-$phone');
      await tap(find.byTooltip('取消移动'));
      expect(repo.catalogEntry(first.id)!.folderId, isNull);
      await tap(find.text('移动'));
      await tap(folderCard(base.id));
      await tap(folderCard(child.id));
      await tap(find.text('新建文件夹'));
      await tester.enterText(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(TextField),
        ),
        '例题',
      );
      await tap(find.text('确定'));
      await tap(find.text('移到这里'));
      final target = repo.folders.singleWhere((e) => e.name == '例题');
      expect(target.parentId, child.id);
      expect(repo.catalogEntry(first.id)!.folderId, target.id);
      expect(repo.catalogEntry(second.id)!.folderId, target.id);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
  testWidgets('library template click creates and opens a writable notebook', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final boundary = GlobalKey();
    await mount(tester, repo, size: const Size(1116, 712), boundary: boundary);
    await tester.tap(find.text('模板与素材'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周计划'));
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsOneWidget);
    final entry = repo.catalogEntries.single;
    expect(entry.title, '周计划');
    expect(
      (await repo.loadNotebook(entry.id)).pages.single.objects,
      isNotEmpty,
    );
    await capture(tester, boundary, 'template-open');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  for (final material in [true, false]) {
    testWidgets('use from favorites: material=$material', (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final boundary = GlobalKey();
      if (material) {
        await repo.saveNotebook(
          Notebook(
            id: 'saved',
            title: '例题',
            kind: NotebookKind.material,
            pages: [
              NotePage(
                id: 'saved-page',
                objects: [
                  NoteObject(
                    id: 'heading',
                    type: ObjectType.text,
                    text: '例题 1',
                    position: const Offset(50, 80),
                    width: 180,
                    height: 50,
                    fontSize: 24,
                  ),
                ],
              ),
            ],
          ),
        );
      }
      await mount(
        tester,
        repo,
        size: const Size(1116, 712),
        brightness: Brightness.dark,
        boundary: boundary,
      );
      await tester.tap(find.byKey(const ValueKey('sidebar-favorite')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模板与素材'));
      await tester.pumpAndSettle();
      if (material) {
        await tester.tap(find.text('素材'));
        await tester.pumpAndSettle();
      }
      final title = material ? '例题' : '雪夜';
      await tester.enterText(find.byType(TextField), title);
      await tester.pumpAndSettle();
      await tester.tap(find.text(title, findRichText: false).last);
      await tester.pump();
      if (!material) {
        await tester.runAsync(() async {
          for (var i = 0; i < 50 && repo.assets.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        });
      }
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      final entry = repo.queryCatalog().single;
      expect(entry.title, title);
      final page = (await repo.loadNotebook(entry.id)).pages.single;
      if (material) {
        expect(page.objects.single.id, isNot('heading'));
        expect(page.objects.single.text, '例题 1');
        expect(
          (await repo.loadNotebook('saved')).pages.single.objects.single.id,
          'heading',
        );
      } else {
        expect(page.background.kind, BackgroundKind.image);
        expect(page.background.assetId, isNotNull);
        final media = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).media;
        for (var i = 0; i < 60 && media.background(page) == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(media.background(page), isNotNull);
      }
      await capture(tester, boundary, 'from-favorites-$material');
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}

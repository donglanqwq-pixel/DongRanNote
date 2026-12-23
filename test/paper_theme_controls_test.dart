import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';
import 'package:lightweight_notes/ui/note_square_palette.dart';

import 'support/font_fixtures.dart';

void main() {
  test('whole-PDF theme sets a uniform state and preserves unrelated media in one undo', () {
    final ink = NoteObject(
      id: 'ink',
      type: ObjectType.ink,
      points: const [InkPoint(1, 2), InkPoint(3, 4)],
    );
    final pages = [
      for (var i = 0; i < 3; i++)
        NotePage(
          id: 'pdf-$i',
          background: PageBackground(
            kind: BackgroundKind.pdf,
            assetId: 'book',
            sourcePage: i,
            pdfBrightnessInverted: i == 1,
          ),
          objects: [ink],
        ),
      NotePage(
        id: 'other',
        background: const PageBackground(
          kind: BackgroundKind.pdf,
          assetId: 'other-book',
        ),
      ),
      NotePage(
        id: 'photo',
        background: const PageBackground(
          kind: BackgroundKind.image,
          assetId: 'photo',
        ),
      ),
      NotePage(id: 'paper'),
    ];
    final editor = EditorController(
      Notebook(id: 'n', title: 'n', pages: pages),
    );
    addTearDown(editor.dispose);
    editor.selectIds(['ink']);
    final before = editor.notebook.toJson();
    editor.setPdfBrightnessInverted(true, wholePdf: true);
    expect(editor.undoCount, 1);
    expect(
      editor.notebook.pages
          .take(3)
          .every((p) => p.background.pdfBrightnessInverted),
      isTrue,
    );
    for (var i = 0; i < 3; i++) {
      expect(editor.notebook.pages[i].background.sourcePage, i);
      expect(editor.notebook.pages[i].objects.single, same(ink));
    }
    for (var i = 3; i < pages.length; i++) {
      expect(editor.notebook.pages[i], same(pages[i]));
    }
    expect(editor.selection, {'ink'});
    editor.setPdfBrightnessInverted(true, wholePdf: true);
    expect(editor.undoCount, 1, reason: 'unchanged state must not add undo');
    editor.undo();
    expect(editor.notebook.toJson(), before);
    editor.redo();
    editor.setPdfBrightnessInverted(false);
    expect(
      editor.notebook.pages.first.background.pdfBrightnessInverted,
      isFalse,
    );
    expect(editor.notebook.pages[1].background.pdfBrightnessInverted, isTrue);
  });
  test(
    'paper display fields default and roundtrip without PDF flags in templates',
    () {
      expect(const PageBackground().toJson().containsKey('theme'), isFalse);
      expect(
        const PageBackground().toJson().containsKey('pdfBrightnessInverted'),
        isFalse,
      );
      expect(PageBackground.fromJson({}).theme, PaperTheme.original);
      expect(PageBackground.fromJson({}).pdfBrightnessInverted, isFalse);
      final background = const PageBackground(
        theme: PaperTheme.dark,
        pdfBrightnessInverted: true,
      );
      expect(
        PageBackground.fromJson(background.toJson()).toJson(),
        background.toJson(),
      );
      final style = PaperStyle.fromPage(
        NotePage(id: 'p', background: background),
      );
      expect(style.theme, PaperTheme.dark);
      expect(style.toJson().containsKey('pdfBrightnessInverted'), isFalse);
      expect(
        PaperStyle.fromJson(style.toJson()).background.theme,
        PaperTheme.dark,
      );
      expect(PaperStyle.fromJson({}).theme, PaperTheme.original);
      expect(
        () => PaperStyle.fromJson({'theme': 'invalid'}),
        throwsFormatException,
      );
    },
  );

  for (final kind in BackgroundKind.values) {
    test('$kind theme toggle preserves content, selection and one undo', () {
      final ink = NoteObject(
        id: 'ink',
        type: ObjectType.ink,
        color: 0xff223344,
        points: const [InkPoint(10, 20), InkPoint(30, 40)],
      );
      final picture = NoteObject(
        id: 'image',
        type: ObjectType.image,
        assetId: 'image-resource',
      );
      final background = PageBackground(
        kind: kind,
        color: 0xff101217,
        assetId: kind == BackgroundKind.pdf || kind == BackgroundKind.image
            ? 'source'
            : null,
        sourcePage: 4,
        crop: const Rect.fromLTWH(.1, .2, .6, .7),
      );
      final editor = EditorController(
        Notebook(
          id: 'n',
          title: 'n',
          pages: [
            NotePage(
              id: 'p',
              width: 400,
              height: 600,
              background: background,
              objects: [ink, picture],
            ),
          ],
        ),
        automaticBlankPages: 2,
      );
      addTearDown(editor.dispose);
      editor.selectIds(['ink', 'image']);
      final before = editor.notebook.toJson();
      final ids = editor.notebook.pages.map((p) => p.id).toList();
      editor.togglePageTheme();
      expect(editor.undoCount, 1);
      expect(editor.notebook.pages.map((p) => p.id), ids);
      expect(editor.page.objects.first, same(ink));
      expect(editor.page.objects.first.points, same(ink.points));
      expect(editor.page.objects.last, same(picture));
      expect(editor.selection, {'ink', 'image'});
      expect(editor.page.background.color, background.color);
      expect(editor.page.background.assetId, background.assetId);
      expect(editor.page.background.sourcePage, 4);
      expect(editor.page.background.crop, background.crop);
      expect(editor.page.width, 400);
      expect(editor.page.height, 600);
      expect(
        editor.page.background.theme,
        kind == BackgroundKind.pdf ? PaperTheme.original : PaperTheme.light,
      );
      expect(
        editor.page.background.pdfBrightnessInverted,
        kind == BackgroundKind.pdf,
      );
      editor.undo();
      expect(editor.notebook.toJson(), before);
      editor.redo();
      editor.togglePageTheme();
      expect(
        editor.page.background.theme,
        kind == BackgroundKind.pdf ? PaperTheme.original : PaperTheme.dark,
      );
      expect(editor.page.background.pdfBrightnessInverted, isFalse);
      editor.setPage(editor.notebook.pages.length - 1);
      final count = editor.notebook.pages.length;
      editor.togglePageTheme();
      expect(editor.notebook.pages.length, count);
      expect(editor.page.automaticBlank, isTrue);
    });
  }

  test(
    'theme survives defaults, scopes, chunks, native, backup and snapshot',
    () async {
      final raw = MemoryKeyValueStore();
      final store = await PageBlockStore.open(
        raw,
        snapshots: AutomaticSnapshotPolicy.standard,
      );
      final repo = await LibraryRepository.open(store: store);
      final style = PaperStyle(
        kind: BackgroundKind.dots,
        color: 0xff222b3b,
        theme: PaperTheme.dark,
      );
      await repo.saveSettings({'defaultPaperStyle': style.toJson()});
      var note = await repo.createNotebook('theme');
      expect(note.pages.first.background.theme, PaperTheme.dark);
      final editor = EditorController(note, automaticBlankPages: 2);
      for (final scope in PaperStyleScope.values) {
        editor.applyPaperStyle(style, scope: scope);
        expect(editor.page.background.theme, PaperTheme.dark);
      }
      expect(editor.notebook.newPageStyle!.theme, PaperTheme.dark);
      note = editor.notebook;
      editor.dispose();
      await repo.saveNotebook(note);
      final snapshots = await repo.noteSnapshots(note.id);
      final snapshot = await (store as NoteSnapshotStore).readNoteSnapshot(
        note.id,
        snapshots.first.id,
      );
      expect(snapshot.notebook.pages.first.background.theme, PaperTheme.dark);
      final native = await repo.exportNative(note.id);
      final backup = await repo.exportBackup();
      await repo.close();
      final reopened = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      expect(
        reopened.notebook(note.id)!.pages.first.background.theme,
        PaperTheme.dark,
      );
      expect(reopened.notebook(note.id)!.newPageStyle!.theme, PaperTheme.dark);
      await reopened.close();
      final destination = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final imported = await destination.importNative(native);
      expect(imported.schemaVersion, 1);
      expect(imported.pages.first.background.theme, PaperTheme.dark);
      expect(imported.newPageStyle!.theme, PaperTheme.dark);
      await destination.restoreBackup(backup, replace: true);
      expect(
        destination.notebook(note.id)!.pages.first.background.theme,
        PaperTheme.dark,
      );
      expect(
        destination.notebook(note.id)!.newPageStyle!.theme,
        PaperTheme.dark,
      );
      await destination.close();
    },
  );

  testWidgets(
    'narrow size presets scroll without wrapping or reducing hit area',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const savedPaperColor = 0xffd8d5de;
      var value = PaperStyle(theme: PaperTheme.dark, color: savedPaperColor);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    return PaperStyleControls(
                      value: value,
                      onChanged: (next) async {
                        setState(() => value = next);
                        return true;
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final scroll = find.byKey(const ValueKey('paper-size-presets-scroll'));
      final first = tester.getRect(find.byKey(const ValueKey('paper-size-A4')));
      final last = tester.getRect(find.byKey(const ValueKey('paper-size-横屏')));
      expect(first.center.dy, closeTo(last.center.dy, .01));
      expect(last.right, greaterThan(tester.getRect(scroll).right));
      expect(first.height, greaterThanOrEqualTo(44));
      await tester.drag(scroll, const Offset(-240, 0));
      await tester.pumpAndSettle();
      final visibleLast = tester.getRect(
        find.byKey(const ValueKey('paper-size-横屏')),
      );
      expect(
        visibleLast.right,
        lessThanOrEqualTo(tester.getRect(scroll).right + .01),
      );
      await tester.tap(find.byKey(const ValueKey('paper-size-横屏')));
      await tester.pumpAndSettle();
      expect(value.width, 960);
      expect(value.height, 540);
      expect(value.theme, PaperTheme.dark);
      expect(value.color, savedPaperColor);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'retained theme action and dark presets narrow large text dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(390, 1000);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          for (final font in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
          }.entries) {
            await (FontLoader(
              font.key,
            )..addFont(loadFontFixture(font.value))).load();
          }
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        await repo.createNotebook('纸张主题验收');
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('纸张主题验收'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('笔记与页面'));
        await tester.tap(find.byTooltip('笔记与页面'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        final panel = find.byKey(const ValueKey('editor-utility-panel'));
        await tester.ensureVisible(find.text('纸张主题 · 亮色'));
        await tester.tap(find.text('纸张主题 · 亮色'));
        await tester.pumpAndSettle();
        expect(editor.page.background.theme, PaperTheme.dark);
        expect(panel, findsOneWidget);
        expect(find.text('纸张主题 · 暗色'), findsOneWidget);
        Future<void> shot(String suffix) => tester.runAsync(() async {
          final frame =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await frame.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/paper-theme-20261117/controls-390-$dark-$suffix.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            image.encodeJpg(image.decodePng(bytes)!, quality: 86),
          );
          frame.dispose();
        });
        await shot('action');
        await tester.ensureVisible(find.byTooltip('纸张样式'));
        await tester.tap(find.byTooltip('纸张样式'));
        await tester.pumpAndSettle();
        final graphite = find.byKey(const ValueKey('paper-color-12'));
        await tester.ensureVisible(graphite);
        await tester.tap(graphite);
        await tester.pumpAndSettle();
        expect(editor.page.background.color, 0xff2a2a30);
        expect(editor.page.background.theme, PaperTheme.dark);
        expect(panel, findsOneWidget);
        expect(find.byType(PaperStyleControls), findsOneWidget);
        final palette = tester.widget<NoteSquarePalette>(
          find.byType(NoteSquarePalette),
        );
        expect(palette.colors, hasLength(24));
        expect(palette.colors.toSet(), hasLength(24));
        for (final color in palette.colors) {
          final hue = HSLColor.fromColor(Color(color)).hue;
          expect(hue >= 65 && hue <= 180, isFalse);
        }
        final cells = [
          for (var i = 0; i < 24; i++)
            tester.getRect(find.byKey(ValueKey('paper-color-$i'))),
        ];
        final paletteRect = tester.getRect(
          find.byKey(const ValueKey('paper-color-palette')),
        );
        expect(cells.first.left, closeTo(paletteRect.left, .01));
        expect(cells[7].right, closeTo(paletteRect.right, .01));
        for (var i = 0; i < 24; i++) {
          final lightness = HSLColor.fromColor(Color(palette.colors[i]))
              .lightness;
          expect(
            lightness,
            i % 8 < 4 ? greaterThan(.75) : lessThan(.35),
            reason: 'row ${i ~/ 8 + 1}, column ${i % 8 + 1}',
          );
          expect(cells[i].width, closeTo(cells[i].height, .01));
          expect(cells[i].width, closeTo(paletteRect.width / 8, .01));
          if (i % 8 != 7) {
            expect(cells[i].right, closeTo(cells[i + 1].left, .01));
          }
          if (i < 16) expect(cells[i].bottom, closeTo(cells[i + 8].top, .01));
        }
        final chips = [
          for (final name in ['A4', 'A5', '方形', '横屏'])
            tester.getRect(find.byKey(ValueKey('paper-size-$name'))),
        ];
        for (final chip in chips) {
          expect(chip.center.dy, closeTo(chips.first.center.dy, .01));
          expect(chip.height, greaterThanOrEqualTo(44));
        }
        final sizeScroll = find.byKey(
          const ValueKey('paper-size-presets-scroll'),
        );
        await tester.ensureVisible(sizeScroll);
        await shot('sizes-start');
        await tester.drag(sizeScroll, const Offset(-220, 0));
        await tester.pumpAndSettle();
        await shot('sizes-end');
        await tester.tap(find.byKey(const ValueKey('paper-size-横屏')));
        await tester.pumpAndSettle();
        expect(editor.page.width, 960);
        expect(editor.page.height, 540);
        expect(editor.page.background.theme, PaperTheme.dark);
        await tester.ensureVisible(find.byTooltip('交换纸张方向'));
        await tester.tap(find.byTooltip('交换纸张方向'));
        await tester.pumpAndSettle();
        expect(editor.page.width, 540);
        expect(editor.page.height, 960);
        final lightPreset = find.byKey(const ValueKey('paper-color-17'));
        await tester.ensureVisible(lightPreset);
        await tester.tap(lightPreset);
        await tester.pumpAndSettle();
        expect(editor.page.background.color, 0xffeadfd5);
        expect(editor.page.background.theme, PaperTheme.light);
        final darkPreset = find.byKey(const ValueKey('paper-color-23'));
        await tester.ensureVisible(darkPreset);
        await tester.tap(darkPreset);
        await tester.pumpAndSettle();
        expect(editor.page.background.color, palette.colors.last);
        expect(editor.page.background.theme, PaperTheme.dark);
        final lastBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byKey(const ValueKey('paper-color-selection')),
                matching: find.byType(DecoratedBox),
              )
              .last,
        );
        final decoration = lastBox.decoration as BoxDecoration;
        expect(
          decoration.borderRadius,
          const BorderRadius.only(bottomRight: Radius.circular(14)),
        );
        expect(decoration.border!.dimensions, const EdgeInsets.all(2));
        await shot('presets');
        await tester.ensureVisible(
          find.byKey(const ValueKey('paper-theme-menu')),
        );
        await tester.tap(find.byKey(const ValueKey('paper-theme-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('原样').last);
        await tester.pumpAndSettle();
        expect(editor.page.background.theme, PaperTheme.original);
        expect(panel, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
}

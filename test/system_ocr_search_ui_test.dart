import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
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
    final size = variant.$1;
    final tag = '${size.width.toInt()}-${variant.$2 ? 'dark' : 'light'}';
    testWidgets('system OCR search results and paper navigation $tag', (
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
      var recognitions = 0;
      const channel = MethodChannel('lightweight_notes/ocr');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') {
          return {
            'available': true,
            'languages': ['en-US'],
            'maxImageDimension': 2048,
          };
        }
        recognitions++;
        return {
          'width': 1600,
          'height': 1000,
          'language': 'en-US',
          'lines': [
            {
              'text': 'SYSTEM OCR 123',
              'words': [
                {
                  'text': 'SYSTEM',
                  'bounds': [60, 80, 400, 100],
                },
                {
                  'text': 'OCR',
                  'bounds': [480, 80, 230, 100],
                },
                {
                  'text': '123',
                  'bounds': [730, 80, 200, 100],
                },
              ],
            },
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': variant.$2 ? 'dark' : 'light'});
      final bytes = await tester.runAsync(
        () => File('test/windows_native/system_ocr_fixture.png').readAsBytes(),
      );
      final asset = await repo.putAsset(
        bytes!,
        filename: 'system-ocr-fixture.png',
        mimeType: 'image/png',
      );
      final note = Notebook(
        id: 'ocr-note',
        title: '系统识别示例',
        pages: [
          NotePage(
            id: 'scan',
            width: 800,
            height: 500,
            objects: [
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
                width: 800,
                height: 180,
              ),
            ],
          ),
        ],
      );
      await repo.saveNotebook(note);
      final root = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String stage) async {
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final frame =
              await (root.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final png = (await frame.toByteData(format: ui.ImageByteFormat.png))!
              .buffer
              .asUint8List();
          final file = File(
            'artifacts/reports/verification/system-ocr-search/$tag-$stage.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(png);
          frame.dispose();
        });
      }

      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'OCR');
      await tester.pump(const Duration(milliseconds: 250));
      // Real renderer and async image decoding run outside the fake clock.
      for (var i = 0; i < 150 && find.text('1 处匹配').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.text('1 处匹配'),
        findsOneWidget,
        reason: 'recognition calls=$recognitions',
      );
      await tester.pumpAndSettle();
      expect(find.text('1 处匹配'), findsOneWidget);
      expect(find.text('第 1 页 · 识别文字'), findsOneWidget);
      expect(recognitions, 1);
      await shot('results');
      await tester.tap(find.byKey(const ValueKey('search-hit-0')));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 150 &&
            tester.widget<NoteCanvas>(find.byType(NoteCanvas)).searchHit ==
                null;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      expect(canvas.searchHit!.source, NoteSearchSource.ocr);
      expect(canvas.editor.page.id, 'scan');
      expect(canvas.searchHit!.polygons, isNotEmpty);
      for (var i = 0; i < 150 && canvas.media.image(asset.id) == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        canvas.media.image(asset.id),
        isNotNull,
        reason: 'paper image must be decoded before visual evidence',
      );
      await tester.pumpAndSettle();
      await shot('located');
      expect(
        (await repo.loadNotebook(note.id)).pages.first.objects.single.toJson(),
        note.pages.first.objects.single.toJson(),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  for (final width in [390.0, 1180.0]) {
    {
      testWidgets('search reveal and exit move content continuously $width', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final folder = await repo.createFolder('课堂');
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(
                width == 390 ? Brightness.dark : Brightness.light,
              ),
              builder: (_, child) => MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 900),
                  padding: const EdgeInsets.only(top: 32, bottom: 24),
                ),
                child: child!,
              ),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final strip = find.byKey(const ValueKey('library-search-strip'));
        final card = find.byKey(ValueKey('folder-card-${folder.id}'));
        final start = tester.getTopLeft(card).dy;
        expect(tester.getSize(strip).height, 0);
        await tester.tap(find.byTooltip('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final entering = tester.getSize(strip).height;
        final moved = tester.getTopLeft(card).dy;
        expect(entering, greaterThan(0));
        expect(moved, greaterThan(start));
        {
          await tester.tap(find.byTooltip('搜索'));
          await tester.pump();
          expect(tester.getSize(strip).height, closeTo(entering, .01));
          expect(tester.getTopLeft(card).dy, closeTo(moved, .01));
          await tester.pump(const Duration(milliseconds: 30));
          final reversing = tester.getSize(strip).height;
          expect(reversing, lessThan(entering));
          await tester.tap(find.byTooltip('搜索'));
          await tester.pump();
          expect(tester.getSize(strip).height, closeTo(reversing, .01));
        }
        await tester.pumpAndSettle();
        final full = tester.getSize(strip).height;
        final target = tester.getTopLeft(card).dy;
        {
          expect(entering, lessThan(full));
          expect(moved, lessThan(target));
        }
        await tester.enterText(find.byType(TextField), '课堂');
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsNothing);
        final result = find.descendant(
          of: find.byKey(const ValueKey('note-search-results')),
          matching: find.widgetWithText(ListTile, '课堂'),
        );
        expect(result, findsOneWidget);
        expect(card, findsNothing);
        final resultTop = tester.getTopLeft(result).dy;
        await tester.tap(find.byTooltip('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        {
          expect(tester.getSize(strip).height, inExclusiveRange(0, full));
          expect(
            tester.getTopLeft(result).dy,
            inExclusiveRange(resultTop - full, resultTop),
          );
          expect(
            resultTop - tester.getTopLeft(result).dy,
            closeTo(full - tester.getSize(strip).height, .01),
          );
          expect(
            tester
                .widget<EditableText>(find.byType(EditableText))
                .focusNode
                .hasFocus,
            isFalse,
          );
        }
        // Reverse before exit completes; the query stays synchronized.
        await tester.tap(find.byTooltip('搜索'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '课堂',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 30));
        await tester.tap(find.byTooltip('搜索'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
        {
          await tester.tap(find.byTooltip('搜索'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 40));
          await tester.runAsync(() async {
            final render =
                capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await render.toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final encoded = img.encodeJpg(
              img.Image.fromBytes(
                width: image.width,
                height: image.height,
                bytes: bytes.buffer,
                numChannels: 4,
              ),
              quality: 80,
            );
            final file = File(
              'artifacts/reports/verification/note-snapshots-ui/search-exit-$width.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(encoded);
            image.dispose();
          });
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
        await repo.close();
      });
    }
  }
}

import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  for (final width in [390.0, 1180.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'crop uses glass and preserves original bytes $width $brightness',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            await (FontLoader('NotoSansSC')..addFont(
                  loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
                ))
                .load();
          });
          final pixels = img.Image(width: 800, height: 400);
          img.fill(pixels, color: img.ColorRgb8(48, 116, 180));
          final bytes = Uint8List.fromList(img.encodePng(pixels));
          final original = List<int>.of(bytes);
          late BuildContext context;
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 44, bottom: 34),
                    textScaler: const TextScaler.linear(1.6),
                  ),
                  child: child!,
                ),
                home: Builder(
                  builder: (value) {
                    context = value;
                    return const Scaffold(body: SizedBox.expand());
                  },
                ),
              ),
            ),
          );
          var result = showCropDialog(context, bytes);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.byType(BackdropFilter), findsOneWidget);
          final rect = tester.getRect(find.byType(NoteGlassSurface));
          expect(rect.left, greaterThanOrEqualTo(16));
          expect(rect.right, lessThanOrEqualTo(width - 16));
          expect(rect.top, greaterThanOrEqualTo(68));
          expect(rect.bottom, lessThanOrEqualTo(844 - 58));
          expect(find.byType(RawImage), findsOneWidget);
          await tester.ensureVisible(find.text('1:1'));
          await tester.tap(find.text('1:1'));
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/library-reference/crop/$width-${brightness.name}.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              img.encodeJpg(img.decodePng(png)!, quality: 82),
            );
            image.dispose();
          });
          await tester.tap(find.text('应用裁剪'));
          await tester.pumpAndSettle();
          expect(await result, const Rect.fromLTWH(.25, 0, .5, 1));
          expect(bytes, orderedEquals(original));
          result = showCropDialog(context, bytes);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await tester.pumpAndSettle();
          await tester.tapAt(const Offset(4, 420));
          await tester.pumpAndSettle();
          expect(await result, isNull);
          expect(bytes, orderedEquals(original));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

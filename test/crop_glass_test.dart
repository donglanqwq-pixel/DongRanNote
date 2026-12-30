import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';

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
          tester.useView(Size(width, 844));
          await tester.runAsync(() => loadTestFonts([FixtureFont.sans]));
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
            await saveTestFrame(
              boundary,
              'artifacts/reports/verification/library-reference/crop/$width-${brightness.name}.jpg',
              jpegQuality: 82,
            );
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

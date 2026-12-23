import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final dark in [false, true]) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('selection extent $dark $width', (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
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
        final empty = await repo.createNotebook('选择边界');
        final note = empty.copyWith(
          pages: [
            empty.pages.first.copyWith(
              objects: [
                createInkStroke(
                  [
                    for (var i = 0; i <= 20; i++)
                      InkPoint(
                        110 + i * 10,
                        180 + i % 3 * 8,
                        pressure: .12,
                        time: i / 100,
                      ),
                  ],
                  const BrushPreset(kind: BrushKind.brush, width: 18),
                  id: 'brush',
                ),
                createInkStroke(
                  [
                    for (var i = 0; i <= 20; i++)
                      InkPoint(
                        110 + i * 10,
                        230 + i % 3 * 8,
                        pressure: .12,
                        time: i / 100,
                      ),
                  ],
                  const BrushPreset(kind: BrushKind.pencil, width: 18),
                  id: 'pencil',
                ),
              ],
            ),
          ],
        );
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
              home: EditorScreen(repository: repo, notebook: note),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        editor.selectIds(['brush', 'pencil']);
        await tester.pumpAndSettle();
        final first = editor.selectionBounds!;
        editor.beginTransaction('移动');
        editor.moveSelectionAcrossPages(const Offset(24, 30));
        await tester.pump();
        expect(
          (editor.selectionBounds!.center - first.center - const Offset(24, 30))
              .distance,
          lessThan(1e-9),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final bitmap = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: data.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final output = File(
            'artifacts/reports/verification/ink-motion-20261123/selection-${dark ? 'dark' : 'light'}-${width.toInt()}.jpg',
          );
          await output.parent.create(recursive: true);
          await output.writeAsBytes(
            Uint8List.fromList(img.encodeJpg(bitmap, quality: 78)),
          );
          image.dispose();
        });
        editor.cancelTransaction();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
}

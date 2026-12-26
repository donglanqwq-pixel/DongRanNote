import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    for (final entry in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(loadFontFixture(entry.value))).load();
    }
  });
  for (final (width, brightness, scale) in [
    (1180.0, Brightness.light, 1.0),
    (1024.0, Brightness.dark, 1.0),
    (390.0, Brightness.dark, 1.6),
  ]) {
    testWidgets(
      'selection label clears end cap and hidden actions collapse $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = Notebook(
          id: 'selection',
          title: '课堂笔记',
          pages: [
            NotePage(
              id: 'page',
              objects: [
                for (var i = 0; i < 6; i++)
                  NoteObject(
                    id: 'ink-$i',
                    type: ObjectType.ink,
                    position: Offset(80 + i % 3 * 40.0, 220 + i ~/ 3 * 45.0),
                    width: 50,
                    height: 25,
                    points: const [InkPoint(0, 0), InkPoint(50, 25)],
                  ),
              ],
            ),
          ],
        );
        await repo.saveNotebook(note);
        final boundary = GlobalKey();
        try {
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness)
                    .copyWith(platform: TargetPlatform.iOS),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 32, bottom: 24),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: child!,
                ),
                home: EditorScreen(repository: repo, notebook: note),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
          canvas.editor.selectIds(note.pages.first.objects.map((o) => o.id));
          await tester.pumpAndSettle();
          final bar = find.byKey(const ValueKey('selection-toolbar-surface'));
          final rect = tester.getRect(bar);
          final label = tester.getRect(find.text('已选 6'));
          expect(label.left - rect.left, closeTo(28, .1));
          expect(label.left, greaterThan(rect.left + rect.height / 2));
          final remove = tester.getRect(find.byTooltip('删除选区'));
          final arrange = tester.getRect(find.byTooltip('排列与对齐'));
          expect(
            arrange.center.dx - remove.center.dx,
            closeTo(44, .1),
            reason: 'hidden text/image/property controls occupy no slots',
          );
          expect(find.byTooltip('对象属性').hitTestable(), findsNothing);
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final output = img.Image.fromBytes(
                width: image.width,
                height: image.height,
                bytes: data!.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final dir = Directory(
                'artifacts/reports/verification/selection-compact-20261123',
              );
              await dir.create(recursive: true);
              await File('${dir.path}/$width-${brightness.name}.jpg')
                  .writeAsBytes(img.encodeJpg(output, quality: 84));
            } finally {
              image.dispose();
            }
          });
          canvas.editor.selectIds(['ink-0']);
          await tester.pumpAndSettle();
          expect(find.byTooltip('排列与对齐').hitTestable(), findsNothing);
          if (width == 390) {
            await tester.drag(bar, const Offset(-120, 0));
            await tester.pumpAndSettle();
          }
          expect(find.byTooltip('对象属性').hitTestable(), findsOneWidget);
          expect(find.byTooltip('排列与对齐').hitTestable(), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        }
      },
    );
  }
}

import 'support/font_fixtures.dart';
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

void main() {
  for (final theme in ['light', 'dark']) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('Pencil selection retains commands $theme $width', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          for (final font in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
            'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
          }.entries) {
            await (FontLoader(
              font.key,
            )..addFont(loadFontFixture(font.value))).load();
          }
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': theme});
        final note = Notebook(
          id: 'selection-style',
          title: '选区样式',
          pages: [
            NotePage(
              id: 'page',
              objects: [
                for (var i = 0; i < 3; i++)
                  NoteObject(
                    id: 'shape-$i',
                    type: ObjectType.shape,
                    shape: ShapeKind.rectangle,
                    position: Offset(90 + i * 90, 300),
                    width: 70,
                    height: 70,
                    color: 0xff2a2b31,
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
        await tester.tap(find.text(note.title));
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        canvas.editor.selectIds(['shape-0', 'shape-1', 'shape-2']);
        await tester.pumpAndSettle();
        expect(find.text('已选 3'), findsOneWidget);
        expect(canvas.editor.selectedObjects.length, 3);
        final surface = tester.getRect(
          find.byKey(const ValueKey('selection-toolbar-surface')),
        );
        expect(surface.left, greaterThanOrEqualTo(12));
        expect(surface.right, lessThanOrEqualTo(width - 12));
        expect(surface.height, 48);
        if (width > 570) {
          expect(surface.width, lessThan(570));
        }
        Future<void> capture(String stage) => tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/pencil/selection/$theme-${width.toInt()}-$stage.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        await capture('selected');
        await tester.ensureVisible(find.byTooltip('排列与对齐'));
        await tester.tap(find.byTooltip('排列与对齐'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('左对齐').hitTestable(), findsOneWidget);
        expect(find.byTooltip('剪切').hitTestable(), findsOneWidget);
        expect(find.byTooltip('置于顶层').hitTestable(), findsOneWidget);
        expect(find.byTooltip('水平等间距').hitTestable(), findsOneWidget);
        await capture('commands');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(canvas.editor.selectedObjects.length, 3);
        expect(canvas.editor.page.objects.length, 3);
        final positions = [
          for (final object in canvas.editor.selectedObjects) object.position,
        ];
        await tester.tap(find.byTooltip('排列与对齐'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('左对齐'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('左对齐'), findsNothing);
        final alignedX = canvas.editor.selectedObjects.first.position.dx;
        for (final object in canvas.editor.selectedObjects) {
          expect(object.position.dx, closeTo(alignedX, 1e-9));
        }
        canvas.editor.undo();
        await tester.pumpAndSettle();
        expect(
          canvas.editor.selectedObjects
              .map((object) => object.position)
              .toList(),
          positions,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
}

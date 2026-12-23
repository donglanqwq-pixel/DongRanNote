import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';

void main() {
  testWidgets(
    'tablet editor paints Chinese text and full controls without layout errors',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1060);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = Notebook(
        id: 'visual-note',
        title: '物理课堂 · 运动与能量',
        pages: [
          NotePage(
            id: 'visual-page',
            bookmarked: true,
            background: const PageBackground(
              kind: BackgroundKind.dots,
              color: 0xfffffdf7,
            ),
            objects: [
              NoteObject(
                id: 'heading',
                type: ObjectType.text,
                position: const Offset(55, 50),
                width: 490,
                height: 60,
                fontSize: 30,
                bold: true,
                color: 0xff59545e,
                text: '运动与能量',
              ),
              NoteObject(
                id: 'body',
                type: ObjectType.text,
                position: const Offset(55, 125),
                width: 475,
                height: 170,
                fontSize: 20,
                text: '把复杂的问题拆成可以理解的步骤。\n\n观察 → 建模 → 推导 → 验证\n能量守恒是连接这些步骤的线索。',
              ),
              NoteObject(
                id: 'frame',
                type: ObjectType.shape,
                shape: ShapeKind.rectangle,
                position: const Offset(55, 340),
                width: 475,
                height: 165,
                color: 0xffa59aaa,
                fillColor: 0xffefebf1,
                strokeWidth: 2,
              ),
              NoteObject(
                id: 'formula',
                type: ObjectType.text,
                position: const Offset(80, 375),
                width: 430,
                height: 95,
                fontSize: 24,
                color: 0xff59545e,
                text: '动能 E = ½mv²\n每一次推导，都留下思考的痕迹。',
              ),
            ],
          ),
          NotePage(
            id: 'visual-page-two',
            background: const PageBackground(kind: BackgroundKind.grid),
          ),
        ],
      );
      await repo.saveNotebook(note);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(note.title));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note-canvas')), findsOneWidget);
      expect(find.byTooltip('更多工具'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('note-canvas'))),
        const Size(1440, 1060),
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          expect(image.width, 1440);
          expect(image.height, 1060);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final output = File('artifacts/reports/verification/ui-tablet.png');
          await output.parent.create(recursive: true);
          await output.writeAsBytes(data!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
}

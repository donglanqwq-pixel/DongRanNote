import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a lasso tap picks just the front object even in a group', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = Notebook(
      id: 'fixture',
      title: '选区与文本框',
      pages: [
        NotePage(
          id: 'page',
          objects: [
            NoteObject(
              id: 'back',
              type: ObjectType.text,
              position: const Offset(100, 245),
              width: 155,
              height: 90,
              text: 'Behind',
            ),
            NoteObject(
              id: 'front',
              groupId: 'group',
              type: ObjectType.text,
              position: const Offset(140, 265),
              width: 125,
              height: 62,
              text: 'Readable text wraps in its container.',
            ),
            NoteObject(
              id: 'peer',
              groupId: 'group',
              type: ObjectType.text,
              position: const Offset(420, 210),
              width: 68,
              height: 52,
              text: 'Grouped peer',
            ),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
    final editor = state.widget.editor;
    state.coordinator.selectPencilTool(InputTool.lasso);
    state.coordinator.selectFingerTool(InputTool.lasso);
    final point = state.pageToScreen(const Offset(175, 295));
    for (final kind in [
      ui.PointerDeviceKind.touch,
      ui.PointerDeviceKind.mouse,
      ui.PointerDeviceKind.stylus,
    ]) {
      // Exercise a tap inside the existing selection frame, not just the
      // trivial case where no selection exists yet.
      editor.selectIds(['back', 'front']);
      await tester.pumpAndSettle();
      expect(find.byTooltip('排列与对齐'), findsOneWidget);
      await tester.tapAt(point, kind: kind);
      await tester.pumpAndSettle();
      expect(editor.selectedObjects.map((o) => o.id), [
        'front',
      ], reason: '$kind');
      expect(find.byTooltip('排列与对齐'), findsNothing);
    }
    final start = editor.selectedObjects.single;
    final right = objectToPage(start, Offset(start.width, start.height / 2));
    final startX = state.pageToScreen(right);
    final gesture = await tester.startGesture(
      startX,
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.moveTo(state.pageToScreen(right + const Offset(55, 20)));
    await gesture.up();
    await tester.pumpAndSettle();
    final wider = editor.selectedObjects.single;
    expect(wider.width, closeTo(start.width + 55, .01));
    expect(wider.height, start.height);
    expect(wider.position, start.position);
    expect(wider.fontSize, start.fontSize);
    expect(wider.scaleX, start.scaleX);

    final corner = objectToPage(wider, Offset(wider.width, wider.height));
    final drag = await tester.startGesture(state.pageToScreen(corner));
    await drag.moveTo(state.pageToScreen(corner + const Offset(-32, 27)));
    await drag.up();
    await tester.pumpAndSettle();
    final resized = editor.selectedObjects.single;
    expect(resized.width, closeTo(wider.width - 32, .01));
    expect(resized.height, closeTo(wider.height + 27, .01));
    expect(resized.position, wider.position);
    expect(resized.fontSize, wider.fontSize);
    editor.undo();
    await tester.pumpAndSettle();
    expect(editor.selectedObjects.single.toJson(), wider.toJson());
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('glass already samples the backdrop in its intermediate frames', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final capture = GlobalKey();
    late StateSetter change;
    var reveal = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.dark),
        home: RepaintBoundary(
          key: capture,
          child: StatefulBuilder(
            builder: (context, setState) {
              change = setState;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < 65; i++)
                        Expanded(
                          child: ColoredBox(
                            color: i.isEven ? Colors.black : Colors.white,
                          ),
                        ),
                    ],
                  ),
                  Positioned(
                    left: 18,
                    top: 20,
                    width: 340,
                    bottom: 20,
                    child: NoteGlassSurface(
                      reveal: reveal,
                      materialColor: Colors.transparent,
                      borderColor: Colors.transparent,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    Future<int> contrast(String label) => tester
        .runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer;
            final pixels = img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: bytes,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            final output = File(
              'artifacts/reports/verification/workspace-motion/glass-$label.jpg',
            );
            await output.parent.create(recursive: true);
            await output.writeAsBytes(img.encodeJpg(pixels, quality: 85));
            return (pixels.getPixel(177, 170).r - pixels.getPixel(183, 170).r)
                .abs()
                .round();
          } finally {
            image.dispose();
          }
        })
        .then((value) => value!);
    final before = await contrast('before');
    change(() => reveal = .07);
    await tester.pump();
    final middle = await contrast('half');
    change(() => reveal = 1);
    await tester.pump();
    final after = await contrast('full');
    expect(before, greaterThan(245));
    expect(middle, inInclusiveRange(85, 170));
    expect(after, lessThan(10));
  });
}

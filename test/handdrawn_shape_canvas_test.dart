import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

List<Offset> _path(ShapeKind kind) => switch (kind) {
  ShapeKind.line => [
    for (var i = 0; i <= 48; i++)
      Offset(70 + i * 4.0, 120 + 14 * math.sin(math.pi * i / 48)),
  ],
  ShapeKind.circle || ShapeKind.ellipse => [
    for (var i = 0; i <= 100; i++)
      () {
        final a = 2 * math.pi * i / 100;
        final r = 1 + .06 * math.sin(5 * a);
        return Offset(
          200 + 70 * r * math.cos(a),
          180 + (kind == ShapeKind.circle ? 70 : 40) * r * math.sin(a),
        );
      }(),
  ],
  _ => [
    for (final (a, b)
        in (kind == ShapeKind.triangle
            ? const [
                (Offset(160, 60), Offset(250, 210)),
                (Offset(250, 210), Offset(70, 210)),
                (Offset(70, 210), Offset(160, 60)),
              ]
            : const [
                (Offset(70, 70), Offset(250, 70)),
                (Offset(250, 70), Offset(250, 190)),
                (Offset(250, 190), Offset(70, 190)),
                (Offset(70, 190), Offset(70, 70)),
              ]))
      for (var i = 0; i <= 24; i++)
        Offset.lerp(a, b, i / 24)! +
            Offset(-(b - a).dy, (b - a).dx) /
                (b - a).distance *
                (4 * math.sin(math.pi * i / 24)),
  ],
};

void main() {
  for (final (kind, held, smart) in [
    for (final kind in [
      ShapeKind.line,
      ShapeKind.rectangle,
      ShapeKind.circle,
      ShapeKind.ellipse,
      ShapeKind.triangle,
    ])
      for (final held in [false, true]) (kind, held, false),
    for (final kind in [
      ShapeKind.line,
      ShapeKind.rectangle,
      ShapeKind.circle,
      ShapeKind.ellipse,
      ShapeKind.triangle,
    ])
      (kind, true, true),
  ]) {
    testWidgets(
      'hand-drawn $kind held=$held smart=$smart follows canvas hold and undo',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final target = NoteObject(
          id: 'protected-under-hold',
          type: ObjectType.ink,
          position: Offset(60, kind == ShapeKind.line ? 130 : 180),
          points: const [InkPoint(0, 0), InkPoint(220, 0)],
        );
        final editor = EditorController(
          Notebook.blank(width: 400, height: 400).copyWith(
            pages: [
              NotePage(
                id: 'page',
                width: 400,
                height: 400,
                objects: smart ? [target] : [],
              ),
            ],
          ),
        );
        final recognizer = smart
            ? ScribbleEraseRecognizer.load(
                File('assets/models/scribble_intent_v2.json')
                    .readAsStringSync(),
              )
            : null;
        final media = MediaService(repo);
        final viewport = ViewportController();
        final key = GlobalKey<NoteCanvasState>();
        final coordinator = InteractionCoordinator(
          viewport: viewport,
          onAction: (action) => key.currentState?.handleAction(action),
          isSelectedHit: (point) =>
              key.currentState?.selectedHit(point) ?? false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 500,
                child: NoteCanvas(
                  key: key,
                  editor: editor,
                  media: media,
                  recognizer: recognizer,
                  viewport: viewport,
                  coordinator: coordinator,
                  brush: const BrushPreset(
                    color: 0xff356ba0,
                    width: 4,
                    opacity: .7,
                  ),
                  settings: {'shapeAssist': true, 'smartErase': smart},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
        await tester.pump();
        final path = _path(kind);
        final pencil = await tester.startGesture(
          path.first,
          pointer: 10,
          kind: PointerDeviceKind.stylus,
        );
        var time = 0;
        for (final point in path.skip(1)) {
          time += 8;
          await pencil.moveTo(point, timeStamp: Duration(milliseconds: time));
        }
        if (held) {
          // Real move events while remaining inside the allowed tip region.
          final extendedLineHold = smart && kind == ShapeKind.line;
          final radius = extendedLineHold ? 5.0 : 3.0;
          for (var i = 1; i <= (extendedLineHold ? 200 : 30); i++) {
            time += 8;
            await pencil.moveTo(
              path.last +
                  Offset(
                    radius * math.sin(i * math.pi / 5),
                    radius * (1 - math.cos(i * math.pi / 5)),
                  ),
              timeStamp: Duration(milliseconds: time),
            );
          }
          await tester.pump(const Duration(milliseconds: 450));
        }
        expect(editor.page.objects, hasLength(smart ? 1 : 0));
        await pencil.up(
          timeStamp: Duration(milliseconds: time + (held ? 500 : 1)),
        );
        await tester.pumpAndSettle();
        if (smart) {
          expect(
            editor.page.objects,
            hasLength(2),
            reason: 'explicit shape hold must not erase existing ink',
          );
          expect(editor.page.objects.first.id, target.id);
        }
        final result = editor.page.objects.last;
        expect(result.type, held ? ObjectType.shape : ObjectType.ink);
        expect(result.color, 0xff356ba0);
        expect(result.opacity, .7);
        if (held) {
          expect(result.shape, kind);
          editor.undo();
          expect(editor.page.objects.last.type, ObjectType.ink);
          expect(
            editor.page.objects.last.points.length,
            greaterThanOrEqualTo(path.length),
          );
          editor.redo();
          expect(editor.page.objects.last.shape, kind);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        coordinator.dispose();
        viewport.dispose();
        editor.dispose();
        media.dispose();
        await repo.close();
      },
    );
  }
}

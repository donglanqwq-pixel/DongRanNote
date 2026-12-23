import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

({
  List<NoteObject> targets,
  NoteObject anchor,
  NoteObject outside,
  List<Offset> sweep,
})
rowFixture({int samples = 110, Offset shift = Offset.zero, double scale = 1}) {
  NoteObject line(String id, double x, double top, double bottom) => NoteObject(
    id: id,
    type: ObjectType.ink,
    position: Offset(x, top) * scale + shift,
    width: .01 * scale,
    height: (bottom - top) * scale,
    strokeWidth: scale,
    smoothing: 0,
    points: [
      for (var i = 0; i < samples; i++)
        InkPoint(0, (bottom - top) * scale * i / (samples - 1)),
    ],
  );
  return (
    targets: [
      for (var i = 0; i < 9; i++) line('member-$i', 120 + 20.0 * i, 75, 125),
    ],
    anchor: line('anchor', 110, 94, 106),
    outside: line('outside', 380, 75, 125),
    sweep: [
      for (var i = 0; i <= 32; i++)
        Offset(
                  200 + 150 * math.cos(i * math.pi / 16),
                  100 + 15 * math.sin(i * math.pi / 16),
                ) *
                scale +
            shift,
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dense row uses the same vertical ownership within its original budget',
    () {
      for (final samples in [2, 110, 180]) {
        final f = rowFixture(samples: samples);
        for (final source in [
          [f.anchor, ...f.targets, f.outside],
          [f.outside, ...f.targets.reversed, f.anchor],
        ]) {
          final before = jsonEncode([for (final o in source) o.toJson()]);
          final result = eraseScribbleInk(source, f.sweep);
          expect(result.aborted, false);
          expect(result.objects, [same(f.outside)]);
          expect(jsonEncode([for (final o in source) o.toJson()]), before);
        }
      }
    },
  );

  test('row proof follows translated scaled and reversed geometry', () {
    for (final scale in [.5, 2.0]) {
      final f = rowFixture(scale: scale, shift: const Offset(70, 120));
      final result = eraseScribbleInk([
        f.outside,
        ...f.targets.reversed,
        f.anchor,
      ], f.sweep.reversed.toList());
      expect(result.aborted, false);
      expect(result.objects, [same(f.outside)]);
    }
  });

  test('completed dense row remains one undo and redo operation', () {
    final f = rowFixture();
    final objects = [f.anchor, ...f.targets, f.outside];
    final editor = EditorController(
      Notebook(
        id: 'row-budget',
        title: 'row-budget',
        pages: [NotePage(id: 'page', objects: objects)],
      ),
    );
    addTearDown(editor.dispose);
    expect(editor.eraseScribble(f.sweep), true);
    expect(editor.page.objects, [same(f.outside)]);
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.page.objects, objects);
    editor.redo();
    expect(editor.page.objects, [same(f.outside)]);
  });

  test('proof work exhaustion discards the whole optional row batch', () {
    final f = rowFixture(samples: 2200);
    final result = eraseScribbleInk([
      f.anchor,
      ...f.targets,
      f.outside,
    ], f.sweep);
    expect(result.aborted, false);
    expect(result.objects, contains(same(f.outside)));
    expect(result.objects.any((o) => o.id == f.anchor.id), false);
    for (final target in f.targets) {
      expect(result.objects.any((o) => o.id == target.id), true);
    }
  });
}

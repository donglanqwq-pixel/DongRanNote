import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

const area = [Offset(20, 20), Offset(80, 20), Offset(80, 80), Offset(20, 80)];
NoteObject stroke(List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
    smoothing: 0,
  ),
  id: 'connected',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('cleanup budget includes new cut endpoints', () {
    final polygon = [
      for (var i = 0; i < 128; i++)
        Offset(
          50 + 30 * math.cos(i * 2 * math.pi / 128),
          50 + 30 * math.sin(i * 2 * math.pi / 128),
        ),
    ];
    final ink = stroke([
      const Offset(30, 50),
      for (var i = 0; i < 152; i++) Offset(i.isEven ? 79.9 : 80.1, 50),
      const Offset(110, 50),
    ]);
    final result = eraseScribbleInk([ink], polygon);
    expect(result.aborted, isFalse);
    expect(result.objects.length, 76);
  });
  test(
    'remove only a nib-sized island between two cuts, keeping the real end',
    () {
      final ink = stroke(const [
        Offset(30, 40),
        Offset(80.2, 40),
        Offset(80.2, 40.2),
        Offset(30, 40.2),
        Offset(30, 60),
        Offset(110, 60),
      ]);
      final result = eraseScribbleInk([ink], area);
      expect(result.objects.length, 1);
      expect(
        result.objects.single.points.last.x + result.objects.single.position.dx,
        closeTo(110, 1e-6),
      );
    },
  );
  test('even a tiny original outside endpoint is retained', () {
    final ink = stroke(const [
      Offset(80.2, 40),
      Offset(30, 40),
      Offset(30, 60),
      Offset(110, 60),
    ]);
    final result = eraseScribbleInk([ink], area);
    expect(result.objects.length, 2);
    expect(
      result.objects.first.points.first.x + result.objects.first.position.dx,
      closeTo(80.2, 1e-6),
    );
  });
  test('a substantial outside excursion is retained between cuts', () {
    final ink = stroke(const [
      Offset(30, 40),
      Offset(82, 40),
      Offset(82, 43),
      Offset(30, 43),
      Offset(30, 60),
      Offset(110, 60),
    ]);
    expect(eraseScribbleInk([ink], area).objects.length, 2);
  });
  test('cleanup belongs to the same reversible edit', () {
    final ink = stroke(const [
      Offset(30, 40),
      Offset(80.2, 40),
      Offset(80.2, 40.2),
      Offset(30, 40.2),
      Offset(30, 60),
      Offset(110, 60),
    ]);
    final editor = EditorController(
      Notebook(
        id: 'cleanup',
        title: 'cleanup',
        pages: [
          NotePage(id: 'p', objects: [ink]),
        ],
      ),
    );
    addTearDown(editor.dispose);
    expect(editor.eraseScribble(area), isTrue);
    expect(editor.page.objects.length, 1);
    final after = editor.page.objects.single.toJson();
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.page.objects, [ink]);
    editor.redo();
    expect(editor.page.objects.single.toJson(), after);
  });
}

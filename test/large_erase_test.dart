import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';

import 'support/erase_reference.dart' as old;

NoteObject stroke(String id, int count, {Offset shift = Offset.zero}) =>
    createInkStroke(
      [
        for (var i = 0; i < count; i++)
          InkPoint(
            shift.dx + i * 0.1,
            shift.dy + math.sin(i * 0.15) * 3,
            pressure: 0.5 + (i % 5) * 0.1,
            time: i.toDouble(),
          ),
      ],
      const BrushPreset(),
      id: id,
    );

List<Map<String, dynamic>> canonical(List<NoteObject> values) => [
  for (final object in values) object.toJson()..remove('id'),
];

void main() {
  test('local splits, deletion and undo keep the page index in sync', () {
    final page = NotePage(id: 'page', objects: [
      for (var i = 0; i < 5; i++)
        createInkStroke(
          [InkPoint(0, i * 40.0), InkPoint(24, i * 40.0)],
          const BrushPreset(width: 1),
          id: 'row$i',
        ),
    ]);
    final editor = EditorController(Notebook(id: 'book', title: '', pages: [page]));
    addTearDown(editor.dispose);
    void checkIndex() {
      final reference = SpatialIndex()..rebuild(editor.page.objects);
      expect(editor.spatialIndex.length, reference.length);
      for (var y = -5; y <= 165; y += 5) {
        for (var x = -2; x <= 26; x += 2) {
          final region = Rect.fromLTWH(x.toDouble(), y.toDouble(), 2, 4);
          expect(editor.spatialIndex.query(region), reference.query(region));
        }
      }
    }
    expect(editor.erase([const Offset(12, 70), const Offset(12, 90)], radius: 1), isTrue);
    expect(editor.page.objects.length, 6);
    checkIndex();
    expect(editor.erase([const Offset(1, 80)], radius: 5, wholeStroke: true), isTrue);
    checkIndex();
    editor.undo();
    checkIndex();
    editor.undo();
    expect(editor.page.objects, orderedEquals(page.objects));
    checkIndex();
  });

  test('fast paths match frozen clipping on partial, full, transformed and locked ink', () {
    final random = math.Random(41);
    for (var trial = 0; trial < 100; trial++) {
      final object = stroke('ink', 80).copyWith(
        rotation: random.nextDouble() * 6,
        scaleX: trial.isEven ? -1.4 : 1.2,
        scaleY: 0.7,
        locked: trial % 11 == 0,
      );
      final path = [
        for (var i = 0; i < 3; i++)
          Offset(random.nextDouble() * 70 - 30, random.nextDouble() * 70 - 30),
      ];
      for (final whole in [false, true]) {
        final radius = trial.isEven ? 60.0 : 1.0;
        final actual = eraseInkObjects(
          [object],
          path,
          radius: radius,
          wholeStroke: whole,
        );
        final expected = old.eraseReference(
          [object],
          path,
          radius: radius,
          wholeStroke: whole,
        );
        expect(actual.changed, expected.changed);
        expect(actual.affectedStrokes, expected.affectedStrokes);
        expect(canonical(actual.objects), canonical(expected.objects));
      }
    }
  });

  test(
    'bounding corners cannot mistake a hole between capsules for coverage',
    () {
      final object = stroke('ink', 200);
      final path = [
        const Offset(0, -10),
        const Offset(0, 10),
        const Offset(20, 10),
      ];
      final expected = old.eraseReference([object], path, radius: 2);
      final actual = eraseInkObjects([object], path, radius: 2);
      expect(actual.objects, isNotEmpty);
      expect(canonical(actual.objects), canonical(expected.objects));
    },
  );

  test('large multi-page erase is one undoable transaction and cancellation restores', () {
    final objects = [for (var i = 0; i < 100; i++) stroke('ink$i', 100)];
    final notebook = Notebook.blank().copyWith(
      pages: [
        NotePage(id: 'a', objects: objects),
        NotePage(
          id: 'b',
          objects: objects.map((o) => o.copyWith(id: '${o.id}b')).toList(),
        ),
      ],
    );
    final editor = EditorController(notebook);
    final paths = {
      0: [
        [Offset.zero],
      ],
      1: [
        [Offset.zero],
      ],
    };
    editor.beginTransaction();
    editor.eraseAcrossPages(paths, radius: 100);
    expect(editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
    editor.cancelTransaction();
    expect(editor.notebook.toJson(), notebook.toJson());
    editor.beginTransaction();
    editor.eraseAcrossPages(paths, radius: 100);
    editor.commitTransaction();
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.toJson(), notebook.toJson());
    editor.redo();
    expect(editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
    editor.dispose();
  });

  test('dense broad erasure benchmark and exact result', () {
    final objects = [for (var i = 0; i < 400; i++) stroke('ink$i', 1000)];
    const path = [Offset(-10, 0), Offset(110, 0)];
    for (final whole in [false, true]) {
      final watch = Stopwatch()..start();
      final expected = old.eraseReference(
        objects,
        path,
        radius: 20,
        wholeStroke: whole,
      );
      final oldUs = watch.elapsedMicroseconds;
      watch.reset();
      final actual = eraseInkObjects(
        objects,
        path,
        radius: 20,
        wholeStroke: whole,
      );
      final newUs = watch.elapsedMicroseconds;
      watch.stop();
      expect(actual.objects, isEmpty);
      expect(expected.objects, isEmpty);
      expect(actual.affectedStrokes, expected.affectedStrokes);
      // Informational only: timing is machine-dependent, never a flaky gate.
      // ignore: avoid_print
      print('400 x 1000 samples whole=$whole: old=$oldUs us new=$newUs us');
    }
  });
}

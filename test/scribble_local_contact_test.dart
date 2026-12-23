import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _stroke(String id, List<Offset> points) => createInkStroke(
  [
    for (var i = 0; i < points.length; i++)
      InkPoint(points[i].dx, points[i].dy, time: i * 16),
  ],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
  ),
  id: id,
);

List<Offset> _trace() =>
    List.generate(15, (i) => Offset(i.isEven ? 35 : 70, 36 + i * 2.0));
NoteObject _word() => _stroke('word', const [
  Offset(40, 45),
  Offset(60, 45),
  Offset(60, 100),
  Offset(100, 100),
]);
bool _painted(List<NoteObject> ink, Offset p) =>
    ink.any((o) => buildInkOutline(o).contains(pageToObject(o, p)));
List<String> _geometry(List<NoteObject> ink) =>
    [for (final o in ink) jsonEncode(o.toJson()..remove('id'))]..sort();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('direct interior contact clips a short connected word and keeps its remote end', () {
    final word = _word();
    final before = jsonEncode(word.toJson());
    final result = eraseScribbleInk([word], _trace());
    expect(result.changed, isTrue);
    expect(_painted(result.objects, const Offset(50, 45)), isFalse);
    expect(_painted(result.objects, const Offset(90, 100)), isTrue);
    expect(jsonEncode(word.toJson()), before);
  });

  test('a grazed neighbor tip and nearby outside ink remain untouched', () {
    final word = _word();
    final tip = _stroke('tip', const [Offset(69, 50), Offset(105, 50)]);
    final neighbor = _stroke('outside', const [Offset(75, 38), Offset(75, 70)]);
    final result = eraseScribbleInk([word, tip, neighbor], _trace());
    expect(result.changed, isTrue);
    expect(result.objects.any((o) => identical(o, tip)), isTrue);
    expect(result.objects.any((o) => identical(o, neighbor)), isTrue);
    expect(_painted(result.objects, const Offset(69.5, 50)), isTrue);
    expect(_painted(result.objects, const Offset(90, 100)), isTrue);
  });

  test('direct contact does not change whole-word deletion into a bounding-box hit', () {
    final object = _stroke('boundary-only', const [
      Offset(0, 0),
      Offset(100, 0),
      Offset(100, 100),
      Offset(0, 100),
      Offset(0, 0),
      Offset(100, 100),
    ]);
    final path = [
      for (var i = 0; i < 3; i++) ...const [
        Offset(20, 20),
        Offset(80, 20),
        Offset(80, 80),
        Offset(20, 80),
        Offset(20, 20),
      ],
    ];
    final result = eraseScribbleInk([object], path);
    expect(result.changed, isFalse);
    expect(identical(result.objects.single, object), isTrue);
  });

  test('index and reverse order retain the same local geometry', () {
    final objects = [
      _word(),
      _stroke('outside', const [Offset(75, 38), Offset(75, 70)]),
    ];
    final result = eraseScribbleInk(objects, _trace());
    final reversed = objects.reversed.toList();
    final indexed = eraseScribbleInk(
      reversed,
      _trace(),
      index: SpatialIndex()..rebuild(reversed),
    );
    expect(_geometry(result.objects), _geometry(indexed.objects));
  });

  test('continuous contact does not depend on extra collinear samples', () {
    final sparse = _stroke('sparse', const [
      Offset(20, 45),
      Offset(80, 45),
      Offset(80, 90),
      Offset(100, 90),
    ]).copyWith(smoothing: 0);
    final dense = _stroke('dense', const [
      Offset(20, 45),
      Offset(40, 45),
      Offset(60, 45),
      Offset(80, 45),
      Offset(80, 90),
      Offset(100, 90),
    ]).copyWith(smoothing: 0);
    for (final object in [sparse, dense]) {
      final result = eraseScribbleInk([object], _trace());
      expect(result.changed, isTrue);
      expect(_painted(result.objects, const Offset(50, 45)), isFalse);
      expect(_painted(result.objects, const Offset(95, 90)), isTrue);
    }
  });

  test('budget exhaustion drops only extra local clipping, not existing whole ownership', () {
    final word = _word(), dot = _stroke('owned-dot', const [Offset(50, 55)]);
    final expensive = [
      for (var i = 0; i < 5000; i++) ...const [
        Offset(35, 36),
        Offset(70, 36),
        Offset(70, 64),
        Offset(35, 64),
        Offset(35, 36),
      ],
      ..._trace(),
    ];
    for (final objects in [
      [word, dot],
      [dot, word],
    ]) {
      final result = eraseScribbleInk(objects, expensive);
      expect(result.objects, [word]);
      expect(identical(result.objects.single, word), isTrue);
      expect(result.affectedStrokes, 1);
    }
  });

  test(
    'local contact is one undoable transaction with original samples intact',
    () {
      final word = _word();
      final editor = EditorController(
        Notebook(
          id: 'local',
          title: 'Local',
          pages: [
            NotePage(id: 'p', objects: [word]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      editor.eraseScribble(_trace());
      expect(editor.undoCount, 1);
      expect(_painted(editor.page.objects, const Offset(50, 45)), isFalse);
      expect(_painted(editor.page.objects, const Offset(90, 100)), isTrue);
      editor.undo();
      expect(identical(editor.page.objects.single, word), isTrue);
      editor.redo();
      expect(_painted(editor.page.objects, const Offset(50, 45)), isFalse);
    },
  );
}

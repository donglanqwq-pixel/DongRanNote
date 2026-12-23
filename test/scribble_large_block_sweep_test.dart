import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _line(String id, List<Offset> points, {double width = 4}) =>
    createInkStroke(
      [
        for (final (index, point) in points.indexed)
          InkPoint(point.dx, point.dy, time: index * 15),
      ],
      BrushPreset(kind: BrushKind.ballpoint, width: width, smoothing: 0),
      id: id,
    );

const _broadSweep = [
  Offset(24, 72),
  Offset(242, 75),
  Offset(246, 78),
  Offset(20, 90),
  Offset(17, 96),
  Offset(248, 109),
  Offset(245, 114),
  Offset(18, 134),
  Offset(21, 140),
  Offset(245, 166),
  Offset(242, 182),
  Offset(20, 193),
];

List<NoteObject> _bodyRows() => [
  for (final y in [82.0, 124.0, 157.0])
    for (final x in [100.0, 145.0, 190.0])
      _line('row-$x-$y', [Offset(x, y), Offset(x + 9, y + 20)]),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a swept row majority cannot own an untouched suffix outside its reach',
    () {
      final targets = [
        for (var x = 20.0; x <= 265; x += 35)
          _line('target-$x', [
            Offset(x, 19),
            Offset(x + 8, 25),
            Offset(x, 33),
          ], width: 1),
      ];
      final suffix = _line('suffix', const [
        Offset(290, 19),
        Offset(298, 25),
        Offset(290, 33),
      ], width: 1);
      final trace = [
        for (var i = 0; i < 10; i++) Offset(i.isEven ? 0 : 280, 14 + i * 3.0),
      ];
      for (final objects in [
        [...targets, suffix],
        [suffix, ...targets.reversed],
      ]) {
        final result = eraseScribbleInk(objects, trace);
        expect(result.aborted, isFalse);
        expect(result.changed, isTrue);
        expect(result.objects, contains(same(suffix)));
        expect(result.affectedStrokes, targets.length);
      }
    },
  );

  test('dense unrelated ink does not abort the same local block sweep', () {
    final rows = _bodyRows();
    final far = NoteObject(
      id: 'unrelated-heavy',
      type: ObjectType.ink,
      position: const Offset(10000, 10000),
      width: 1,
      height: 1,
      points: List.filled(25001, const InkPoint(0, 0)),
    );
    final base = eraseScribbleInk(rows, _broadSweep);
    expect(base.aborted, isFalse);
    expect(base.objects, isEmpty);
    for (final objects in [
      [...rows, far],
      [far, ...rows.reversed],
    ]) {
      final actual = eraseScribbleInk(objects, _broadSweep);
      expect(actual.aborted, isFalse);
      expect(actual.affectedStrokes, base.affectedStrokes);
      expect(actual.objects, [same(far)]);
      expect(far.points.length, 25001);
    }
  });

  test('a large block sweep ignores contact with an exterior stroke', () {
    final neighbor = _line('neighbor-above', const [
      Offset(54, 15),
      Offset(54, 77),
    ], width: 6);
    final touchingTarget = _line('target', const [
      Offset(54, 80),
      Offset(66, 99),
    ], width: 6);
    final rows = _bodyRows();
    final objects = [neighbor, touchingTarget, ...rows];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, _broadSweep);
      expect(result.aborted, isFalse);
      expect(result.affectedStrokes, rows.length + 1);
      expect(result.objects, [same(neighbor)]);
    }
  });

  test('an exterior dash needs two swept neighbors on the same line', () {
    final rows = _bodyRows();
    NoteObject dash(String id, double x, double y) =>
        _line(id, [Offset(x, y), Offset(x + 1, y + 5)], width: 1);
    final terminal = dash('terminal', 75, 65);
    final unrelated = dash('unrelated', 50, 65);
    final supports = [dash('first', 75, 94), dash('second', 75, 125)];

    final complete = eraseScribbleInk([
      terminal,
      unrelated,
      ...supports,
      ...rows,
    ], _broadSweep);
    expect(complete.aborted, isFalse);
    expect(complete.objects, [same(unrelated)]);

    final isolated = eraseScribbleInk([
      terminal,
      unrelated,
      supports.first,
      ...rows,
    ], _broadSweep);
    expect(isolated.aborted, isFalse);
    expect(isolated.objects, [same(terminal), same(unrelated)]);
  });

  test('a compact matrix sweep needs facing brackets to own its prefix', () {
    final prefix = _line('prefix', const [
      Offset(13, 59),
      Offset(32, 33),
      Offset(33, 57),
      Offset(48, 35),
      Offset(54, 61),
    ]);
    final equals = [
      _line('equals-top', const [Offset(72, 46), Offset(85, 46)]),
      _line('equals-bottom', const [Offset(72, 57), Offset(86, 57)]),
    ];
    final open = _line('open', const [
      Offset(120, 24),
      Offset(105, 24),
      Offset(105, 49),
      Offset(105, 78),
      Offset(105, 104),
      Offset(120, 104),
    ]);
    final close = _line('close', const [
      Offset(229, 20),
      Offset(245, 20),
      Offset(245, 45),
      Offset(245, 73),
      Offset(245, 101),
      Offset(229, 101),
    ]);
    final cells = [
      for (final y in [36.0, 66.0])
        for (final x in [133.0, 179.0])
          _line('cell-$x-$y', [
            Offset(x, y + 8),
            Offset(x + 13, y),
            Offset(x + 24, y + 12),
            Offset(x + 10, y + 24),
          ]),
    ];
    final outside = _line('outside', const [Offset(92, 116), Offset(92, 159)]);
    const trace = [
      Offset(48, 30),
      Offset(253, 46),
      Offset(255, 49),
      Offset(30, 44),
      Offset(27, 48),
      Offset(256, 62),
      Offset(254, 67),
      Offset(23, 57),
      Offset(24, 62),
      Offset(256, 79),
      Offset(255, 85),
      Offset(25, 73),
      Offset(27, 78),
      Offset(251, 93),
      Offset(250, 99),
      Offset(30, 86),
    ];
    final complete = eraseScribbleInk([
      prefix,
      ...equals,
      open,
      ...cells,
      close,
      outside,
    ], trace);
    expect(complete.aborted, isFalse);
    expect(complete.objects, [same(outside)]);

    final openEnded = eraseScribbleInk([
      prefix,
      ...equals,
      open,
      ...cells,
      outside,
    ], trace);
    expect(openEnded.aborted, isFalse);
    expect(openEnded.objects.map((object) => object.id), contains(prefix.id));
    expect(openEnded.objects, contains(same(outside)));
  });

  test('a narrow repeated sweep still clips a crossing stroke locally', () {
    final crossed = _line('crossed', const [
      Offset(40, 6),
      Offset(40, 94),
    ], width: 1);
    const sweep = [
      Offset(28, 44),
      Offset(62, 45),
      Offset(64, 46),
      Offset(27, 48),
      Offset(28, 49),
      Offset(64, 51),
      Offset(64, 52),
      Offset(27, 54),
      Offset(28, 55),
      Offset(64, 56),
      Offset(62, 57),
      Offset(28, 58),
    ];
    final result = eraseScribbleInk([crossed], sweep);
    expect(result.aborted, isFalse);
    expect(result.affectedStrokes, 1);
    expect(result.objects, hasLength(2));
  });
}

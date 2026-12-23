import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

// Procedural geometry only; no original handwriting or corpus identifiers.
NoteObject _stroke(String id, List<Offset> points, {int subdivisions = 1}) {
  final samples = [
    points.first,
    for (var i = 1; i < points.length; i++)
      for (var k = 1; k <= subdivisions; k++)
        points[i - 1] + (points[i] - points[i - 1]) * (k / subdivisions),
  ];
  return createInkStroke(
    [
      for (final (i, p) in samples.indexed)
        InkPoint(p.dx, p.dy, time: i.toDouble()),
    ],
    const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
    id: id,
  );
}

NoteObject _glyph(String id, double x, double y) => _stroke(id, [
  Offset(x, y),
  Offset(x + 8, y + 4),
  Offset(x + 2, y + 16),
  Offset(x + 10, y + 12),
]);

List<NoteObject> _group(String prefix, double x) => [
  for (final y in [40.0, 65.0, 90.0])
    for (var i = 0; i < 4; i++) _glyph('$prefix-$i-$y', x + i * 15, y),
];

List<Offset> _trace() => [
  for (var i = 0; i < 6; i++) Offset(i.isEven ? 0 : 90, 30 + i * 16.0),
  for (var i = 0; i < 6; i++) Offset(i.isEven ? 240 : 330, 30 + i * 16.0),
];

void _check(List<NoteObject> original, List<Offset> trace, Set<String> kept) {
  for (final factor in [.5, 1.0, 3.0]) {
    final shift = Offset(130 * factor, -90 * factor);
    final objects = [
      for (final o in original)
        o.copyWith(
          position:
              o.center * factor + shift - Offset(o.width / 2, o.height / 2),
          scaleX: o.scaleX * factor,
          scaleY: o.scaleY * factor,
        ),
    ];
    for (final order in [objects, objects.reversed.toList()]) {
      final before = jsonEncode([for (final o in order) o.toJson()]);
      final result = eraseScribbleInk(order, [
        for (final p in trace) p * factor + shift,
      ]);
      expect(result.aborted, isFalse, reason: 'scale=$factor');
      expect(
        result.objects.map((o) => o.id).toSet(),
        kept,
        reason: 'scale=$factor',
      );
      expect(
        result.objects.every((o) => order.any((v) => identical(v, o))),
        isTrue,
      );
      expect(jsonEncode([for (final o in order) o.toJson()]), before);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final body = [..._group('left', 20), ..._group('right', 260)];
  const bracket = [
    Offset(25, 25),
    Offset(15, 25),
    Offset(15, 125),
    Offset(25, 125),
  ];

  test('shared brackets stay with retained ink, locked ink and typed content regardless of sampling', () {
    final ink = _glyph('kept', 30, 111);
    final typed = NoteObject(
      id: 'kept',
      type: ObjectType.text,
      position: const Offset(30, 111),
      width: 10,
      height: 16,
      text: 'x',
    );
    for (final retained in [ink, ink.copyWith(locked: true), typed]) {
      for (final subdivisions in [1, 7]) {
        _check(
          [
            ...body,
            retained,
            _stroke('bracket', bracket, subdivisions: subdivisions),
          ],
          _trace(),
          {'kept', 'bracket'},
        );
      }
    }
  });

  test(
    'content beyond a bracket endpoint cannot establish shared ownership',
    () {
      _check(
        [...body, _glyph('kept', 30, 121), _stroke('bracket', bracket)],
        _trace(),
        {'kept'},
      );
    },
  );

  test(
    'a shared underline stays with the independent retained middle content',
    () {
      _check(
        [
          ...body,
          for (var i = 0; i < 4; i++) _glyph('kept-$i', 140 + i * 15, 85),
          _stroke('underline', const [Offset(10, 103), Offset(320, 103)]),
        ],
        _trace(),
        {for (var i = 0; i < 4; i++) 'kept-$i', 'underline'},
      );
    },
  );

  test('unknown-hook fences use an occupied enclosure rather than nearby opposite-side content', () {
    for (final inside in [false, true]) {
      for (final subdivisions in [1, 7]) {
        _check(
          [
            ...body,
            _glyph('kept', inside ? 30 : -15, 111),
            _stroke('left-fence', const [
              Offset(15, 25),
              Offset(15, 125),
            ], subdivisions: subdivisions),
            _stroke('right-fence', const [
              Offset(100, 25),
              Offset(100, 125),
            ], subdivisions: subdivisions),
          ],
          _trace(),
          {
            'kept',
            if (inside) ...['left-fence', 'right-fence'],
          },
        );
      }
    }
  });

  test('a matrix fills missed cells of swept rows but keeps an untouched row and its fences', () {
    final objects = [
      for (final y in [40.0, 80.0, 120.0])
        for (final x in [20.0, 50.0, 90.0, 120.0]) _glyph('cell-$x-$y', x, y),
      _stroke('left-fence', const [Offset(10, 25), Offset(10, 150)]),
      _stroke('right-fence', const [Offset(150, 25), Offset(150, 150)]),
    ];
    _check(objects, const [
      Offset(0, 60),
      Offset(160, 20),
      Offset(0, 80),
      Offset(160, 40),
      Offset(0, 100),
      Offset(160, 60),
      Offset(0, 140),
      Offset(160, 100),
      Offset(0, 160),
      Offset(160, 120),
      Offset(0, 180),
    ], {});
    _check(
      objects,
      [for (var i = 0; i < 9; i++) Offset(i.isEven ? 0 : 160, 70 + i * 10.0)],
      {
        for (final x in [20.0, 50.0, 90.0, 120.0]) 'cell-$x-40.0',
        'left-fence',
        'right-fence',
      },
    );
  });
}

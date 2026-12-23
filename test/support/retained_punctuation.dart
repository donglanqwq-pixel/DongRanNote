import 'dart:ui';

import 'package:lightweight_notes/core/geometry.dart' show rotateOffset;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

/// Procedural mixed-height letters and a separate vertical three-dot symbol.
/// No original handwriting samples or identifiers are used in this fixture.
({
  List<NoteObject> row,
  List<NoteObject> marks,
  NoteObject upper,
  List<Offset> sweep,
})
retainedPunctuationFixture({
  double scale = 1,
  double angle = 0,
  Offset offset = const Offset(30, 80),
  List<double> markY = const [2, 11, 20],
  bool sweepMarks = false,
}) {
  Offset transform(Offset p) => rotateOffset(p * scale, angle) + offset;
  NoteObject stroke(String id, List<Offset> p, {bool mark = false}) =>
      createInkStroke(
        [for (final v in p.map(transform)) InkPoint(v.dx, v.dy)],
        BrushPreset(
          kind: BrushKind.ballpoint,
          width: scale,
          smoothing: 0,
          color: mark ? 0xffa274d1 : 0xff4e89e4,
        ),
        id: id,
      );
  final row = [
    for (final x in [
      20.0,
      50.0,
      60.0,
      70.0,
      90.0,
      120.0,
      155.0,
      190.0,
      225.0,
      260.0,
      295.0,
    ])
      (() {
        final height = x == 50 ? 18.0 : 12.0;
        return stroke('body-$x', [
          Offset(x, 32),
          Offset(x + 10, 32),
          Offset(x + 10, 32 + height),
          Offset(x, 32 + height),
          Offset(x, 32),
        ]);
      })(),
  ];
  final marks = [
    for (final y in markY)
      stroke('dot-$y', [Offset(65, y), Offset(65.5, y + .7)], mark: true),
  ];
  final upper = stroke('upper-owner', const [
    Offset(40, -10),
    Offset(50, 0),
    Offset(47, 4),
  ]);
  final top = sweepMarks ? 1.0 : 31.0;
  return (
    row: row,
    marks: marks,
    upper: upper,
    sweep: [
      for (var i = 0; i < 15; i++)
        transform(Offset(i.isEven ? 0 : 340, top + (55 - top) * i / 14)),
    ],
  );
}

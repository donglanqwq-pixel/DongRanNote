import 'dart:ui';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

// Procedural, private-data-free row: one tall body must not grant an unrelated
// mark the full union height of both swept blocks.
({List<NoteObject> targets, List<NoteObject> neighbors, List<Offset> path})
rowBandSharedFixture() {
  NoteObject stroke(
    String id,
    List<Offset> points, {
    int color = 0xff4e89e4,
  }) => createInkStroke(
    [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 16)],
    BrushPreset(
      kind: BrushKind.ballpoint,
      width: 2,
      color: color,
      smoothing: 0,
      pressureEnabled: false,
      speedEnabled: false,
      tiltEnabled: false,
    ),
    id: id,
  );
  return (
    targets: [
      stroke('tall-body', const [
        Offset(50, 60),
        Offset(52, 90),
        Offset(80, 100),
      ]),
      for (var i = 0; i < 5; i++)
        stroke('body-$i', [
          Offset(111 + i * 16, 82),
          Offset(119 + i * 16, 102),
          Offset(124 + i * 16, 84),
        ]),
      stroke('near-trace-mark', const [
        Offset(92, 76),
        Offset(96, 77),
        Offset(92, 79.2),
      ]),
    ],
    neighbors: [
      stroke('unrelated-dot', const [
        Offset(145, 65),
        Offset(146, 66),
      ], color: 0xffa274d1),
    ],
    path: const [
      Offset(20, 80),
      Offset(280, 80),
      Offset(20, 86),
      Offset(280, 92),
      Offset(20, 98),
      Offset(280, 104),
      Offset(20, 110),
      Offset(280, 110),
      Offset(20, 106),
    ],
  );
}

import 'dart:ui';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

// Procedural body loops return to the owned region; no notebook samples.
({List<NoteObject> targets, List<NoteObject> neighbors, List<Offset> path})
boundedReturnFixture() {
  NoteObject stroke(String id, List<Offset> points, {int color = 0xff4e89e4}) =>
      createInkStroke(
        [
          for (final (i, point) in points.indexed)
            InkPoint(point.dx, point.dy, time: i * 16),
        ],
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
      stroke('inner-body', const [
        Offset(85, 105),
        Offset(95, 135),
        Offset(105, 105),
      ]),
      for (final y in [105.0, 135.0])
        stroke('return-$y', [
          Offset(105, y),
          Offset(135, y),
          Offset(135, y + 20),
          Offset(105, y + 20),
        ]),
    ],
    neighbors: [
      stroke('outside-body', const [
        Offset(185, 115),
        Offset(195, 135),
        Offset(205, 115),
      ], color: 0xffa274d1),
    ],
    path: const [
      Offset(80, 100),
      Offset(130, 100),
      Offset(130, 160),
      Offset(80, 160),
    ],
  );
}

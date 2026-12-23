import 'dart:ui';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

// Procedural scope fixture: a covered component touches a mostly exterior
// neighbor. Its geometry is independent of the private notebook corpus.
({NoteObject target, NoteObject neighbor, List<Offset> path})
inheritedGrazeFixture({double neighborStart = 49.95, bool reverse = false}) {
  Offset page(Offset p) => p * 3 + const Offset(30, 40);
  NoteObject stroke(String id, List<Offset> points, int color) =>
      createInkStroke(
        [
          for (final (i, p) in points.indexed)
            InkPoint(page(p).dx, page(p).dy, time: i * 16),
        ],
        BrushPreset(
          kind: BrushKind.ballpoint,
          color: color,
          width: 6,
          smoothing: 0,
          pressureEnabled: false,
          speedEnabled: false,
          tiltEnabled: false,
        ),
        id: id,
      );
  final neighbor = [
    Offset(neighborStart, 50),
    const Offset(95, 50),
    const Offset(95, 70),
  ];
  const hull = [Offset(20, 20), Offset(50, 20), Offset(50, 60), Offset(20, 60)];
  return (
    target: stroke('target', [
      for (var repeat = 0; repeat < 3; repeat++) ...const [
        Offset(25, 25),
        Offset(49, 25),
        Offset(49, 50),
        Offset(25, 50),
        Offset(25, 35),
        Offset(49, 35),
        Offset(49, 50),
      ],
    ], 0xff4e89e4),
    neighbor: stroke(
      'neighbor',
      reverse ? neighbor.reversed.toList() : neighbor,
      0xffa274d1,
    ),
    path: [
      for (var pass = 0; pass < 2; pass++) ...[
        for (final p in hull) page(p),
        page(hull.first),
      ],
    ],
  );
}

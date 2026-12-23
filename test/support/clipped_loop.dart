import 'dart:math' as math;
import 'dart:ui';

import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

/// Analytic loops and a covered anchor; contains no collected handwriting.
({NoteObject loop, NoteObject anchor, NoteObject protected, List<Offset> sweep})
clippedLoopFixture({int subdivisions = 1, int sweepSubdivisions = 1}) {
  NoteObject stroke(String id, List<Offset> points, double width) {
    final bounds = boundsOfPoints(points);
    return NoteObject(
      id: id,
      type: ObjectType.ink,
      position: bounds.topLeft,
      width: math.max(.01, bounds.width),
      height: math.max(.01, bounds.height),
      strokeWidth: width,
      smoothing: 0,
      points: [
        for (final p in points) InkPoint(p.dx - bounds.left, p.dy - bounds.top),
      ],
    );
  }

  final polygon = [
    for (var i = 0; i <= 48; i++)
      Offset(
        100 + 8 * math.cos(2 * math.pi * i / 48),
        100 + 12 * math.sin(2 * math.pi * i / 48),
      ),
  ];
  List<Offset> subdivide(List<Offset> points, int count) => [
    for (var i = 1; i < points.length; i++)
      for (var j = 0; j < count; j++)
        Offset.lerp(points[i - 1], points[i], j / count)!,
    points.last,
  ];
  return (
    loop: stroke('clipped-loop', subdivide(polygon, subdivisions), 1.5),
    anchor: stroke('covered-anchor', const [
      Offset(100, 96),
      Offset(100, 100),
    ], 1),
    protected: stroke('protected-loop', [
      for (final p in polygon) p + const Offset(80, 0),
    ], 1.5),
    sweep: subdivide([
      for (var i = 0; i < 15; i++)
        Offset(100 + 8 * (i.isEven ? -1 : .6), 88 + 24 * i / 14),
    ], sweepSubdivisions),
  );
}

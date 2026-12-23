import 'dart:math' as math;
import 'dart:ui';

/// Ephemeral selection geometry. Never persisted with a note or its objects.
class SelectionFrame {
  const SelectionFrame(this.rect, [this.angle = 0]);
  final Rect rect;
  final double angle;
  List<Offset> get corners =>
      [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft].map((p) {
        final d = p - rect.center;
        return rect.center +
            Offset(
              d.dx * math.cos(angle) - d.dy * math.sin(angle),
              d.dx * math.sin(angle) + d.dy * math.cos(angle),
            );
      }).toList();
  List<Offset> get edgeCenters {
    final c = corners;
    return List.generate(4, (i) => (c[i] + c[(i + 1) % 4]) / 2);
  }

  Offset localVector(Offset vector) => Offset(
    vector.dx * math.cos(angle) + vector.dy * math.sin(angle),
    -vector.dx * math.sin(angle) + vector.dy * math.cos(angle),
  );
  bool contains(Offset point, {double tolerance = 0}) => rect
      .inflate(tolerance)
      .contains(rect.center + localVector(point - rect.center));

  String? edgeHit(
    Offset point,
    double zoom, {
    List<Offset> competingCorners = const [],
  }) {
    final edges = edgeCenters;
    var best = 24.0;
    for (final corner in competingCorners) {
      best = math.min(best, (corner - point).distance * zoom);
    }
    String? hit;
    for (var i = 0; i < edges.length; i++) {
      final distance = (edges[i] - point).distance * zoom;
      if (distance < best) {
        best = distance;
        hit = i.isEven ? 'scaleY' : 'scaleX';
      }
    }
    return hit;
  }

  SelectionFrame transformed({
    double rotation = 0,
    double scale = 1,
    Offset delta = Offset.zero,
  }) => SelectionFrame(
    Rect.fromCenter(
      center: rect.center + delta,
      width: rect.width * scale,
      height: rect.height * scale,
    ),
    angle + rotation,
  );

  /// Screen-constant targets. Resize wins globally, including tiny selections
  /// whose corner targets overlap. Rotation is only outside the selection.
  String? hit(Offset point, double zoom) {
    final distance = corners
        .map((p) => (p - point).distance * zoom)
        .reduce(math.min);
    if (distance <= 24) return 'scale';
    final d = point - rect.center;
    final local =
        rect.center +
        Offset(
          d.dx * math.cos(angle) + d.dy * math.sin(angle),
          -d.dx * math.sin(angle) + d.dy * math.cos(angle),
        );
    if (distance <= 44 && !rect.contains(local)) return 'rotate';
    return null;
  }
}

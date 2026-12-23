import 'dart:math' as math;
import 'dart:ui';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

// Prepared points must be the object's unmodified production display geometry.
bool boundedNibTouchesTrace(
  NoteObject object,
  List<Offset> points,
  List<Offset> trace,
  GeometryWorkBudget budget,
) {
  budget.take(3 * object.points.length);
  final remaining = (budget.limit - budget.used) ~/ 2;
  final display = inkDisplaySamplesWithinBudget(object, maxSamples: remaining);
  if (display == null) {
    throw GeometryWorkBudgetExceeded(
      limit: budget.limit,
      used: budget.used,
      requested: 2 * (remaining + 1),
    );
  }
  budget.take(2 * display.length);
  final scale = math.min(object.scaleX.abs(), object.scaleY.abs());
  final radii = [
    for (final sample in display)
      sample.width *
          inkNibMinorRatio(sample.point, object.brushPreset) *
          scale /
          2,
  ];
  // Each pair has up to three projection intervals and a quadratic minimum.
  final memberSegments = points.length > 1 ? points.length - 1 : 1;
  final gestureSegments = trace.length > 1 ? trace.length - 1 : 1;
  budget.take(32 * memberSegments * gestureSegments);
  for (var i = points.length == 1 ? 0 : 1; i < points.length; i++) {
    final before = math.max(0, i - 1);
    for (var j = trace.length == 1 ? 0 : 1; j < trace.length; j++) {
      if (linearNibTouchesSegment(
        points[before],
        points[i],
        radii[before],
        radii[i],
        trace[math.max(0, j - 1)],
        trace[j],
      )) {
        return true;
      }
    }
  }
  return false;
}

// A linearly changing inscribed nib disc against a closed gesture segment.
// Split at the segment's two endpoint projections. On each interval the
// squared separation minus squared radius is a quadratic in stroke position.
bool linearNibTouchesSegment(
  Offset a,
  Offset b,
  double startRadius,
  double endRadius,
  Offset c,
  Offset d,
) {
  double dot(Offset x, Offset y) => x.dx * y.dx + x.dy * y.dy;
  final motion = b - a, gesture = d - c, offset = a - c;
  final gestureLength2 = dot(gesture, gesture);
  final radiusDelta = endRadius - startRadius;
  final projection = gestureLength2 == 0
      ? 0.0
      : dot(offset, gesture) / gestureLength2;
  final projectionDelta = gestureLength2 == 0
      ? 0.0
      : dot(motion, gesture) / gestureLength2;
  final cuts = <double>[0, 1];
  if (projectionDelta != 0) {
    for (final endpoint in [0.0, 1.0]) {
      final t = (endpoint - projection) / projectionDelta;
      if (t > 0 && t < 1) {
        cuts.add(t);
      }
    }
    cuts.sort();
  }
  for (var i = 1; i < cuts.length; i++) {
    final lo = cuts[i - 1], hi = cuts[i];
    final middleProjection = projection + projectionDelta * (lo + hi) / 2;
    final base = gestureLength2 == 0 || middleProjection <= 0
        ? offset
        : middleProjection >= 1
        ? a - d
        : offset - gesture * projection;
    final direction =
        gestureLength2 == 0 || middleProjection <= 0 || middleProjection >= 1
        ? motion
        : motion - gesture * projectionDelta;
    bool touches(double t) {
      final delta = base + direction * t;
      final radius = startRadius + radiusDelta * t;
      return dot(delta, delta) <= radius * radius + 1e-8;
    }

    if (touches(lo) || touches(hi)) {
      return true;
    }
    final quadratic = dot(direction, direction) - radiusDelta * radiusDelta;
    if (quadratic > 0) {
      final linear = 2 * (dot(base, direction) - startRadius * radiusDelta);
      final stationary = math.max(lo, math.min(hi, -linear / (2 * quadratic)));
      if (touches(stationary)) {
        return true;
      }
    }
  }
  return false;
}

import 'dart:math' as math;
import 'dart:ui';

import 'geometry.dart';
import 'models.dart';

/// Hand-drawn geometric assistance, not a trained recognition model. Call
/// only after the user's explicit hold-to-shape delay and opt-in setting.
class ShapeRecognizer {
  static const _lineEfficiency = .90;
  static const _lineDeviation = .10;
  static const _closureGap = .22;
  const ShapeRecognizer({
    this.snapStep = math.pi / 12,
    this.snapThreshold = math.pi / 60,
  });
  final double snapStep, snapThreshold;

  NoteObject? recognize(
    List<Offset> input, {
    int color = 0xff243346,
    double width = 2.6,
  }) {
    if (input.length < 2 ||
        input.any((p) => !p.dx.isFinite || !p.dy.isFinite)) {
      return null;
    }
    final points = <Offset>[input.first];
    for (final p in input.skip(1)) {
      if ((p - points.last).distance > 0.3) points.add(p);
    }
    if (points.length < 2) return null;
    final bounds = boundsOfPoints(points), diagonal = bounds.size.longestSide;
    if (diagonal < 12) return null;
    var length = 0.0;
    for (var i = 1; i < points.length; i++) {
      length += (points[i] - points[i - 1]).distance;
    }
    final distance = (points.last - points.first).distance;
    if (distance > 12 && distance / length >= _lineEfficiency) {
      final maximumDeviation = points
          .map((p) => distanceToSegment(p, points.first, points.last))
          .reduce(math.max);
      if (maximumDeviation <= math.max(2.0, distance * _lineDeviation) &&
          _singleBend(points, distance)) {
        final direction = points.last - points.first;
        final angle = snapLineAngle(
          math.atan2(direction.dy, direction.dx),
          step: snapStep,
          threshold: snapThreshold,
        );
        final center = (points.first + points.last) / 2;
        return NoteObject(
          id: newId('shape'),
          type: ObjectType.shape,
          shape: ShapeKind.line,
          position: center - Offset(distance / 2, 0.005),
          width: distance,
          height: 0.01,
          rotation: angle,
          color: color,
          strokeWidth: width,
        );
      }
      return null;
    }
    // Corners already describe a polygon; sparse input is not evidence against
    // its geometry. Resampling below supplies the common fitting resolution.
    if (distance > math.max(6.0, diagonal * _closureGap) || points.length < 3) {
      return null;
    }
    if (points.first != points.last) points.add(points.first);
    final samples = _resample(points, 96);
    final hull = _convexHull(samples);
    if (hull.length < 3) return null;
    final corners = _simplifyHull(hull, 4);
    final candidates = [
      if (corners.length == 4)
        _quadrilateral(samples, corners, length, color, width),
      _triangle(samples, corners, length, color, width),
      _ellipse(samples, length, color, width),
    ].whereType<NoteObject>();
    NoteObject? best;
    var bestError = double.infinity;
    for (final candidate in candidates) {
      final error = _boundaryError(samples, candidate);
      if (error < bestError) {
        best = candidate;
        bestError = error;
      }
    }
    return best;
  }
}

// One shallow bow is compatible with a hand-drawn straight line. Multiple
// substantial bends (S/waves/zigzags) express a different trajectory.
bool _singleBend(List<Offset> points, double length) {
  final direction = (points.last - points.first) / length;
  final noiseBand = math.max(1.5, length * .03);
  var extreme = 0.0, trend = 0, reversals = 0;
  for (final point in points) {
    final deviation = cross(direction, point - points.first);
    if (trend == 0) {
      if (deviation.abs() > noiseBand) {
        trend = deviation > 0 ? 1 : -1;
        extreme = deviation;
      }
    } else if (trend > 0) {
      if (deviation > extreme) extreme = deviation;
      if (extreme - deviation > noiseBand) {
        if (++reversals > 1) return false;
        trend = -1;
        extreme = deviation;
      }
    } else {
      if (deviation < extreme) extreme = deviation;
      if (deviation - extreme > noiseBand) {
        if (++reversals > 1) return false;
        trend = 1;
        extreme = deviation;
      }
    }
  }
  return true;
}

// All admitted closed primitives compete in document-distance units. Taking
// the first admitted rectangle otherwise turns sparsely sampled circles square.
double _boundaryError(List<Offset> samples, NoteObject shape) {
  final w = shape.width, h = shape.height;
  final corners = polygonCorners(shape);
  var sum = 0.0;
  for (final sample in samples) {
    final p = pageToObject(shape, sample);
    double error;
    if (shape.shape == ShapeKind.circle || shape.shape == ShapeKind.ellipse) {
      final x = p.dx - w / 2, y = p.dy - h / 2;
      final rx2 = w * w / 4, ry2 = h * h / 4;
      final gradient = 2 * math.sqrt(x * x / (rx2 * rx2) + y * y / (ry2 * ry2));
      error = gradient > 0
          ? (x * x / rx2 + y * y / ry2 - 1).abs() / gradient
          : double.infinity;
    } else {
      error = double.infinity;
      for (var i = 0; i < corners.length; i++) {
        error = math.min(
          error,
          distanceToSegment(p, corners[i], corners[(i + 1) % corners.length]),
        );
      }
    }
    sum += error * error;
  }
  return sum / samples.length;
}

NoteObject? recognizeShape(
  List<Offset> points, {
  int color = 0xff243346,
  double width = 2.6,
  double snapStep = math.pi / 12,
  double snapThreshold = math.pi / 60,
}) => ShapeRecognizer(
  snapStep: snapStep,
  snapThreshold: snapThreshold,
).recognize(points, color: color, width: width);

/// Hold tolerance describes a stable tip region, not extra shape perimeter.
/// Use the drawn prefix and final tip position, omitting the dwell's repeated
/// tiny loops. Original samples remain untouched for ink and undo.
/// [holdStartTime] uses gesture-clock milliseconds, like [InkPoint.time].
NoteObject? recognizeHeldShape(
  List<InkPoint> points, {
  required double holdStartTime,
  int color = 0xff243346,
  double width = 2.6,
}) {
  var end = points.length;
  for (var i = 0; i < points.length; i++) {
    if (points[i].time > holdStartTime + .001) {
      end = i;
      break;
    }
  }
  final offsets = points.map((point) => point.offset).toList();
  if (end >= 2 &&
      end < points.length &&
      boundsOfPoints(offsets.take(end)).size.longestSide >= 12) {
    return recognizeShape(
      [
        ...offsets.take(end),
        if (offsets[end - 1] != offsets.last) offsets.last,
      ],
      color: color,
      width: width,
    );
  }
  return recognizeShape(offsets, color: color, width: width);
}

double snapLineAngle(
  double angle, {
  double step = math.pi / 12,
  double threshold = math.pi / 60,
}) {
  if (!angle.isFinite ||
      !step.isFinite ||
      step <= 0 ||
      !threshold.isFinite ||
      threshold < 0) {
    return angle;
  }
  final nearest = (angle / step).round() * step;
  return (angle - nearest).abs() <= threshold ? nearest : angle;
}

List<Offset> _resample(List<Offset> points, int count) {
  final cumulative = <double>[0];
  for (var i = 1; i < points.length; i++) {
    cumulative.add(cumulative.last + (points[i] - points[i - 1]).distance);
  }
  final result = <Offset>[];
  var segment = 1;
  for (var i = 0; i < count; i++) {
    final target = cumulative.last * i / count;
    while (segment < cumulative.length - 1 && cumulative[segment] < target) {
      segment++;
    }
    final span = cumulative[segment] - cumulative[segment - 1];
    final t = span <= 0 ? 0.0 : (target - cumulative[segment - 1]) / span;
    result.add(Offset.lerp(points[segment - 1], points[segment], t)!);
  }
  return result;
}

List<Offset> _convexHull(List<Offset> points) {
  final sorted = List<Offset>.of(
    points,
  )..sort((a, b) => a.dx == b.dx ? a.dy.compareTo(b.dy) : a.dx.compareTo(b.dx));
  final lower = <Offset>[], upper = <Offset>[];
  for (final p in sorted) {
    while (lower.length >= 2 &&
        cross(lower.last - lower[lower.length - 2], p - lower.last) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }
  for (final p in sorted.reversed) {
    while (upper.length >= 2 &&
        cross(upper.last - upper[upper.length - 2], p - upper.last) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }
  if (lower.isNotEmpty) lower.removeLast();
  if (upper.isNotEmpty) upper.removeLast();
  return [...lower, ...upper];
}

double _polygonArea(List<Offset> points) {
  var total = 0.0;
  for (var i = 0; i < points.length; i++) {
    total += cross(points[i], points[(i + 1) % points.length]);
  }
  return total.abs() / 2;
}

List<Offset> _simplifyHull(List<Offset> hull, int count) {
  final corners = List<Offset>.of(hull);
  while (corners.length > count) {
    var remove = 0, error = double.infinity;
    for (var i = 0; i < corners.length; i++) {
      final deviation = distanceToSegment(
        corners[i],
        corners[(i + corners.length - 1) % corners.length],
        corners[(i + 1) % corners.length],
      );
      if (deviation < error) {
        error = deviation;
        remove = i;
      }
    }
    corners.removeAt(remove);
  }
  return corners;
}

// Use opposite sides together: a wobbly edge or an overshot corner should
// neither define the rotation nor enlarge the whole object to its extremes.
NoteObject? _quadrilateral(
  List<Offset> samples,
  List<Offset> corners,
  double length,
  int color,
  double width,
) {
  final edges = [for (var i = 0; i < 4; i++) corners[(i + 1) % 4] - corners[i]];
  final shortest = edges.map((e) => e.distance).reduce(math.min);
  final perimeter = edges.fold(0.0, (total, e) => total + e.distance);
  if (shortest < 10 || length < perimeter * .75 || length > perimeter * 1.35) {
    return null;
  }
  final units = edges.map((e) => e / e.distance).toList();
  double divergence(int i) => (units[i] + units[i + 2]).distance;
  final d0 = divergence(0), d1 = divergence(1);
  if (math.min(d0, d1) > .22) return null;
  final both = math.max(d0, d1) < .20;
  final base = both
      ? (edges[0].distance >= edges[1].distance ? 0 : 1)
      : (d0 <= d1 ? 0 : 1);
  final axis = edges[base] - edges[base + 2];
  final angle = axis.direction;
  final local = [
    for (var i = 0; i < 4; i++) rotateOffset(corners[(base + i) % 4], -angle),
  ];
  final [a, b, c, d] = local;
  final top = (a.dy + b.dy) / 2, bottom = (c.dy + d.dy) / 2;
  final h = bottom - top;
  if (h < 12 || b.dx - a.dx < 10 || c.dx - d.dx < 10) return null;
  var leftShift = a.dx - d.dx, rightShift = b.dx - c.dx;
  final left = (a.dx + d.dx) / 2, right = (b.dx + c.dx) / 2;
  final ShapeKind kind;
  if (both) {
    final shear = (leftShift + rightShift) / 2;
    final upright = shear.abs() < .17 * h;
    kind = upright ? ShapeKind.rectangle : ShapeKind.parallelogram;
    leftShift = rightShift = upright ? 0 : shear;
  } else {
    kind = ShapeKind.trapezoid;
    if (leftShift.abs() < h * .07) leftShift = 0;
    if (rightShift.abs() < h * .07) rightShift = 0;
  }
  final x0 = left - leftShift.abs() / 2, x1 = right + rightShift.abs() / 2;
  final w = x1 - x0;
  if (w < 12 ||
      (leftShift - rightShift).abs() >= w ||
      math.max(leftShift.abs(), rightShift.abs()) >= w) {
    return null;
  }
  final center = rotateOffset(Offset((x0 + x1) / 2, (top + bottom) / 2), angle);
  final shape = NoteObject(
    id: newId('shape'),
    type: ObjectType.shape,
    shape: kind,
    position: center - Offset(w / 2, h / 2),
    width: w,
    height: h,
    rotation: angle,
    color: color,
    strokeWidth: width,
    sideOffsets: kind == ShapeKind.rectangle
        ? null
        : Offset(leftShift / w, rightShift / w),
  );
  final vertices = polygonCorners(shape)
      .map((p) => objectToPage(shape, p))
      .toList();
  final area = _polygonArea(vertices);
  if ((_polygonArea(samples) / area - 1).abs() > .26) return null;
  final scale = math.min(h, area / math.max(w, h));
  var total = 0.0;
  for (final p in samples) {
    var distance = double.infinity;
    for (var i = 0; i < 4; i++) {
      distance = math.min(
        distance,
        distanceToSegment(p, vertices[i], vertices[(i + 1) % 4]),
      );
    }
    if (distance > scale * .18) return null;
    total += distance;
  }
  return total / samples.length <= scale * .065 ? shape : null;
}

NoteObject? _triangle(
  List<Offset> samples,
  List<Offset> hull,
  double length,
  int color,
  double width,
) {
  final corners = _simplifyHull(hull, 3);
  final scale = boundsOfPoints(corners).size.longestSide;
  if (_polygonArea(corners) < scale * scale * 0.12) return null;
  final perimeter =
      (corners[0] - corners[1]).distance +
      (corners[1] - corners[2]).distance +
      (corners[2] - corners[0]).distance;
  if (length < perimeter * 0.75 || length > perimeter * 1.35) return null;
  var sum = 0.0, maximum = 0.0;
  for (final p in samples) {
    var error = double.infinity;
    for (var i = 0; i < 3; i++) {
      error = math.min(
        error,
        distanceToSegment(p, corners[i], corners[(i + 1) % 3]),
      );
    }
    sum += error;
    maximum = math.max(maximum, error);
  }
  if (sum / samples.length > scale * 0.035 || maximum > scale * 0.10) {
    return null;
  }
  // The document's triangle primitive is isosceles. Avoid silently converting
  // an intentionally scalene triangle to a different geometric construction.
  final candidates = [0, 1, 2]
    ..sort((a, b) => corners[a].dy.compareTo(corners[b].dy));
  for (final apexIndex in candidates) {
    final apex = corners[apexIndex];
    var left = corners[(apexIndex + 1) % 3],
        right = corners[(apexIndex + 2) % 3];
    final a = (apex - left).distance, b = (apex - right).distance;
    if ((a - b).abs() / math.max(a, b) > 0.20) continue;
    var u = (right - left) / (right - left).distance;
    var normal = Offset(-u.dy, u.dx);
    if (dot(apex - left, normal) > 0) {
      final tmp = left;
      left = right;
      right = tmp;
      u = (right - left) / (right - left).distance;
      normal = Offset(-u.dy, u.dx);
    }
    final baseWidth = (right - left).distance;
    final height = -dot(apex - left, normal);
    if (height < 12 ||
        baseWidth < 12 ||
        (dot(apex - left, u) - baseWidth / 2).abs() > baseWidth * 0.12) {
      continue;
    }
    final center = (left + right) / 2 - normal * (height / 2);
    return NoteObject(
      id: newId('shape'),
      type: ObjectType.shape,
      shape: ShapeKind.triangle,
      position: center - Offset(baseWidth / 2, height / 2),
      width: baseWidth,
      height: height,
      rotation: math.atan2(u.dy, u.dx),
      color: color,
      strokeWidth: width,
    );
  }
  return null;
}

NoteObject? _ellipse(
  List<Offset> samples,
  double length,
  int color,
  double width,
) {
  final center =
      samples.fold(Offset.zero, (a, b) => a + b) / samples.length.toDouble();
  var xx = 0.0, yy = 0.0, xy = 0.0;
  for (final p in samples) {
    final d = p - center;
    xx += d.dx * d.dx;
    yy += d.dy * d.dy;
    xy += d.dx * d.dy;
  }
  final angle = math.atan2(2 * xy, xx - yy) / 2;
  final local = samples.map((p) => rotateOffset(p - center, -angle)).toList();
  // Trim tip excursions, then fit the radius to the whole loop rather than
  // the most distant pixel. Compare traversal against the net winding.
  final xs = local.map((p) => p.dx).toList()..sort();
  final ys = local.map((p) => p.dy).toList()..sort();
  final end = samples.length - 4;
  final b = Rect.fromLTRB(xs[3], ys[3], xs[end], ys[end]);
  var rx = b.width / 2, ry = b.height / 2;
  if (math.min(rx, ry) < 8 || math.max(rx, ry) / math.min(rx, ry) > 8) {
    return null;
  }
  var sum = 0.0, maximum = 0.0, angularTravel = 0.0;
  final radii = local.map((p) {
    final d = p - b.center;
    return Offset(d.dx / rx, d.dy / ry).distance;
  }).toList()..sort();
  final correction = radii[radii.length ~/ 2];
  rx *= correction;
  ry *= correction;
  double? previous;
  var winding = 0.0;
  for (final p in local) {
    final x = (p.dx - b.center.dx) / rx, y = (p.dy - b.center.dy) / ry;
    final error = (math.sqrt(x * x + y * y) - 1).abs();
    sum += error;
    maximum = math.max(maximum, error);
    final theta = math.atan2(y, x);
    if (previous != null) {
      var delta = theta - previous;
      while (delta > math.pi) {
        delta -= 2 * math.pi;
      }
      while (delta < -math.pi) {
        delta += 2 * math.pi;
      }
      winding += delta;
      angularTravel += delta.abs();
    }
    previous = theta;
  }
  final reverseTravel = (angularTravel - winding.abs()) / 2;
  final perimeter =
      math.pi * (3 * (rx + ry) - math.sqrt((3 * rx + ry) * (rx + 3 * ry)));
  if (sum / local.length > 0.085 ||
      maximum > 0.29 ||
      angularTravel < 5.4 ||
      angularTravel > 7.3 ||
      reverseTravel > 0.55 ||
      length < perimeter * 0.75 ||
      length > perimeter * 1.35) {
    return null;
  }
  final isCircle = (rx - ry).abs() / math.max(rx, ry) < 0.16;
  final w = isCircle ? rx + ry : 2 * rx, h = isCircle ? rx + ry : 2 * ry;
  final pageCenter = center + rotateOffset(b.center, angle);
  return NoteObject(
    id: newId('shape'),
    type: ObjectType.shape,
    shape: isCircle ? ShapeKind.circle : ShapeKind.ellipse,
    position: pageCenter - Offset(w / 2, h / 2),
    width: w,
    height: h,
    rotation: isCircle ? 0 : angle,
    color: color,
    strokeWidth: width,
  );
}

// Frozen pre-optimization clipping oracle, c5e6cad. Test-only.
import 'dart:math' as math;
import 'dart:ui';

import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink_smoothing.dart';

class InkEraseResult {
  const InkEraseResult(
    this.objects, {
    required this.changed,
    required this.affectedStrokes,
    required this.candidateCount,
  });
  final List<NoteObject> objects;
  final bool changed;
  final int affectedStrokes, candidateCount;
}

class _Interval {
  _Interval(this.start, this.end);
  double start, end;
}

_Interval? _circleInterval(Offset a, Offset b, Offset center, double radius) {
  final d = b - a, q = a - center;
  final aa = dot(d, d), bb = 2 * dot(q, d);
  final cc = dot(q, q) - radius * radius;
  if (aa < 1e-16) return cc <= 0 ? _Interval(0, 1) : null;
  final disc = bb * bb - 4 * aa * cc;
  if (disc < 0) return null;
  final root = math.sqrt(disc);
  final start = math.max(0.0, (-bb - root) / (2 * aa));
  final end = math.min(1.0, (-bb + root) / (2 * aa));
  return end >= start ? _Interval(start, end) : null;
}

_Interval? _slab(
  _Interval current,
  double origin,
  double delta,
  double low,
  double high,
) {
  if (delta.abs() < 1e-15) {
    return origin < low || origin > high ? null : current;
  }
  var s = (low - origin) / delta, e = (high - origin) / delta;
  if (s > e) {
    final temp = s;
    s = e;
    e = temp;
  }
  final start = math.max(current.start, s), end = math.min(current.end, e);
  return end >= start ? _Interval(start, end) : null;
}

List<_Interval> _capsuleIntervals(
  Offset a,
  Offset b,
  Offset c,
  Offset d,
  double radius,
) {
  final values = <_Interval>[];
  final first = _circleInterval(a, b, c, radius);
  if (first != null) values.add(first);
  final axis = d - c, length = axis.distance;
  if (length < 1e-8) return values;
  final last = _circleInterval(a, b, d, radius);
  if (last != null) values.add(last);
  final u = axis / length, v = Offset(-u.dy, u.dx), delta = b - a;
  var rect = _slab(_Interval(0, 1), dot(a - c, u), dot(delta, u), 0, length);
  if (rect != null) {
    rect = _slab(rect, dot(a - c, v), dot(delta, v), -radius, radius);
  }
  if (rect != null) values.add(rect);
  return values;
}

List<_Interval> _mergeIntervals(List<_Interval> values) {
  if (values.isEmpty) return values;
  values.sort((a, b) => a.start.compareTo(b.start));
  final result = <_Interval>[values.first];
  for (final interval in values.skip(1)) {
    if (interval.start <= result.last.end + 1e-9) {
      result.last.end = math.max(result.last.end, interval.end);
    } else {
      result.add(interval);
    }
  }
  return result;
}

NoteObject _fragment(NoteObject original, List<InkPoint> points, String id) {
  final b = boundsOfPoints(points.map((p) => p.offset));
  final width = math.max(0.01, b.width), height = math.max(0.01, b.height);
  final center = objectToPage(
    original,
    b.topLeft + Offset(width / 2, height / 2),
  );
  return original.copyWith(
    id: id,
    position: center - Offset(width / 2, height / 2),
    width: width,
    height: height,
    points: points.map((p) => p.translated(-b.topLeft)).toList(),
  );
}

/// Segment/capsule clipping of the same tessellated spline used by the renderer,
/// including sparse two-point strokes. The narrow phase uses page coordinates,
/// so rotated/scaled ink and rounded corners align with the visible eraser.
/// Only changed strokes become dense interpolated fragments; unchanged objects
/// and their original hardware samples retain identity (and undo retains the
/// original changed stroke). Non-ink and locked objects never enter clipping.
InkEraseResult eraseReference(
  List<NoteObject> objects,
  List<Offset> eraserPath, {
  double radius = 8,
  bool wholeStroke = false,
  SpatialIndex? index,
}) {
  if (eraserPath.isEmpty || radius <= 0 || !radius.isFinite) {
    return InkEraseResult(
      objects,
      changed: false,
      affectedStrokes: 0,
      candidateCount: 0,
    );
  }
  final region = boundsOfPoints(eraserPath).inflate(radius + 0.0001);
  final candidates = index?.query(region);
  final output = <NoteObject>[];
  var affected = 0, candidateCount = 0;
  for (final object in objects) {
    if (object.type != ObjectType.ink ||
        object.locked ||
        object.points.isEmpty ||
        (candidates != null && !candidates.contains(object.id)) ||
        !objectBounds(object).overlaps(region)) {
      output.add(object);
      continue;
    }
    candidateCount++;
    final display = inkDisplaySamples(object);
    final samplePoints = display.map((sample) => sample.point).toList();
    final scale = math.max(object.scaleX.abs(), object.scaleY.abs());
    // Width changes continuously; using the larger segment endpoint is a
    // conservative envelope that also removes the visible edge of a brush.
    if (samplePoints.length == 1) {
      final p = objectToPage(object, samplePoints.first.offset);
      final r = radius + display.first.width * scale / 2;
      var hit = false;
      for (var j = 0; j < eraserPath.length; j++) {
        if (distanceToSegment(
              p,
              eraserPath[j],
              eraserPath[math.min(j + 1, eraserPath.length - 1)],
            ) <=
            r) {
          hit = true;
          break;
        }
      }
      if (hit) {
        affected++;
      } else {
        output.add(object);
      }
      continue;
    }
    var changed = false;
    final fragments = <List<InkPoint>>[];
    var current = <InkPoint>[];
    void finish() {
      if (current.isNotEmpty) fragments.add(current);
      current = [];
    }

    for (var i = 1; i < samplePoints.length; i++) {
      final a = samplePoints[i - 1], b = samplePoints[i];
      final pageA = objectToPage(object, a.offset),
          pageB = objectToPage(object, b.offset);
      final r =
          radius + math.max(display[i - 1].width, display[i].width) * scale / 2;
      final cuts = <_Interval>[];
      final segmentBox = Rect.fromPoints(pageA, pageB).inflate(r);
      for (var j = 0; j < eraserPath.length; j++) {
        final c = eraserPath[j],
            d = eraserPath[math.min(j + 1, eraserPath.length - 1)];
        if (!segmentBox.overlaps(Rect.fromPoints(c, d).inflate(0.0001))) {
          continue;
        }
        cuts.addAll(_capsuleIntervals(pageA, pageB, c, d, r));
      }
      final merged = _mergeIntervals(cuts);
      if (merged.isNotEmpty) changed = true;
      if (wholeStroke && changed) break;
      var from = 0.0;
      for (final cut in merged) {
        if (cut.start > from + 1e-8) {
          final start = InkPoint.lerp(a, b, from),
              end = InkPoint.lerp(a, b, cut.start);
          if (current.isEmpty ||
              (current.last.offset - start.offset).distance > 1e-8) {
            current.add(start);
          }
          current.add(end);
        }
        finish();
        from = math.max(from, cut.end);
      }
      if (from < 1 - 1e-8) {
        final start = InkPoint.lerp(a, b, from);
        if (current.isEmpty ||
            (current.last.offset - start.offset).distance > 1e-8) {
          current.add(start);
        }
        current.add(b);
      }
    }
    if (!changed) {
      output.add(object);
      continue;
    }
    affected++;
    if (wholeStroke) continue;
    finish();
    for (var i = 0; i < fragments.length; i++) {
      if (fragments[i].length < 2) continue;
      output.add(
        _fragment(object, fragments[i], i == 0 ? object.id : newId('ink')),
      );
    }
  }
  return InkEraseResult(
    affected == 0 ? objects : output,
    changed: affected > 0,
    affectedStrokes: affected,
    candidateCount: candidateCount,
  );
}

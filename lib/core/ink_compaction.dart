import 'dart:math' as math;

import 'ink_smoothing.dart';
import 'models.dart';

/// Completed-stroke reduction, never an input-event filter. Retained samples
/// keep their six original fields, object bounds and transforms stay unchanged.
/// The final check compares the *rendered* midpoint spline, nib widths and
/// sensor values at the union of both polylines' phase knots.
class InkCompaction {
  static const positionError = .12; // document pixels at the current transform
  static const widthError = .04;
  static const pressureError = .01;
  static const tiltError = .01;
  static const orientationError = .02; // radians, wrapped across +/- pi
  static const timeError = 1.0; // ms
  static const _window = 32;
  static const _maxStrokePoints = 2048;
  static const _maxComparisons = 32768;
  static const _maxDisplaySamples = 4096;

  static NoteObject compact(NoteObject object) {
    if (object.type != ObjectType.ink || object.inkCompacted) return object;
    final unchanged = object.copyWith(inkCompacted: true);
    final points = object.points;
    // Grain is indexed by the raw anchor index; changing it would change the
    // pencil texture. Short strokes/dots and extreme imported strokes stay raw.
    if (points.length < 4 ||
        points.length > _maxStrokePoints ||
        (object.brush == BrushKind.pencil &&
            (object.strokeWidth > 1.5 || object.inkVersion >= 3))) {
      return unchanged;
    }
    final scale = math.max(object.scaleX.abs(), object.scaleY.abs());
    if (!scale.isFinite || scale <= 0) return unchanged;
    final brush = object.brushPreset;
    final widths = <double>[];
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (![
        p.x,
        p.y,
        p.time,
        p.pressure,
        p.tilt,
        p.orientation,
      ].every((v) => v.isFinite)) {
        return unchanged;
      }
      if (i > 0 && p.time < points[i - 1].time) return unchanged;
      widths.add(inkPointWidth(p, i == 0 ? null : points[i - 1], brush));
    }
    // Reject a costly original mesh before even doing the reduction search.
    if (!_withinDisplayBudget([
      for (var i = 0; i < points.length; i++)
        InkDisplaySample(points[i], widths[i]),
    ], brush.smoothing)) {
      return unchanged;
    }
    final keep = <int>{0, points.length - 1};
    // Preserve the original raw bounding box exactly, including after re-editing.
    for (final coordinate in [(InkPoint p) => p.x, (InkPoint p) => p.y]) {
      var low = 0, high = 0;
      for (var i = 1; i < points.length; i++) {
        if (coordinate(points[i]) < coordinate(points[low])) low = i;
        if (coordinate(points[i]) > coordinate(points[high])) high = i;
      }
      keep.addAll([low, high]);
    }
    // A pause, duplicate location or timestamp discontinuity can carry a nib
    // change. Preserve both sides instead of turning it into an average speed.
    for (var i = 1; i < points.length; i++) {
      final dt = points[i].time - points[i - 1].time;
      if (dt == 0 ||
          dt > 64 ||
          (points[i].offset - points[i - 1].offset).distanceSquared < 1e-16) {
        keep.addAll([i - 1, i]);
      }
    }
    var comparisons = 0;
    for (var start = 0; start < points.length - 1; start += _window) {
      final end = math.min(start + _window, points.length - 1);
      keep.addAll([start, end]);
      final pinned = keep.where((i) => i >= start && i <= end).toList()..sort();
      for (var j = 1; j < pinned.length; j++) {
        final stack = <(int, int)>[(pinned[j - 1], pinned[j])];
        while (stack.isNotEmpty) {
          final (a, b) = stack.removeLast();
          var worst = 1.0, split = -1;
          for (var i = a + 1; i < b; i++) {
            if (++comparisons > _maxComparisons) return unchanged;
            final t = (i - a) / (b - a);
            final expected = InkPoint.lerp(points[a], points[b], t);
            final error = <double>[
              (points[i].offset - expected.offset).distance *
                  scale /
                  (positionError / 2),
              (points[i].time - expected.time).abs() / timeError,
              (points[i].pressure - expected.pressure).abs() / pressureError,
              (points[i].tilt - expected.tilt).abs() / tiltError,
              _angle(
                    points[i].orientation,
                    points[a].orientation +
                        _angle(points[a].orientation, points[b].orientation) *
                            t,
                  ).abs() /
                  orientationError,
              (widths[i] - (widths[a] + (widths[b] - widths[a]) * t)).abs() *
                  scale /
                  (widthError / 2),
            ].reduce(math.max);
            if (error > worst) {
              worst = error;
              split = i;
            }
          }
          if (split >= 0) {
            keep.add(split);
            stack.addAll([(a, split), (split, b)]);
          }
        }
      }
    }
    if (keep.length == points.length) return unchanged;
    final original = _display(
      points,
      List.generate(points.length, (i) => i),
      brush,
    );
    if (original == null) return unchanged;
    // Refinement is bounded: preserve the offending neighborhood, then verify
    // again. A difficult stroke is retained intact, not approximately accepted.
    for (var pass = 0; pass < 3; pass++) {
      final indices = keep.toList()..sort();
      if (indices.length == points.length) return unchanged;
      final candidate = _display(points, indices, brush);
      if (candidate == null) return unchanged;
      final failures = _failures(original, candidate, scale, brush);
      if (failures.isEmpty) {
        return object.copyWith(
          points: [for (final i in indices) points[i]],
          inkCompacted: true,
        );
      }
      for (final phase in failures) {
        for (
          var i = math.max(0, phase.floor() - 2);
          i <= math.min(points.length - 1, phase.ceil() + 2);
          i++
        ) {
          keep.add(i);
        }
      }
    }
    return unchanged;
  }

  static double _angle(double from, double to) =>
      math.atan2(math.sin(to - from), math.cos(to - from));

  static List<InkDisplaySample>? _display(
    List<InkPoint> points,
    List<int> indices,
    BrushPreset brush,
  ) {
    final raw = <InkDisplaySample>[];
    InkPoint? previous;
    for (final i in indices) {
      final point = points[i];
      final width = raw.isNotEmpty && sameInkGeometrySample(previous!, point)
          ? raw.last.width
          : inkPointWidth(point, previous, brush);
      // Phase is only a comparison parameter, never stored or used for speed.
      final sample = InkDisplaySample(
        point.copyWith(time: i.toDouble()),
        width,
      );
      if (raw.isNotEmpty && sameInkGeometrySample(previous!, point)) {
        raw[raw.length - 1] = sample;
      } else {
        raw.add(sample);
      }
      previous = point;
    }
    if (!_withinDisplayBudget(raw, brush.smoothing)) return null;
    return smoothInkDisplaySamples(raw, brush.smoothing);
  }

  // Count before allocating any flattened mesh, using the rendering algorithm's
  // exact subdivision rule. Overestimation from duplicate anchors is safe.
  static bool _withinDisplayBudget(
    List<InkDisplaySample> raw,
    double smoothing,
  ) {
    final radius = inkSmoothingRadius(smoothing);
    var displayCount = raw.length < 2 ? raw.length : 3;
    if (radius == 0) return raw.length <= _maxDisplaySamples;
    if (raw.length >= 2) {
      var start = InkDisplaySample.lerp(raw[0], raw[1], radius);
      for (var i = 1; i < raw.length - 1; i++) {
        if (radius < .5) {
          displayCount++;
          start = InkDisplaySample.lerp(raw[i], raw[i - 1], radius);
        }
        final end = InkDisplaySample.lerp(raw[i], raw[i + 1], radius);
        displayCount += InkBezierSegment(start, raw[i], end).subdivisions;
        if (displayCount > _maxDisplaySamples) return false;
        start = end;
      }
    }
    return true;
  }

  static List<double> _failures(
    List<InkDisplaySample> before,
    List<InkDisplaySample> after,
    double scale,
    BrushPreset brush,
  ) {
    var a = 0, b = 0;
    final failures = <double>[];
    while (a < before.length && b < after.length) {
      final phase = math.min(before[a].point.time, after[b].point.time);
      InkDisplaySample at(List<InkDisplaySample> samples, int next) {
        if (next == 0 || samples[next].point.time == phase) {
          return samples[next];
        }
        final lo = samples[next - 1], hi = samples[next];
        final span = hi.point.time - lo.point.time;
        return span <= 0
            ? hi
            : InkDisplaySample.lerp(
                lo,
                hi,
                ((phase - lo.point.time) / span).clamp(0.0, 1.0),
              );
      }

      final x = at(before, a), y = at(after, b);
      final majorX = x.width / 2, majorY = y.width / 2;
      final minorX = majorX * inkNibMinorRatio(x.point, brush);
      final minorY = majorY * inkNibMinorRatio(y.point, brush);
      final rotationError =
          math.max(majorX - minorX, majorY - minorY) *
          _angle(x.point.orientation, y.point.orientation).abs();
      final nibError =
          (majorX - majorY).abs() + (minorX - minorY).abs() + rotationError;
      if ((x.point.offset - y.point.offset).distance * scale > positionError ||
          (x.width - y.width).abs() * scale > widthError ||
          nibError * scale > widthError ||
          (x.point.pressure - y.point.pressure).abs() > pressureError ||
          (x.point.tilt - y.point.tilt).abs() > tiltError ||
          _angle(x.point.orientation, y.point.orientation).abs() >
              orientationError) {
        failures.add(phase);
      }
      if (before[a].point.time <= phase) a++;
      if (after[b].point.time <= phase) b++;
    }
    return failures;
  }
}

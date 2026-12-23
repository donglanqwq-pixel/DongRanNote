import 'dart:math' as math;
import 'dart:ui';

import 'ink_smoothing.dart';
import 'models.dart';

/// Fixed vector contours, shared by live ink, committed ink and PDF export.
/// Historical materials keep their original density paths.
bool usesBrushWash(BrushPreset brush) =>
    brush.inkVersion >= 4 && usesTiltShading(brush);

final brushWashLevels = List<double>.unmodifiable(
  // Allocate more contours to the diluted side wash and keep full-pressure
  // black as the last level. At full tilt the center still reaches 45% ink.
  List.generate(
    inkMaterialToneCount,
    (i) => i <= 19 ? .012 + (.45 - .012) * i / 19 : .45 + .55 * (i - 19) / 12,
  ),
);

double _side(InkPoint point, BrushPreset brush) =>
    math.pow(math.sin(materialTiltAngle(point, brush)), 1.8).toDouble();

double _mottle(InkPoint point, BrushPreset brush, Offset origin) {
  final scale = math.max(2.0, brush.width * 2.7);
  final x = (point.x - origin.dx) / scale;
  final y = (point.y - origin.dy) / scale;
  return math.sin(x * 2.13 + y * 1.37) *
          math.sin(y * 2.71 - x * .83 + .7) *
          .7 +
      math.sin(x * 5.3 - y * 3.1 + 1.9) * .3;
}

double _density(InkPoint point, BrushPreset brush) => inkDensity(point, brush);

InkDisplaySample _contour(
  InkDisplaySample sample,
  BrushPreset brush,
  Offset origin,
  double level, [
  _WashSample? prepared,
]) {
  final point = sample.point;
  final side = prepared?.side ?? _side(point, brush);
  final relative =
      ((level - brushWashLevels.first) /
              math.max(
                .0001,
                (prepared?.density ?? _density(point, brush)) -
                    brushWashLevels.first,
              ))
          .clamp(0.0, 1.0);
  final mottle = prepared?.mottle ?? _mottle(point, brush, origin);
  // Only the internal wash contracts. The outer silhouette, hit geometry,
  // pressure width and azimuth remain the original production nib.
  // Keep spatial variation in this monotone contour profile, not in density
  // cutoffs: a newly appearing deep tone is a narrow core, never a broad dab.
  // The outer contour stays at the full nib; the deepest side wash approaches
  // one tenth of its width, distributing the grey through the cross-section.
  final inset = side * .88 * math.pow(relative, 2.2 + 1.15 * mottle);
  final angle = prepared?.angle ?? inkNibAngle(point, brush);
  final direction =
      prepared?.direction ?? Offset(-math.sin(angle), math.cos(angle));
  final shift = sample.width * inset * .055 * mottle;
  return InkDisplaySample(
    point.translated(direction * shift),
    sample.width * (1 - inset),
  );
}

/// Each newly settled edge contributes at most 32 contours. No stroke replay,
/// pixel mask, unbounded grain lattice or per-dab alpha accumulation is needed.
(InkDisplaySample, InkDisplaySample?)? brushWashEdge(
  InkDisplaySample current,
  InkDisplaySample? previous,
  BrushPreset brush,
  Offset origin,
  double level,
) {
  final end = _density(current.point, brush);
  final start = _density(previous?.point ?? current.point, brush);
  return _edgeAt(current, previous, brush, origin, level, start, end);
}

/// Per-display-edge preparation, shared by its density contours only. No
/// samples or geometry are retained beyond the caller's current edge.
class BrushWashSegment {
  BrushWashSegment(this.current, this.previous, this.brush, this.origin)
    : _current = _WashSample(current, brush, origin),
      _previous = previous == null
          ? null
          : _WashSample(previous, brush, origin);
  final InkDisplaySample current;
  final InkDisplaySample? previous;
  final BrushPreset brush;
  final Offset origin;
  final _WashSample _current;
  final _WashSample? _previous;

  (InkDisplaySample, InkDisplaySample?)? at(double level) => _edgeAt(
    current,
    previous,
    brush,
    origin,
    level,
    _previous?.density ?? _current.density,
    _current.density,
    preparedCurrent: _current,
    preparedPrevious: _previous,
  );
}

class _WashSample {
  _WashSample(this.sample, this.brush, this.origin);
  final InkDisplaySample sample;
  final BrushPreset brush;
  final Offset origin;
  late final double density = _density(sample.point, brush);
  late final double side = _side(sample.point, brush);
  late final double mottle = _mottle(sample.point, brush, origin);
  late final double angle = inkNibAngle(sample.point, brush);
  late final Offset direction = Offset(-math.sin(angle), math.cos(angle));
}

(InkDisplaySample, InkDisplaySample?)? _edgeAt(
  InkDisplaySample current,
  InkDisplaySample? previous,
  BrushPreset brush,
  Offset origin,
  double level,
  double start,
  double end, {
  _WashSample? preparedCurrent,
  _WashSample? preparedPrevious,
}) {
  if (start + 1e-12 < level && end + 1e-12 < level) return null;
  var a = previous;
  var b = current;
  if (previous != null && (start < level || end < level)) {
    final t = ((level - start) / (end - start)).clamp(0.0, 1.0);
    final cut = InkDisplaySample.lerp(previous, current, t);
    if (end >= level) {
      a = cut;
    } else {
      b = cut;
    }
  }
  return (
    _contour(
      b,
      brush,
      origin,
      level,
      identical(b, current) ? preparedCurrent : null,
    ),
    a == null
        ? null
        : _contour(
            a,
            brush,
            origin,
            level,
            identical(a, previous) ? preparedPrevious : null,
          ),
  );
}

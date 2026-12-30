import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

/// Width is evaluated at the original hardware sample, before smoothing.
/// Interpolating these widths avoids changing speed response when a curve is
/// tessellated into more (and differently spaced) display samples.
double inkPointWidth(InkPoint point, InkPoint? previous, BrushPreset preset) {
  final p = preset.pressureEnabled ? point.pressure.clamp(0.0, 1.0) : 0.5;
  final dt = previous == null ? 0.0 : point.time - previous.time;
  final speed = previous == null || dt <= 0
      ? 0.0
      : (point.offset - previous.offset).distance / dt;
  final speedFactor = preset.speedEnabled
      ? (1 / (1 + speed * 0.12)).clamp(0.65, 1.0)
      : 1.0;
  final spreadGain = _tiltWidthGain(preset);
  final tiltPoint = spreadGain > 1 && preset.kind == BrushKind.brush
      ? point.copyWith(tilt: _advanceBrushTilt(point.tilt))
      : point;
  final tiltFactor = preset.inkVersion >= 4
      ? 1 + _materialSide(tiltPoint, preset) * inkTiltSpread(preset)
      : preset.tiltEnabled
      ? 1 + math.sin(point.tilt.clamp(0.0, math.pi / 2)) * inkTiltSpread(preset)
      : 1.0;
  final factor = preset.inkVersion >= 2
      ? switch (preset.kind) {
          BrushKind.ballpoint => 0.94 + p * 0.12,
          // Velocity changes flow, but cannot erase a deliberate heavy downstroke.
          BrushKind.fountain =>
            (0.38 + math.pow(p, .85) * 1.22) *
                (1 -
                    (preset.speedEnabled ? .34 * speed / (speed + 1) : 0) *
                        (1 - p * .75)),
          BrushKind.pencil =>
            (preset.inkVersion >= 4 ? .36 + .16 * p : .78 + p * .32) *
                tiltFactor,
          BrushKind.brush =>
            (0.15 + math.pow(p, 1.25) * 2.4) *
                (1 - (1 - speedFactor) * (1 - p)) *
                tiltFactor,
          BrushKind.highlighter => preset.inkVersion >= 3 ? tiltFactor : 1.0,
        }
      : switch (preset.kind) {
          BrushKind.ballpoint => 0.85 + p * 0.3,
          BrushKind.fountain => (0.3 + p * 1.4) * speedFactor,
          BrushKind.pencil => (0.5 + p * 0.75) * tiltFactor,
          BrushKind.brush =>
            (0.15 + math.pow(p, 1.25) * 2.4) * speedFactor * tiltFactor,
          BrushKind.highlighter => 1.0,
        };
  final base = (preset.width * factor).clamp(0.08, 450.0);
  if (preset.inkVersion < 8 ||
      !preset.tiltEnabled ||
      inkTiltSpread(preset) == 0) {
    return base;
  }
  // Open the broad face only over the last third of the physical range.
  final t = (tiltPoint.tilt / (math.pi / 6) - 2).clamp(0.0, 1.0);
  final tilted =
      base * (1 + (_legacyFullFaceGain(preset) - 1) * t * t * (3 - 2 * t));
  if (spreadGain == 1) return tilted;
  final upright = (preset.width * (factor / tiltFactor)).clamp(0.08, 450.0);
  return upright + spreadGain * (tilted - upright);
}

double _legacyFullFaceGain(BrushPreset brush) =>
    !brush.tiltEnabled || brush.inkVersion < 8
    ? 1
    : brush.inkVersion >= 9
    ? 4
    : 2;

double _tiltWidthGain(BrushPreset brush) => brush.inkVersion < 10
    ? 1
    : switch (brush.kind) {
        BrushKind.brush => 2,
        BrushKind.highlighter => 1.5,
        _ => 1,
      };

double _advanceBrushTilt(double angle) {
  const maximum = math.pi / 2;
  final t = (angle / maximum).clamp(0.0, 1.0);
  return maximum * t * (1 + .28 * (1 - t));
}

// Upper bound relative to the v7 full-face footprint.
double inkFullFaceGain(BrushPreset brush) {
  final legacy = _legacyFullFaceGain(brush);
  if (!brush.tiltEnabled) return legacy;
  final spread = _tiltWidthGain(brush);
  return spread == 1
      ? legacy
      : spread * legacy - (spread - 1) / (1 + inkTiltSpread(brush));
}

/// Flutter and the native bridge measure azimuth from +y, while Canvas/PDF
/// ellipses use +x. Stored v1 samples deliberately retain their historical axis.
double inkNibAngle(InkPoint point, BrushPreset preset) {
  if (usesRectangularInkNib(preset)) {
    // Upright hardware azimuth is undefined. Start with a vertical long edge,
    // then smoothly follow the barrel using the rectangle's pi-periodic axis.
    final axis =
        math.atan2(
          math.sin(2 * point.orientation),
          math.cos(2 * point.orientation),
        ) /
        2;
    return math.pi / 2 + axis * _materialSide(point, preset);
  }
  return point.orientation + (preset.inkVersion >= 2 ? math.pi / 2 : 0);
}

/// V5 advances the middle of the tilt range without a trigger threshold or a
/// wider maximum footprint. Raw sensor samples are never rewritten.
double materialTiltAngle(InkPoint point, BrushPreset preset) {
  final angle = point.tilt.clamp(0.0, math.pi / 2);
  if (preset.inkVersion < 5) return angle;
  final t = angle / (math.pi / 2);
  final calibrated = angle * (1 + (1 - t) / 3);
  if (preset.inkVersion >= 7) {
    if (preset.inkVersion >= 8 || preset.kind == BrushKind.pencil) return angle;
    final x = calibrated / (math.pi / 2);
    // Threefold initial gain, decreasing continuously to the physical end stop.
    return calibrated * 3 / (1 + 2 * x);
  }
  const tripleSideResponse = 3.0;
  return preset.inkVersion >= 6
      ? math.min(math.pi / 2, calibrated * tripleSideResponse)
      : calibrated;
}

// Delay broad contact near vertical; the barrel lays down its face gradually.
double _materialSide(InkPoint point, BrushPreset preset) {
  if (!preset.tiltEnabled) return 0;
  final t = materialTiltAngle(point, preset) / (math.pi / 2);
  if (preset.inkVersion >= 8 ||
      (preset.inkVersion >= 7 && preset.kind == BrushKind.pencil)) {
    return t * t;
  }
  return t * t * (3 - 2 * t);
}

double inkTiltSpread(BrushPreset preset) => preset.inkVersion >= 4
    ? switch (preset.kind) {
        BrushKind.pencil => 11,
        BrushKind.brush => 6,
        BrushKind.highlighter => 2.2,
        _ => 0,
      }
    : preset.inkVersion >= 3
    ? switch (preset.kind) {
        BrushKind.brush => 2.5,
        BrushKind.highlighter => .85,
        _ => 1.3,
      }
    : 1.3;

bool usesPaperTooth(BrushPreset brush) =>
    brush.inkVersion >= 3 && brush.kind == BrushKind.pencil;

double inkNibMinorRatio(InkPoint point, BrushPreset preset) =>
    usesRectangularInkNib(preset)
    ? 1 / 3
    : preset.inkVersion >= 4
    ? 1 -
          _materialSide(point, preset) *
              switch (preset.kind) {
                BrushKind.pencil => .55,
                BrushKind.brush => .49,
                BrushKind.highlighter => .57,
                _ => 0.0,
              }
    : preset.tiltEnabled &&
          (preset.kind == BrushKind.pencil ||
              preset.kind == BrushKind.brush ||
              (preset.inkVersion >= 3 && preset.kind == BrushKind.highlighter))
    ? 1 /
          (1 +
              math.sin(point.tilt.clamp(0.0, math.pi / 2)) *
                  inkTiltSpread(preset))
    : 1;

/// v4 marker width is its long edge; the short edge stays exactly one third.
bool usesRectangularInkNib(BrushPreset preset) =>
    preset.inkVersion >= 4 && preset.kind == BrushKind.highlighter;

List<Offset> inkRectangularNib(InkDisplaySample sample, BrushPreset preset) =>
    _rectangularNibAtAngle(sample, inkNibAngle(sample.point, preset));

List<Offset> _rectangularNibAtAngle(InkDisplaySample sample, double angle) {
  final major = Offset(math.cos(angle), math.sin(angle)) * (sample.width / 2);
  final minor = Offset(-math.sin(angle), math.cos(angle)) * (sample.width / 6);
  final center = sample.point.offset;
  return [
    center - major - minor,
    center + major - minor,
    center + major + minor,
    center - major + minor,
  ];
}

/// Convex hull of each pair of nearby rectangular dabs closes all four corner
/// sweeps, including rotation in place. Shared by Canvas, PDF and hit geometry.
Iterable<List<Offset>> inkRectangularSweep(
  InkDisplaySample current,
  InkDisplaySample? previous,
  BrushPreset preset,
) sync* {
  if (previous == null) {
    yield inkRectangularNib(current, preset);
    return;
  }
  final from = inkNibAngle(previous.point, preset);
  final difference = inkNibAngle(current.point, preset) - from;
  final delta =
      math.atan2(math.sin(2 * difference), math.cos(2 * difference)) / 2;
  final count = math.max(1, (delta.abs() / .06).ceil());
  var corners = inkRectangularNib(previous, preset);
  for (var i = 1; i <= count; i++) {
    final next = _rectangularNibAtAngle(
      InkDisplaySample.lerp(previous, current, i / count),
      from + delta * i / count,
    );
    final points = [...corners, ...next]
      ..sort((a, b) {
        final x = a.dx.compareTo(b.dx);
        return x != 0 ? x : a.dy.compareTo(b.dy);
      });
    double turn(Offset a, Offset b, Offset c) =>
        (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
    List<Offset> half(Iterable<Offset> values) {
      final result = <Offset>[];
      for (final point in values) {
        while (result.length >= 2 &&
            turn(result[result.length - 2], result.last, point) <= 0) {
          result.removeLast();
        }
        result.add(point);
      }
      return result;
    }

    final lower = half(points), upper = half(points.reversed);
    yield [...lower.take(lower.length - 1), ...upper.take(upper.length - 1)];
    corners = next;
  }
}

/// Display-only axis unwrapping; saved hardware azimuth is untouched.
InkPoint inkGeometryPoint(
  InkPoint point,
  InkPoint? previous,
  BrushPreset preset,
) {
  if (previous == null || !usesRectangularInkNib(preset)) return point;
  final difference = point.orientation - previous.orientation;
  final delta =
      math.atan2(math.sin(2 * difference), math.cos(2 * difference)) / 2;
  return point.copyWith(orientation: previous.orientation + delta);
}

double _angleDelta(double from, double to) =>
    math.atan2(math.sin(to - from), math.cos(to - from));

bool sameInkGeometrySample(InkPoint a, InkPoint b) =>
    (a.offset - b.offset).distanceSquared < 1e-16 &&
    (a.pressure - b.pressure).abs() < 1e-8 &&
    (a.tilt - b.tilt).abs() < 1e-8 &&
    _angleDelta(a.orientation, b.orientation).abs() < 1e-8;

/// A derived display sample. These values never replace a new stroke's raw
/// hardware samples in its saved NoteObject.
class InkDisplaySample {
  const InkDisplaySample(this.point, this.width);
  final InkPoint point;
  final double width;

  static InkDisplaySample lerp(
    InkDisplaySample a,
    InkDisplaySample b,
    double t,
  ) => InkDisplaySample(
    InkPoint.lerp(a.point, b.point, t).copyWith(
      orientation:
          a.point.orientation +
          _angleDelta(a.point.orientation, b.point.orientation) * t,
    ),
    a.width + (b.width - a.width) * t,
  );
}

/// Quadratic midpoint spline: all controls stay in the original sample hull.
/// Adjacent curves have equal tangent vectors at their shared midpoint, so
/// sparse input turns into a continuous curve without Catmull-Rom overshoot.
class InkBezierSegment {
  const InkBezierSegment(this.start, this.control, this.end);
  final InkDisplaySample start, control, end;

  static const double targetError = 0.18;
  static const int maxSubdivisions = 64;

  InkDisplaySample at(double t) => InkDisplaySample.lerp(
    InkDisplaySample.lerp(start, control, t),
    InkDisplaySample.lerp(control, end, t),
    t,
  );

  double get chordError =>
      (control.point.offset * 2 - start.point.offset - end.point.offset)
          .distance /
      4;

  /// Power-of-two subdivision includes a U-turn's midpoint. The hard ceiling
  /// bounds input work even for pathological imported coordinates. Normal page
  /// strokes target <0.18 document pixels; extreme gaps can use a coarser mesh.
  int get subdivisions {
    final widthError = (2 * control.width - start.width - end.width).abs() / 4;
    final angle = math.max(
      _angleDelta(start.point.orientation, control.point.orientation).abs(),
      _angleDelta(control.point.orientation, end.point.orientation).abs(),
    );
    var count = 1;
    while (count < maxSubdivisions &&
        (math.max(chordError, widthError) / (count * count) > targetError ||
            angle / count > 0.16)) {
      count *= 2;
    }
    return count;
  }

  /// Excludes start so callers can append one shared nib only at each join.
  Iterable<InkDisplaySample> get samples sync* {
    final count = subdivisions;
    for (var i = 1; i <= count; i++) {
      yield at(i / count);
    }
  }
}

/// Fraction of an adjacent edge rounded around each original corner.
/// Invalid programmatic input uses the backward-compatible default.
double inkSmoothingRadius(double strength) =>
    (strength.isFinite ? strength.clamp(0.0, 1.0) : 1.0) / 2;

typedef InkDisplayEdge = void Function(InkDisplaySample, InkDisplaySample?);

/// Incremental hardware normalization and midpoint-spline edges. Consumers own
/// their output; only two controls and the replaceable pen-tip tail are kept.
class InkDisplaySampler {
  InkDisplaySampler(double smoothing) : radius = inkSmoothingRadius(smoothing);
  final double radius;
  InkDisplaySample? _hardwareSample;
  InkDisplaySample? _last, _beforeLast;
  InkDisplaySample? tailStart, tailEnd;

  void copyFrom(InkDisplaySampler source) {
    _hardwareSample = source._hardwareSample;
    _last = source._last;
    _beforeLast = source._beforeLast;
    tailStart = source.tailStart;
    tailEnd = source.tailEnd;
  }

  /// Duplicate pointer-up samples retain the evaluated width but advance time.
  bool _evaluate(InkPoint point, BrushPreset brush) {
    final previous = _hardwareSample;
    point = inkGeometryPoint(point, previous?.point, brush);
    final duplicate =
        previous != null && sameInkGeometrySample(previous.point, point);
    _hardwareSample = InkDisplaySample(
      point,
      duplicate ? previous.width : inkPointWidth(point, previous?.point, brush),
    );
    return !duplicate;
  }

  bool addPoint(InkPoint point, BrushPreset brush, InkDisplayEdge append) {
    if (!_evaluate(point, brush)) {
      _last = _hardwareSample;
      return false;
    }
    addSample(_hardwareSample!, append);
    return true;
  }

  /// A null sink counts edges only: compaction rejects oversized meshes
  /// without allocating flattened samples or reimplementing the spline.
  int addSample(
    InkDisplaySample sample,
    InkDisplayEdge? append, {
    int? maxEdges,
  }) {
    final last = _last, before = _beforeLast;
    _beforeLast = last;
    _last = sample;
    if (maxEdges != null && maxEdges < 1) return 0;
    if (last == null || radius == 0) {
      append?.call(sample, last);
      return 1;
    }
    final midpoint = InkDisplaySample.lerp(last, sample, radius);
    tailStart = midpoint;
    tailEnd = sample;
    if (before == null) {
      append?.call(midpoint, last);
      return 1;
    }
    var previous = InkDisplaySample.lerp(before, last, radius);
    final start = radius < .5
        ? InkDisplaySample.lerp(last, before, radius)
        : previous;
    final curve = InkBezierSegment(start, last, midpoint);
    final count = curve.subdivisions;
    final edges = count + (radius < .5 ? 1 : 0);
    if (maxEdges != null && edges > maxEdges) return 0;
    if (append == null) return edges;
    if (radius < .5) {
      append(start, previous);
      previous = start;
    }
    for (var i = 1; i <= count; i++) {
      final next = curve.at(i / count);
      append(next, previous);
      previous = next;
    }
    return edges;
  }

  /// Consume completed hardware input without a normalized intermediate list.
  /// One delayed control preserves the timestamp of repeated pointer-up events.
  bool addPoints(
    Iterable<InkPoint> points,
    BrushPreset brush,
    InkDisplayEdge append, {
    int? maxSamples,
    void Function(InkPoint)? onPoint,
  }) {
    var count = 0;
    bool settle(InkDisplaySample sample) {
      final edges = addSample(
        sample,
        append,
        maxEdges: maxSamples == null ? null : maxSamples - count,
      );
      count += edges;
      return edges != 0;
    }

    for (final point in points) {
      onPoint?.call(point);
      final previous = _hardwareSample;
      if (_evaluate(point, brush) && previous != null && !settle(previous)) {
        return false;
      }
    }
    if (_hardwareSample case final sample?) {
      if (!settle(sample)) return false;
    }
    if (tailEnd case final tail?) {
      if (maxSamples != null && count >= maxSamples) return false;
      append(tail, tailStart);
    }
    return true;
  }

  void clear() {
    _hardwareSample = _last = _beforeLast = null;
    tailStart = tailEnd = null;
  }
}

/// Shared geometry for raster/Canvas, PDF vectors, selection, and erasing.
/// The first and last samples are reached exactly, including two-point lines.
List<InkDisplaySample> inkDisplaySamples(NoteObject object) =>
    _sampleInkObject(object)!;

/// Smooth already evaluated nib samples. Used by rendering and by the completed
/// stroke compactor's before/after check; widths must be computed from the real
/// timestamps before calling this function.
List<InkDisplaySample> smoothInkDisplaySamples(
  List<InkDisplaySample> raw,
  double smoothing,
) {
  if (raw.length < 2 || inkSmoothingRadius(smoothing) == 0) return raw;
  final sampler = InkDisplaySampler(smoothing);
  final result = <InkDisplaySample>[];
  void append(InkDisplaySample sample, InkDisplaySample? previous) =>
      result.add(sample);
  for (final sample in raw) {
    sampler.addSample(sample, append);
  }
  result.add(sampler.tailEnd!);
  return result;
}

/// Same production tessellation, with an output allocation ceiling. Callers
/// must separately bound raw-point processing; repeated input samples may
/// collapse before tessellation. A rejected curve is never subdivided first.
List<InkDisplaySample>? inkDisplaySamplesWithinBudget(
  NoteObject object, {
  required int maxSamples,
}) {
  if (maxSamples < 1) return null;
  return _sampleInkObject(object, maxSamples: maxSamples);
}

List<InkDisplaySample>? _sampleInkObject(NoteObject object, {int? maxSamples}) {
  final sampler = InkDisplaySampler(object.smoothing);
  final brush = object.brushPreset;
  final result = <InkDisplaySample>[];
  void append(InkDisplaySample sample, InkDisplaySample? previous) =>
      result.add(sample);
  if (!sampler.addPoints(
    object.points,
    brush,
    append,
    maxSamples: maxSamples,
  )) {
    return null;
  }
  return result;
}

/// Legacy pencil specks are anchored to the same smoothed samples during
/// preview, recording, selection measurement and export.
bool usesInkGrainDots(BrushPreset brush) =>
    brush.kind == BrushKind.pencil &&
    brush.width > 1.5 &&
    !usesPaperTooth(brush);

Iterable<(Offset, double)> inkGrainDots(NoteObject object) {
  final brush = object.brushPreset;
  if (!usesInkGrainDots(brush)) return const [];
  final builder = InkGrainBuilder(brush);
  for (final point in object.points) {
    builder.add(point);
  }
  return builder.dots;
}

/// Live pencil texture without rebuilding every earlier anchor on each frame.
/// Only the previous endpoint can change when a new sample arrives. The view
/// is read-only and backed by the builder; consumers must not retain snapshots.
class InkGrainBuilder {
  InkGrainBuilder(this.brush);
  final BrushPreset brush;
  final List<(Offset, double)> _dots = [];
  List<(Offset, double)>? _previewPrefix;
  int _prefixLength = 0;
  late final List<(Offset, double)> dots = UnmodifiableListView(
    _InkGrainView(this),
  );
  InkDisplaySample? _last, _beforeLast;
  int sampleCount = 0, generatedDots = 0;

  /// Shares settled dots, replacing at most the last dot when the tail bends.
  /// Discard this view before changing the source builder.
  InkGrainBuilder previewContinuation() => InkGrainBuilder(brush)
    .._previewPrefix = dots
    .._prefixLength = dots.length
    .._last = _last
    .._beforeLast = _beforeLast
    ..sampleCount = sampleCount;

  (Offset, double) _dot(InkDisplaySample sample, int index) {
    generatedDots++;
    final angle = sample.point.orientation + index * 2.399963;
    return (
      sample.point.offset +
          Offset(math.cos(angle), math.sin(angle)) * sample.width * 0.23,
      math.max(0.12, sample.width * 0.07),
    );
  }

  void add(InkPoint point) {
    if (!usesInkGrainDots(brush)) return;
    final last = _last;
    if (last != null && sameInkGeometrySample(last.point, point)) {
      _last = InkDisplaySample(point, last.width);
      return;
    }
    final current = InkDisplaySample(
      point,
      inkPointWidth(point, last?.point, brush),
    );
    final previousIndex = sampleCount - 1;
    if (previousIndex > 0 && previousIndex % 3 == 0) {
      final radius = inkSmoothingRadius(brush.smoothing);
      final smoothed = InkBezierSegment(
        InkDisplaySample.lerp(last!, _beforeLast!, radius),
        last,
        InkDisplaySample.lerp(last, current, radius),
      ).at(0.5);
      final dot = _dot(smoothed, previousIndex);
      if (_dots.isNotEmpty) {
        _dots[_dots.length - 1] = dot;
      } else {
        _prefixLength--;
        _dots.add(dot);
      }
    }
    if (sampleCount % 3 == 0) _dots.add(_dot(current, sampleCount));
    _beforeLast = last;
    _last = current;
    sampleCount++;
  }

  void clear() {
    _dots.clear();
    _previewPrefix = null;
    _prefixLength = 0;
    _last = _beforeLast = null;
    sampleCount = generatedDots = 0;
  }
}

class _InkGrainView extends ListBase<(Offset, double)> {
  _InkGrainView(this.builder);
  final InkGrainBuilder builder;
  @override
  int get length => builder._prefixLength + builder._dots.length;
  @override
  set length(int value) => throw UnsupportedError('Read-only grain view');
  @override
  (Offset, double) operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return index < builder._prefixLength
        ? builder._previewPrefix![index]
        : builder._dots[index - builder._prefixLength];
  }

  @override
  void operator []=(int index, (Offset, double) value) =>
      throw UnsupportedError('Read-only grain view');
}

/// A bounded wash-style tone ladder: a new tilted brush becomes lighter locally.
/// The existing width/nib tilt response is deliberately unchanged.
const inkToneLevels = [0.45, 0.53, 0.61, 0.69, 0.77, 0.85, 0.93, 1.0];
// 32 bounded shared paths: <=5 alpha units per step at pencil's .76 opacity
// and <=5 for brush wash, without raster masks or per-dab compositing.
const inkMaterialToneCount = 32;
final _pencilToneLevels = List<double>.unmodifiable(
  List.generate(
    inkMaterialToneCount,
    (i) => .18 + .82 * i / (inkMaterialToneCount - 1),
  ),
);
final _brushToneLevels = List<double>.unmodifiable(
  List.generate(
    inkMaterialToneCount,
    (i) => .45 + .55 * i / (inkMaterialToneCount - 1),
  ),
);
List<double> inkToneLevelsFor(BrushPreset brush) => brush.inkVersion < 2
    ? inkToneLevels
    : brush.kind == BrushKind.pencil
    ? _pencilToneLevels
    : _brushToneLevels;
bool usesInkTones(BrushPreset brush) =>
    usesTiltShading(brush) ||
    (brush.inkVersion >= 8 &&
        brush.kind == BrushKind.highlighter &&
        (brush.tiltEnabled || brush.pressureEnabled)) ||
    (brush.inkVersion >= 2 && brush.kind == BrushKind.pencil);
double inkOpacity(BrushPreset brush) =>
    (brush.opacity *
            switch (brush.kind) {
              BrushKind.pencil => .76,
              BrushKind.highlighter => .38,
              _ => 1.0,
            })
        .clamp(0.0, 1.0);
double inkDensity(InkPoint point, BrushPreset brush) {
  if (brush.inkVersion >= 2 && brush.kind == BrushKind.pencil) {
    final p = brush.pressureEnabled ? point.pressure.clamp(0.0, 1.0) : .5;
    if (brush.inkVersion >= 7) {
      final face = _materialSide(point, brush);
      return ((.22 + .78 * math.pow(p, .8)) * (1 - .28 * face * face)).clamp(
        .18,
        1.0,
      );
    }
    final side = brush.tiltEnabled
        ? math.sin(materialTiltAngle(point, brush))
        : 0;
    return ((.22 + .78 * math.pow(p, .8)) *
            (1 - (brush.inkVersion >= 3 ? .28 : .22) * side))
        .clamp(.18, 1.0);
  }
  if (brush.inkVersion >= 8 &&
      (usesTiltShading(brush) || brush.kind == BrushKind.highlighter)) {
    var p = brush.pressureEnabled ? point.pressure.clamp(0.0, 1.0) : 1.0;
    if (brush.inkVersion >= 10 && brush.kind == BrushKind.brush) {
      p += .65 * p * (1 - p) * (2 * p - 1);
    }
    final side = _materialSide(point, brush);
    return .45 + .55 * (.5 + .5 * p) * (1 - side * side);
  }
  return usesTiltShading(brush)
      ? 1 - .55 * math.sin(materialTiltAngle(point, brush))
      : 1;
}

bool usesTiltShading(BrushPreset brush) =>
    brush.kind == BrushKind.brush && brush.tiltEnabled && brush.tiltShading;
double inkTiltDensity(InkPoint point) =>
    1 - .55 * math.sin(point.tilt.clamp(0.0, math.pi / 2));

/// Alpha increments compose to opacity * density, not repeated dab buildup.
double inkToneAlpha(
  double opacity,
  int level, [
  List<double> levels = inkToneLevels,
]) {
  final previous = level == 0 ? 0.0 : opacity * levels[level - 1];
  return previous >= 1
      ? 0
      : ((opacity * levels[level] - previous) / (1 - previous)).clamp(0.0, 1.0);
}

/// Clip a display edge to a tone's density threshold. Both raster and vector
/// export use these same page-local samples, without Path.combine/pixel scans.
(InkDisplaySample, InkDisplaySample?)? clipInkToneEdge(
  InkDisplaySample current,
  InkDisplaySample? previous,
  double threshold, [
  BrushPreset? brush,
]) {
  final end = brush == null
      ? inkTiltDensity(current.point)
      : inkDensity(current.point, brush);
  if (previous == null) {
    return end + 1e-12 >= threshold ? (current, null) : null;
  }
  final start = brush == null
      ? inkTiltDensity(previous.point)
      : inkDensity(previous.point, brush);
  if (start + 1e-12 >= threshold && end + 1e-12 >= threshold) {
    return (current, previous);
  }
  if (start + 1e-12 < threshold && end + 1e-12 < threshold) return null;
  final t = ((threshold - start) / (end - start)).clamp(0.0, 1.0);
  final cut = InkDisplaySample.lerp(previous, current, t);
  return end >= threshold ? (current, cut) : (cut, previous);
}

/// Clip one display edge into an exclusive density band. Density is linear
/// along that edge, matching the PDF threshold cuts, not re-evaluated at cuts.
(InkDisplaySample, InkDisplaySample?)? clipInkDensityBand(
  InkDisplaySample current,
  InkDisplaySample? previous,
  double startDensity,
  double endDensity,
  double low,
  double high,
) {
  if (previous == null || (endDensity - startDensity).abs() < 1e-12) {
    return endDensity >= low - 1e-12 && endDensity < high
        ? (current, previous)
        : null;
  }
  final a = (low - startDensity) / (endDensity - startDensity);
  final b = (high - startDensity) / (endDensity - startDensity);
  final start = math.max(0.0, math.min(a, b));
  final end = math.min(1.0, math.max(a, b));
  if (start >= end) return null;
  return (
    InkDisplaySample.lerp(previous, current, end),
    InkDisplaySample.lerp(previous, current, start),
  );
}

/// PDFium's 8-bit source-over truncates the remaining background at each wash.
/// Quantize against the actual remaining value to avoid many faint layers
/// becoming darker than the single Canvas density fill.
double inkPdfToneAlpha(double opacity, int level, List<double> levels) {
  if (identical(levels, inkToneLevels)) {
    return inkToneAlpha(opacity, level, levels);
  }
  var remaining = 255;
  var source = 0;
  for (var i = 0; i <= level; i++) {
    final target = ((1 - opacity * levels[i]) * 255).round().clamp(0, 255);
    source = remaining == 0
        ? 0
        : ((remaining - target) * 255 / remaining).floor().clamp(0, 255);
    remaining = (remaining * (255 - source) / 255).floor();
  }
  return source / 255;
}

/// Stroke-local paper lattice. Each display edge visits at most 256 columns
/// and 96 rows; pathological imported gaps coarsen, never scan their full area.
/// Empty cells are exposed paper, not dark dots over an opaque graphite bed.
Iterable<Rect> inkPaperGrains(
  InkDisplaySample current,
  InkDisplaySample? previous,
  BrushPreset brush,
  Offset origin, {
  Rect? viewport,
  Set<Rect>? includedGrains,
}) sync* {
  final a = previous ?? current;
  final delta = current.point.offset - a.point.offset;
  final radius = math.max(a.width, current.width) / 2;
  final horizontal = delta.dx.abs() >= delta.dy.abs();
  final baseCell = math.min(.9, brush.width * .36).clamp(.12, .9);
  final length = horizontal ? delta.dx.abs() : delta.dy.abs();
  final cell = math.max(
    baseCell,
    math.max((length + radius * 2) / 252, radius * 2 / 90),
  );
  final first = horizontal ? a.point.x - origin.dx : a.point.y - origin.dy;
  final last = horizontal
      ? current.point.x - origin.dx
      : current.point.y - origin.dy;
  final acrossOrigin = horizontal ? origin.dy : origin.dx;
  var lo = ((math.min(first, last) - radius) / cell).floor();
  var hi = ((math.max(first, last) + radius) / cell).ceil();
  // The ellipse plus its jitter extends less than two cells from the grid
  // center. Antialias padding belongs to the caller's target raster scale.
  final visible = viewport?.inflate(cell * 2);
  if (visible != null) {
    final alongOrigin = horizontal ? origin.dx : origin.dy;
    lo = math.max(
      lo,
      (((horizontal ? visible.left : visible.top) - alongOrigin) / cell)
          .floor(),
    );
    hi = math.min(
      hi,
      (((horizontal ? visible.right : visible.bottom) - alongOrigin) / cell)
          .ceil(),
    );
  }
  for (var column = lo; column <= hi; column++) {
    final along = (column + .5) * cell;
    final t = (last - first).abs() < 1e-10
        ? 0.0
        : ((along - first) / (last - first)).clamp(0.0, 1.0);
    final sample = InkDisplaySample.lerp(a, current, t);
    final center = horizontal ? sample.point.y : sample.point.x;
    var low = ((center - radius - acrossOrigin) / cell).floor();
    var high = ((center + radius - acrossOrigin) / cell).ceil();
    if (visible != null) {
      low = math.max(
        low,
        (((horizontal ? visible.top : visible.left) - acrossOrigin) / cell)
            .floor(),
      );
      high = math.min(
        high,
        (((horizontal ? visible.bottom : visible.right) - acrossOrigin) / cell)
            .ceil(),
      );
    }
    // All rows in this column use the same interpolated hardware sample.
    // Reuse its nib/coverage values; cell seeds and jitter remain per row.
    final side = brush.tiltEnabled
        ? math.sin(sample.point.tilt.clamp(0.0, math.pi / 2))
        : 0.0;
    final paperFace = brush.inkVersion >= 4
        ? _materialSide(sample.point, brush)
        : 0.0;
    // Pressure seats the graphite in the paper; the face opens up later
    // than the footprint, so modest tilt still produces a cohesive line.
    final toothFace = brush.inkVersion >= 7 ? paperFace * paperFace : paperFace;
    final load = brush.pressureEnabled
        ? sample.point.pressure.clamp(0.0, 1.0)
        : .5;
    final coverage = brush.inkVersion >= 7
        ? (.89 + .10 * load) * (1 - .50 * toothFace)
        : brush.inkVersion >= 4
        ? .99 - .49 * paperFace
        : .88 - .30 * side;
    final angle = inkNibAngle(sample.point, brush);
    final c = math.cos(angle), sn = math.sin(angle);
    final major = sample.width / 2;
    final minor = major * inkNibMinorRatio(sample.point, brush);
    final majorSquared = major * major, minorSquared = minor * minor;
    final centerPoint = sample.point.offset;
    for (var row = low; row <= high; row++) {
      final x = horizontal ? column : row;
      final y = horizontal ? row : column;
      // Integer arithmetic stays within JS's exact integer range on web.
      final seed =
          (((x % 65521) * 73856093) ^ ((y % 65521) * 19349663)) & 0x7fffffff;
      final noise = (seed % 997) / 997;
      if (noise > coverage) continue;
      final jitterX = ((seed ~/ 997) % 101) / 101;
      final jitterY = ((seed ~/ 100697) % 103) / 103;
      final point =
          origin +
          Offset(
            (x + .2 + jitterX * .6) * cell,
            (y + .2 + jitterY * .6) * cell,
          );
      final size = brush.inkVersion >= 4
          ? cell * (1.35 - .64 * toothFace) * (.78 + .5 * jitterY)
          : cell * (.56 + .48 * jitterY) * (1 - side * .18);
      Rect? grain;
      if (includedGrains != null) {
        grain = Rect.fromCenter(
          center: point,
          width: size,
          height: size * (.62 + .5 * jitterX),
        );
        if (includedGrains.contains(grain)) continue;
      }
      final relative = point - centerPoint;
      final u = relative.dx * c + relative.dy * sn;
      final v = -relative.dx * sn + relative.dy * c;
      // The final silhouette clip trims the grains that touch the nib edge.
      final radial = u * u / majorSquared + v * v / minorSquared;
      if (radial > 1.2) continue;
      // On its face the lead catches the paper unevenly. Thin out the rim
      // instead of outlining a pale, sharply clipped rectangle.
      if (brush.inkVersion >= 4 &&
          radial > .36 &&
          noise >
              coverage *
                  (1 - paperFace * ((radial - .36) / .84).clamp(0.0, 1.0))) {
        continue;
      }
      grain ??= Rect.fromCenter(
        center: point,
        width: size,
        height: size * (.62 + .5 * jitterX),
      );
      if (viewport == null || grain.overlaps(viewport)) {
        includedGrains?.add(grain);
        yield grain;
      }
    }
  }
}

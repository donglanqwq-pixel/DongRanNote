import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'convex_hull.dart';
import 'geometry.dart';
import 'models.dart';
import 'ink_smoothing.dart';
import 'ink_batch_cache.dart';
import 'eraser_segment_index.dart';
import 'ink_wash.dart';

export 'ink_smoothing.dart';
export 'ink_wash.dart';

/// Converts document-coordinate samples to an independently transformable ink
/// object. Raw timing, pressure, tilt and azimuth are retained for re-rendering.
NoteObject createInkStroke(
  List<InkPoint> samples,
  BrushPreset brush, {
  String? id,
}) {
  if (samples.isEmpty) throw ArgumentError('笔迹至少需要一个采样点');
  final bounds = boundsOfPoints(samples.map((p) => p.offset));
  return NoteObject(
    id: id ?? newId('ink'),
    type: ObjectType.ink,
    position: bounds.topLeft,
    width: math.max(0.01, bounds.width),
    height: math.max(0.01, bounds.height),
    points: samples.map((p) => p.translated(-bounds.topLeft)).toList(),
    brush: brush.kind,
    color: brush.color,
    strokeWidth: brush.width,
    opacity: brush.opacity,
    pressureEnabled: brush.pressureEnabled,
    speedEnabled: brush.speedEnabled,
    tiltEnabled: brush.tiltEnabled,
    tiltShading: brush.tiltShading,
    inkVersion: brush.inkVersion,
    smoothing: brush.smoothing,
  );
}

void _addNib(Path path, InkPoint point, double width, BrushPreset preset) {
  if (usesRectangularInkNib(preset)) {
    path.addPolygon(
      inkRectangularNib(InkDisplaySample(point, width), preset),
      true,
    );
    return;
  }
  final radius = width / 2, minor = radius * inkNibMinorRatio(point, preset);
  if ((radius - minor).abs() < 0.00001) {
    path.addOval(Rect.fromCircle(center: point.offset, radius: radius));
    return;
  }
  final c = math.cos(inkNibAngle(point, preset)),
      s = math.sin(inkNibAngle(point, preset));
  final ellipse = Path()
    ..addOval(Rect.fromLTRB(-radius, -minor, radius, minor));
  // Add the rotated oval directly. Keep the same matrix values without an
  // intermediate transformed Path or a copied 16-element source list.
  final transform = Float64List(16)
    ..[0] = c
    ..[1] = s
    ..[4] = -s
    ..[5] = c
    ..[10] = 1
    ..[12] = point.x
    ..[13] = point.y
    ..[15] = 1;
  path.addPath(ellipse, Offset.zero, matrix4: transform);
}

Offset inkNibSupport(
  InkPoint point,
  double width,
  Offset normal,
  BrushPreset preset,
) {
  final major = width / 2, minor = major * inkNibMinorRatio(point, preset);
  final axis = Offset(
    math.cos(inkNibAngle(point, preset)),
    math.sin(inkNibAngle(point, preset)),
  );
  final crossAxis = Offset(-axis.dy, axis.dx);
  final n1 = dot(normal, axis), n2 = dot(normal, crossAxis);
  if (usesRectangularInkNib(preset)) {
    return axis * (major * n1.sign) + crossAxis * (minor * n2.sign);
  }
  final denominator = math.sqrt(
    major * major * n1 * n1 + minor * minor * n2 * n2,
  );
  if (denominator < 1e-10) return Offset.zero;
  return axis * (major * major * n1 / denominator) +
      crossAxis * (minor * minor * n2 / denominator);
}

void _appendDisplayEdge(
  Path path,
  InkDisplaySample sample,
  InkDisplaySample? prior,
  BrushPreset preset,
) {
  if (usesRectangularInkNib(preset)) {
    for (final polygon in inkRectangularSweep(sample, prior, preset)) {
      path.addPolygon(polygon, true);
    }
    return;
  }
  final point = sample.point;
  _addNib(path, point, sample.width, preset);
  if (prior == null) return;
  final previous = prior.point;
  final delta = point.offset - previous.offset;
  if (delta.distance < 0.00001) return;
  final normal = Offset(-delta.dy, delta.dx) / delta.distance;
  // These two nibs are circles at every tilt. The support point in a unit
  // direction is simply radius * direction; no azimuth rotation is required.
  final round =
      preset.kind == BrushKind.fountain || preset.kind == BrushKind.ballpoint;
  final priorNib = round
      ? normal * (prior.width / 2)
      : inkNibSupport(previous, prior.width, normal, preset);
  final currentNib = round
      ? normal * (sample.width / 2)
      : inkNibSupport(point, sample.width, normal, preset);
  path.moveTo(previous.x - priorNib.dx, previous.y - priorNib.dy);
  path.lineTo(point.x - currentNib.dx, point.y - currentNib.dy);
  path.lineTo(point.x + currentNib.dx, point.y + currentNib.dy);
  path.lineTo(previous.x + priorNib.dx, previous.y + priorNib.dy);
  path.close();
}

/// Incremental midpoint spline with an immediate pen-tip tail.
///
/// Each input settles at most one curve (<=64 flattened edges) and replaces
/// one straight tail. Numeric geometry construction is O(n), never a replay of
/// all previous samples. The painter lazily obtains one combined Path per
/// frame, which keeps translucent ink in one fill without dark overlap bands.
class InkOutlineBuilder {
  InkOutlineBuilder(this.brush, {this.viewport, this.viewportPadding = 2}) {
    if (usesInkTones(brush)) {
      _tones = [
        for (final level
            in (usesBrushWash(brush)
                    ? brushWashLevels
                    : inkToneLevelsFor(brush))
                .skip(brush.inkVersion >= 2 ? 0 : 1))
          _InkLayer(level),
      ];
    }
  }
  List<_InkLayer> _tones = [];

  /// Object-local material window. Spline state and the silhouette retain all
  /// samples; only density/material work outside the conservative edge is cut.
  final Rect? viewport;

  /// Object-local antialias margin supplied by the material's target raster.
  final double viewportPadding;
  bool _deferPaperGrains = false;
  bool _captureDisplayEdges = false;
  final List<(InkDisplaySample, InkDisplaySample?)> _stableDisplayEdges = [],
      _tailDisplayEdges = [];
  final List<_InkPaperWork> _paperWork = [];
  Iterable<Path> get tonePaths sync* {
    _finishTip();
    if (brush.inkVersion < 2 || !usesInkTones(brush)) yield path;
    for (final tone in _tones) {
      yield tone.path;
    }
  }

  void _append(
    InkDisplaySample current,
    InkDisplaySample? previous, {
    bool tip = false,
  }) {
    if (_captureDisplayEdges) {
      (tip ? _tailDisplayEdges : _stableDisplayEdges).add((current, previous));
    }
    // Keep the complete clip silhouette: changing its native subpath set can
    // alter antialiased coverage even where the omitted edges are not visible.
    _appendDisplayEdge(
      tip ? _outline.tail : _outline.stable,
      current,
      previous,
      brush,
    );
    if (_tones.isNotEmpty) _appendMaterial(current, previous, tip: tip);
  }

  void _appendMaterial(
    InkDisplaySample current,
    InkDisplaySample? previous, {
    bool tip = false,
  }) {
    if (usesPaperTooth(brush) && viewport != null) {
      final visible = viewport!;
      final prior = previous ?? current;
      final delta = current.point.offset - prior.point.offset;
      final radius = math.max(prior.width, current.width) / 2;
      // Only pencil uses paper tooth. Match the grain generator's maximum
      // cell radius before rejecting an entire density edge.
      final baseCell = math.min(.9, brush.width * .36).clamp(.12, .9);
      final length = math.max(delta.dx.abs(), delta.dy.abs());
      final cell = math.max(
        baseCell,
        math.max((length + radius * 2) / 252, radius * 2 / 90),
      );
      final margin = radius + cell * 3;
      if (!Rect.fromPoints(
        prior.point.offset,
        current.point.offset,
      ).inflate(margin + viewportPadding).overlaps(visible)) {
        viewportCulledEdges++;
        return;
      }
    }
    if (usesBrushWash(brush)) {
      final wash = BrushWashSegment(current, previous, brush, _paperOrigin!);
      for (final tone in _tones) {
        final edge = wash.at(tone.threshold);
        if (edge != null) {
          _appendDisplayEdge(
            tip ? tone.tail : tone.stable,
            edge.$1,
            edge.$2,
            brush,
          );
          densityGeometryEdges++;
        }
        tone.snapshot = null;
      }
      return;
    }
    // v1 retains its cumulative historical washes. v2 writes only the
    // intersected density bins; one edge never fans out into every darker path.
    if (brush.inkVersion >= 2) {
      final levels = inkToneLevelsFor(brush);
      final a = inkDensity(previous?.point ?? current.point, brush);
      final b = inkDensity(current.point, brush);
      final step = levels[1] - levels[0];
      final first = ((math.min(a, b) - levels.first) / step + 1e-9)
          .floor()
          .clamp(0, levels.length - 1);
      final last = ((math.max(a, b) - levels.first) / step + 1e-9)
          .floor()
          .clamp(0, levels.length - 1);
      for (var i = first; i <= last; i++) {
        final edge = clipInkDensityBand(
          current,
          previous,
          a,
          b,
          levels[i],
          i == levels.length - 1 ? 1.000001 : levels[i + 1],
        );
        if (edge == null) continue;
        final tone = _tones[i];
        final target = tip ? tone.tail : tone.stable;
        if (usesPaperTooth(brush)) {
          final work = _InkPaperWork(
            target,
            InkDisplaySample(
              edge.$1.point.translated(-_paperOrigin!),
              edge.$1.width,
            ),
            edge.$2 == null
                ? null
                : InkDisplaySample(
                    edge.$2!.point.translated(-_paperOrigin!),
                    edge.$2!.width,
                  ),
          );
          if (_deferPaperGrains) {
            _paperWork.add(work);
          } else {
            for (final grain in _paperGrains(work)) {
              target.addOval(grain);
              paperGrainCount++;
            }
          }
        } else {
          _appendDisplayEdge(target, edge.$1, edge.$2, brush);
        }
        densityGeometryEdges++;
        tone.snapshot = null;
      }
    } else {
      for (final tone in _tones) {
        final edge = clipInkToneEdge(current, previous, tone.threshold, brush);
        if (edge != null) {
          _appendDisplayEdge(
            tip ? tone.tail : tone.stable,
            edge.$1,
            edge.$2,
            brush,
          );
          densityGeometryEdges++;
        }
        tone.snapshot = null;
      }
    }
  }

  Iterable<Rect> _paperGrains(
    _InkPaperWork work, {
    Set<Rect>? includedGrains,
  }) => inkPaperGrains(
    work.current,
    work.previous,
    brush,
    Offset.zero,
    viewport: viewport?.inflate(viewportPadding).shift(-paperOrigin),
    includedGrains: includedGrains,
  );

  Iterable<void> _fillPaper(_InkWorkBudget? budget) sync* {
    final included = viewport == null ? null : <Path, Set<Rect>>{};
    for (final work in _paperWork) {
      var count = 0;
      for (final grain in _paperGrains(
        work,
        includedGrains: included?.putIfAbsent(work.target, () => <Rect>{}),
      )) {
        work.target.addOval(grain);
        paperGrainCount++;
        // Bound checks/awaits, while preserving each tone's original Path.
        if (budget != null && ++count % 64 == 0 && budget.exhausted) yield null;
      }
      if (budget?.exhausted ?? false) yield null;
    }
    _paperWork.clear();
  }

  Offset? _paperOrigin;
  Offset get paperOrigin => _paperOrigin ?? Offset.zero;
  int paperGrainCount = 0;
  final BrushPreset brush;
  final _outline = _InkLayer();
  late final _sampler = InkDisplaySampler(brush.smoothing);
  int sampleCount = 0, geometryEdges = 0;
  int densityGeometryEdges = 0;
  int viewportCulledEdges = 0;
  int get totalGeometryEdges => geometryEdges + densityGeometryEdges;

  Path get path {
    _finishTip();
    return _outline.path;
  }

  /// Borrow the settled prefix and continue only its replaceable tail. The
  /// caller must discard this view before adding to or clearing the source.
  /// No earlier samples or density geometry are regenerated.
  InkOutlineBuilder previewContinuation() {
    final next =
        InkOutlineBuilder(
            brush,
            viewport: viewport,
            viewportPadding: viewportPadding,
          )
          .._paperOrigin = _paperOrigin
          ..sampleCount = sampleCount;
    next._sampler.copyFrom(_sampler);
    next._outline.borrow(_outline);
    for (var i = 0; i < _tones.length; i++) {
      next._tones[i].borrow(_tones[i]);
    }
    return next;
  }

  // Only a visible frame needs a tip. A burst of samples replaces these
  // endpoints without building disposable paths for intermediate positions.
  void _finishTip() {
    if (_sampler.tailEnd case final end?) {
      _outline.resetTail();
      for (final tone in _tones) {
        tone.resetTail();
      }
      _append(end, _sampler.tailStart, tip: true);
      _sampler.tailStart = _sampler.tailEnd = null;
      geometryEdges++;
    }
  }

  void _appendStable(InkDisplaySample sample, InkDisplaySample? previous) {
    _append(sample, previous);
    if (previous != null) geometryEdges++;
  }

  void add(InkPoint point) {
    _paperOrigin ??= point.offset;
    if (!_sampler.addPoint(point, brush, _appendStable)) return;
    sampleCount++;
    _outline.snapshot = null;
  }

  void clear() {
    for (final tone in _tones) {
      tone.clear();
    }
    _outline.clear();
    _sampler.clear();
    sampleCount = geometryEdges = densityGeometryEdges = paperGrainCount = 0;
    viewportCulledEdges = 0;
    _paperOrigin = null;
    _paperWork.clear();
    _stableDisplayEdges.clear();
    _tailDisplayEdges.clear();
  }
}

class _InkGeometry {
  _InkGeometry(InkOutlineBuilder outline)
    : silhouette = outline.path,
      paperOrigin = outline.paperOrigin,
      stable = List.unmodifiable(outline._stableDisplayEdges),
      tail = List.unmodifiable(outline._tailDisplayEdges);
  final Path silhouette;
  final Offset paperOrigin;
  final List<(InkDisplaySample, InkDisplaySample?)> stable, tail;

  InkOutlineBuilder builder(BrushPreset brush, Rect viewport, double padding) =>
      InkOutlineBuilder(brush, viewport: viewport, viewportPadding: padding)
        .._outline.stable = silhouette
        .._outline.snapshot = silhouette
        .._paperOrigin = paperOrigin
        .._deferPaperGrains = true;
}

class _InkGeometryEntry {
  _InkGeometryEntry(this.object, this.pageId);
  final NoteObject object;
  _InkGeometry? geometry;
  String? pageId;
}

class _InkPaperWork {
  const _InkPaperWork(this.target, this.current, this.previous);
  final Path target;
  final InkDisplaySample current;
  final InkDisplaySample? previous;
}

class _InkWorkBudget {
  _InkWorkBudget(this.duration, this.onWorkSlice, [this.checkShouldContinue]);
  final Duration duration;
  final void Function(int elapsedMicroseconds)? onWorkSlice;
  final void Function()? checkShouldContinue;
  void Function()? cancelCapture;
  final Stopwatch watch = Stopwatch()..start();
  bool get exhausted => watch.elapsedMicroseconds >= duration.inMicroseconds;
  void finish() {
    checkShouldContinue?.call();
    watch.stop();
    onWorkSlice?.call(watch.elapsedMicroseconds);
  }

  Future<void> yieldNow() async {
    finish();
    await Future<void>.delayed(Duration.zero);
    checkShouldContinue?.call();
    watch
      ..reset()
      ..start();
  }
}

/// Silhouette and density layers borrow the same settled prefix strategy.
class _InkLayer {
  _InkLayer([this.threshold = 0]);
  final double threshold;
  Path stable = Path(), tail = Path();
  Path? prefix;
  Path? snapshot;
  Path get path {
    if (snapshot case final cached?) return cached;
    final result = Path.from(prefix ?? stable);
    if (prefix != null) result.addPath(stable, Offset.zero);
    result.addPath(tail, Offset.zero);
    return snapshot = result;
  }

  void borrow(_InkLayer source) {
    prefix = source.prefix == null
        ? source.stable
        : (Path.from(source.prefix!)..addPath(source.stable, Offset.zero));
    // A continuation only replaces the tail; it never writes into this path.
    tail = source.tail;
  }

  void resetTail() {
    tail = Path();
    snapshot = null;
  }

  void clear() {
    stable = Path();
    prefix = null;
    resetTail();
  }
}

/// One fill avoids dark overlap bands in semi-transparent highlighters.
Path buildInkOutline(NoteObject object) {
  final path = Path();
  final brush = object.brushPreset;
  InkDisplaySampler(object.smoothing).addPoints(
    object.points,
    brush,
    (sample, previous) => _appendDisplayEdge(path, sample, previous, brush),
  );
  return path;
}

// For circular nibs each connecting edge lies inside the bounding box of
// its two end caps. Use the exact smoothed widths, without recording a whole
// second native Path just to measure it on the first visible frame.
Rect _localInkBounds(NoteObject object) {
  final brush = object.brushPreset;
  final round =
      object.brush == BrushKind.ballpoint || object.brush == BrushKind.fountain;
  final path = round ? null : Path();
  final grain = usesInkGrainDots(brush) ? InkGrainBuilder(brush) : null;
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  InkDisplaySampler(object.smoothing)
      .addPoints(object.points, brush, (sample, previous) {
        if (path != null) {
          _appendDisplayEdge(path, sample, previous, brush);
        } else {
          final p = sample.point, r = sample.width / 2;
          left = math.min(left, p.x - r);
          top = math.min(top, p.y - r);
          right = math.max(right, p.x + r);
          bottom = math.max(bottom, p.y + r);
        }
      }, onPoint: grain?.add);
  // Path.getBounds exposes the native single-precision coordinates.
  final box = Float32List(4)
    ..[0] = left
    ..[1] = top
    ..[2] = right
    ..[3] = bottom;
  var bounds =
      path?.getBounds() ?? Rect.fromLTRB(box[0], box[1], box[2], box[3]);
  if (grain != null) {
    for (final (point, radius) in grain.dots) {
      bounds = bounds.expandToInclude(
        Rect.fromCircle(center: point, radius: radius),
      );
    }
  }
  return bounds;
}

final _selectionExtents = Expando<_InkSelectionExtent>();

class _InkSelectionExtent {
  _InkSelectionExtent(this.object, this.bounds);
  final NoteObject object;
  final Rect bounds;
}

/// Selection uses the actual local nib outline, not the maximum possible nib
/// radius used by broad-phase erasing and spatial queries. Placement changes
/// share the immutable samples and do not rebuild the outline.
Rect inkSelectionBounds(NoteObject object) {
  if (object.type != ObjectType.ink || object.points.isEmpty) {
    return objectBounds(object);
  }
  var extent = _selectionExtents[object.points];
  if (extent == null || !extent.object.hasSameInkGeometry(object)) {
    extent = _InkSelectionExtent(object, _localInkBounds(object));
    _selectionExtents[object.points] = extent;
  }
  return boundsOfPoints([
    objectToPage(object, extent.bounds.topLeft),
    objectToPage(object, extent.bounds.topRight),
    objectToPage(object, extent.bounds.bottomLeft),
    objectToPage(object, extent.bounds.bottomRight),
  ]);
}

Rect? selectionBoundsOf(Iterable<NoteObject> objects) {
  Rect? bounds;
  for (final object in objects) {
    final current = object.type == ObjectType.ink
        ? inkSelectionBounds(object)
        : objectBounds(object);
    bounds = bounds?.expandToInclude(current) ?? current;
  }
  return bounds;
}

/// Exact outline pieces for geometric intersection queries. Keep the previous
/// display sample across boundaries so no connecting edge is lost. All nibs
/// and edge contours use the same winding, so their union is the full outline.
Iterable<Path> buildInkOutlinePieces(
  List<InkDisplaySample> samples,
  BrushPreset preset, {
  int samplesPerPiece = 16,
}) sync* {
  assert(samplesPerPiece > 0);
  InkDisplaySample? previous;
  var path = Path();
  for (var i = 0; i < samples.length; i++) {
    _appendDisplayEdge(path, samples[i], previous, preset);
    previous = samples[i];
    if ((i + 1) % samplesPerPiece == 0) {
      yield path;
      path = Path();
    }
  }
  if (samples.length % samplesPerPiece != 0) yield path;
}

/// A live preview and a finished stroke share one ordered set of paint
/// operations. Only the cooperative consumer ever suspends between operations.
void paintInkOutline(
  Canvas canvas,
  InkOutlineBuilder outline,
  BrushPreset brush, {
  InkGrainBuilder? grain,
}) {
  for (final _ in _drawOutline(canvas, outline, brush, null)) {}
  if (grain != null && grain.dots.isNotEmpty) {
    for (final _ in _drawGrain(canvas, grain, brush, null)) {}
  }
}

Iterable<void> _drawGrain(
  Canvas canvas,
  InkGrainBuilder grain,
  BrushPreset brush,
  _InkWorkBudget? budget,
) sync* {
  final paint = Paint()
    ..color = Color(brush.color).withValues(alpha: inkOpacity(brush) * .2);
  for (final (center, radius) in grain.dots) {
    canvas.drawCircle(center, radius, paint);
    if (budget?.exhausted ?? false) yield null;
  }
}

Iterable<void> _drawOutline(
  Canvas canvas,
  InkOutlineBuilder outline,
  BrushPreset brush,
  _InkWorkBudget? budget,
) sync* {
  if (!usesInkTones(brush)) {
    _fillInk(canvas, outline.path, brush);
    return;
  }
  final color = Color(brush.color);
  final opacity = inkOpacity(brush);
  final replace = brush.inkVersion >= 2;
  final levels = replace && usesBrushWash(brush)
      ? brushWashLevels
      : inkToneLevelsFor(brush);
  if (replace) {
    canvas.saveLayer(outline.path.getBounds(), Paint());
    if (usesPaperTooth(brush)) {
      canvas.clipPath(outline.path);
      canvas.translate(outline.paperOrigin.dx, outline.paperOrigin.dy);
    }
    if (budget?.exhausted ?? false) yield null;
  }
  final paint = Paint()
    ..blendMode = replace ? BlendMode.src : BlendMode.srcOver;
  var i = 0;
  for (final path in outline.tonePaths) {
    final alpha = replace
        ? opacity * levels[i]
        : inkToneAlpha(opacity, i, levels);
    paint.color = color.withValues(alpha: alpha);
    canvas.drawPath(path, paint);
    i++;
    if (budget?.exhausted ?? false) yield null;
  }
  if (replace) canvas.restore();
}

void _fillInk(Canvas canvas, Path path, BrushPreset brush) {
  canvas.drawPath(
    path,
    Paint()..color = Color(brush.color).withValues(alpha: inkOpacity(brush)),
  );
}

void paintInk(
  Canvas canvas,
  NoteObject object, {
  Rect? viewport,
  double viewportPadding = 2,
  InkRenderCache? geometryCache,
  String? pageId,
  bool shareGeometry = false,
}) {
  for (final _ in _strokeSteps(
    canvas,
    object,
    viewport,
    viewportPadding,
    geometryCache,
    pageId,
    shareGeometry,
    null,
  )) {}
}

/// Builds one complete stroke on the calling Dart executor, yielding during
/// samples and paper material work. The caller owns the canvas until completion.
/// Only paper material is windowed; [viewport] is in object-local coordinates.
Future<void> paintInkCooperatively(
  Canvas canvas,
  NoteObject object, {
  Rect? viewport,
  double viewportPadding = 2,
  InkRenderCache? geometryCache,
  String? pageId,
  bool shareGeometry = false,
  Duration workBudget = const Duration(milliseconds: 2),
  void Function(int elapsedMicroseconds)? onWorkSlice,
  void Function()? checkShouldContinue,
}) async {
  checkShouldContinue?.call();
  if (object.type != ObjectType.ink || object.points.isEmpty) return;
  final budget = _InkWorkBudget(workBudget, onWorkSlice, checkShouldContinue);
  // Cancellation may arrive while replacement tones share a saveLayer.
  // A suspended sync iterator does not run a finally when its consumer stops.
  final depth = canvas.getSaveCount();
  try {
    for (final _ in _strokeSteps(
      canvas,
      object,
      viewport,
      viewportPadding,
      geometryCache,
      pageId,
      shareGeometry,
      budget,
    )) {
      await budget.yieldNow();
    }
  } finally {
    budget.cancelCapture?.call();
    canvas.restoreToCount(depth);
  }
}

Iterable<void> _strokeSteps(
  Canvas canvas,
  NoteObject object,
  Rect? viewport,
  double viewportPadding,
  InkRenderCache? geometryCache,
  String? pageId,
  bool shareGeometry,
  _InkWorkBudget? budget,
) sync* {
  if (object.type != ObjectType.ink || object.points.isEmpty) return;
  final brush = object.brushPreset;
  final grain = usesInkGrainDots(brush) ? InkGrainBuilder(brush) : null;
  final toned = usesInkTones(brush);
  // A finished single-fill stroke has no replaceable pen tip, tone layers
  // or borrowed prefix. Record its final path directly.
  if (budget == null && !toned && grain == null) {
    _fillInk(canvas, buildInkOutline(object), brush);
    return;
  }
  final cache = viewport == null || !toned ? null : geometryCache;
  final slot = cache?._geometryFor(object, pageId, shareGeometry, budget);
  final geometry = slot?.geometry;
  final capture = slot != null && geometry == null;
  final outline =
      geometry?.builder(brush, viewport!, viewportPadding) ??
      InkOutlineBuilder(
        brush,
        viewport: viewport,
        viewportPadding: viewportPadding,
      );
  outline
    .._deferPaperGrains = budget != null || viewport != null
    .._captureDisplayEdges = capture;
  if (geometry == null) {
    for (final point in object.points) {
      outline.add(point);
      grain?.add(point);
      if (budget?.exhausted ?? false) yield null;
    }
    outline._finishTip();
  } else {
    for (final edge in geometry.stable) {
      outline._appendMaterial(edge.$1, edge.$2);
      if (budget?.exhausted ?? false) yield null;
    }
    for (final edge in geometry.tail) {
      outline._appendMaterial(edge.$1, edge.$2, tip: true);
      if (budget?.exhausted ?? false) yield null;
    }
  }
  if (outline._deferPaperGrains && usesPaperTooth(brush)) {
    yield* outline._fillPaper(budget);
  }
  yield* _drawOutline(canvas, outline, brush, budget);
  if (grain != null) {
    // Cached geometry skips the source loop above, but not legacy specks.
    if (geometry != null) {
      for (final point in object.points) {
        grain.add(point);
        if (budget?.exhausted ?? false) yield null;
      }
    }
    yield* _drawGrain(canvas, grain, brush, budget);
  }
  budget?.finish();
  if (capture) {
    // The slot itself is the admission token. A retired slot cannot publish
    // into a new page or a replacement stroke with the same ID.
    slot.geometry = _InkGeometry(outline);
    budget?.cancelCapture = null;
  }
}

class _InkPicture {
  _InkPicture(this.object, this.picture, this.pageId);
  final NoteObject object;
  final Picture picture;
  final String? pageId;
}

/// Bounded, scan-resistant admission cache of local ink geometry.
///
/// Once full, uncached strokes are painted directly instead of evicting the
/// strokes that the next page repaint is about to reuse. A sequential scan of
/// 513 strokes must not evict all 512 entries on every repaint. Page lifecycle
/// pruning and local appearance changes release or replace obsolete pictures.
/// A new shared template may replace an ordinary ID entry, so a full ordinary
/// cache cannot force every copy to regenerate material. Shared templates never
/// evict one another during such a scan.
/// This bounds retained picture *count*, not GPU/geometry bytes. It does not
/// eliminate the cost of replaying pictures or drawing uncached strokes.
class InkRenderCache {
  InkRenderCache({this.capacity = 512})
    : batches = InkBatchCache(maxChunks: capacity == 0 ? 0 : 128) {
    if (capacity < 0) throw ArgumentError.value(capacity, 'capacity');
  }
  final int capacity;
  final InkBatchCache batches;
  final Map<Object, _InkPicture> _pictures = {};
  final Map<Object, _InkGeometryEntry> _geometries = {};
  int _geometryPoints = 0;
  Set<String>? _geometryPages;
  bool _geometryDisposed = false;
  int geometryHits = 0, geometryMisses = 0;
  int get geometryEntryCount => _geometries.length;
  int get geometryPointCount => _geometryPoints;
  static const _geometryPointBudget = 250000;
  int hits = 0, misses = 0, bypasses = 0;
  int get entryCount => _pictures.length;

  // Clip geometry is independent of ink color and opacity, including the
  // display-only lightness adaptation applied by the paper painter.
  static Object _geometryKey(NoteObject object) => (
    object.points,
    object.brush,
    object.strokeWidth,
    object.pressureEnabled,
    object.speedEnabled,
    object.tiltEnabled,
    object.tiltShading,
    object.inkVersion,
    object.smoothing,
  );

  static bool _sameGeometry(NoteObject a, NoteObject b) =>
      a.type == ObjectType.ink &&
      b.type == ObjectType.ink &&
      _geometryKey(a) == _geometryKey(b);

  _InkGeometryEntry? _geometryFor(
    NoteObject object,
    String? pageId,
    bool shared,
    _InkWorkBudget? budget,
  ) {
    final key = shared ? _geometryKey(object) : object.id;
    final entry = _geometries[key];
    if (entry != null && _sameGeometry(entry.object, object)) {
      entry.pageId = pageId;
      if (entry.geometry != null) {
        geometryHits++;
        return entry;
      }
      // Another cooperative draw owns the capture. This paint still draws.
      geometryMisses++;
      return null;
    }
    geometryMisses++;
    if (entry != null) _discardGeometry(key, entry);
    if (_geometryDisposed ||
        _geometries.length >= capacity ||
        _geometryPoints + object.points.length > _geometryPointBudget ||
        (pageId != null && _geometryPages?.contains(pageId) == false)) {
      return null;
    }
    final slot = _geometries[key] = _InkGeometryEntry(object, pageId);
    _geometryPoints += object.points.length;
    budget?.cancelCapture = () => _discardGeometry(key, slot);
    return slot;
  }

  void _discardGeometry(Object key, _InkGeometryEntry slot) {
    if (!identical(_geometries[key], slot)) return;
    _geometries.remove(key);
    _geometryPoints -= slot.object.points.length;
  }

  void _prune(bool Function(Object key, String? page) remove) {
    _geometries.removeWhere((key, entry) {
      if (!remove(key, entry.pageId)) return false;
      _geometryPoints -= entry.object.points.length;
      return true;
    });
    _pictures.removeWhere((key, entry) {
      if (!remove(key, entry.pageId)) return false;
      entry.picture.dispose();
      return true;
    });
  }

  /// Keep visible pages without pruning independently cached strokes.
  void retainPages(Set<String> pageIds) {
    _geometryPages = Set.of(pageIds);
    batches.retainPages(pageIds);
    _prune((_, page) => page != null && !pageIds.contains(page));
  }

  /// Called before a page repaint; other visible pages keep their entries.
  void retainPage(String pageId, Iterable<NoteObject> objects) {
    if (_pictures.isEmpty && _geometries.isEmpty) return;
    final sharedPictures = _pictures.keys.any((key) => key is! String);
    final sharedGeometry = _geometries.keys.any((key) => key is! String);
    final live = <Object>{};
    for (final object in objects) {
      if (object.type != ObjectType.ink) continue;
      final entry = _geometries[object.id];
      if (entry != null &&
          entry.pageId == pageId &&
          !_sameGeometry(entry.object, object)) {
        _discardGeometry(object.id, entry);
      }
      if (entry != null || _pictures.containsKey(object.id)) {
        live.add(object.id);
      }
      if (sharedPictures) live.add(_sharedKey(object));
      if (sharedGeometry) live.add(_geometryKey(object));
    }
    _prune((key, page) => page == pageId && !live.contains(key));
  }

  /// A standalone ID picture is redundant once a reusable stroke picture exists.
  /// Parent membership alone may still need this material when leaf slots fill.
  /// Shared sample templates can still serve overflow copies, so keep those.
  void releaseBatchedInk(String pageId) {
    final removed = _pictures.entries
        .where(
          (entry) =>
              entry.key is String &&
              entry.value.pageId == pageId &&
              batches.hasStrokePicture(pageId, entry.key as String),
        )
        .map((entry) => entry.key)
        .toList();
    for (final key in removed) {
      _pictures.remove(key)?.picture.dispose();
    }
  }

  // A repeated immutable sample sequence plus its complete local appearance.
  // Object IDs, document placement and selection metadata do not affect pixels.
  static Object _sharedKey(NoteObject object) => (
    object.points,
    object.brush,
    object.color,
    object.strokeWidth,
    object.opacity,
    object.pressureEnabled,
    object.speedEnabled,
    object.tiltEnabled,
    object.tiltShading,
    object.inkVersion,
    object.smoothing,
  );

  /// Paint local ink after the caller applies the object transform. Shared
  /// samples may reuse one picture per complete brush appearance across IDs.
  /// A miss leaves the cache and its admission counters unchanged.
  bool paintRecorded(
    Canvas canvas,
    NoteObject object, {
    String? pageId,
    bool shareGeometry = false,
  }) {
    final key = shareGeometry ? _sharedKey(object) : object.id;
    final previous = _pictures[key];
    if (previous == null || !previous.object.hasSameInkAppearance(object)) {
      return false;
    }
    hits++;
    canvas.drawPicture(previous.picture);
    return true;
  }

  void paint(
    Canvas canvas,
    NoteObject object, {
    String? pageId,
    bool shareGeometry = false,
  }) {
    final key = shareGeometry ? _sharedKey(object) : object.id;
    final previous = _pictures[key];
    if (paintRecorded(
      canvas,
      object,
      pageId: pageId,
      shareGeometry: shareGeometry,
    )) {
      if (previous!.pageId != pageId) {
        _pictures[key] = _InkPicture(object, previous.picture, pageId);
      }
      return;
    }
    if (previous != null) {
      _pictures.remove(key);
      previous.picture.dispose();
    }
    misses++;
    if (shareGeometry && _pictures.length >= capacity) {
      String? ordinary;
      for (final existing in _pictures.keys) {
        if (existing is String) {
          ordinary = existing;
          break;
        }
      }
      if (ordinary != null) _pictures.remove(ordinary)?.picture.dispose();
    }
    if (_pictures.length >= capacity) {
      bypasses++;
      paintInk(canvas, object);
      return;
    }
    final recorder = PictureRecorder();
    paintInk(Canvas(recorder), object);
    final picture = recorder.endRecording();
    _pictures[key] = _InkPicture(object, picture, pageId);
    canvas.drawPicture(picture);
  }

  void clear() {
    _geometries.clear();
    _geometryPoints = 0;
    _geometryPages = null;
    batches.clear();
    for (final entry in _pictures.values) {
      entry.picture.dispose();
    }
    _pictures.clear();
  }

  void dispose() {
    _geometryDisposed = true;
    clear();
  }
}

class InkEraseResult {
  const InkEraseResult(
    this.objects, {
    required this.changed,
    required this.affectedStrokes,
    required this.candidateCount,
    this.aborted = false,
  }) : assert(!aborted || !changed);
  final List<NoteObject> objects;
  final bool changed;

  /// Geometry could not be resolved within the operation's safety budget.
  /// A multi-page caller must discard all staged changes, not treat this as a miss.
  final bool aborted;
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

/// Broad side strokes are elliptical, not a disk of their major radius.
/// A straight eraser sweep cannot reach beyond the nib support normal to it.
List<_Interval> _tiltedSweepCuts(
  InkDisplaySample a,
  InkDisplaySample b,
  NoteObject object,
  Offset pageA,
  Offset pageB,
  Offset c,
  Offset d,
  double radius,
  double broadRadius,
) {
  final candidates = _capsuleIntervals(pageA, pageB, c, d, broadRadius);
  if (candidates.isEmpty ||
      (d - c).distanceSquared < 1e-12 ||
      (a.point.orientation - b.point.orientation).abs() > 1e-8) {
    return candidates;
  }
  final normal = Offset(c.dy - d.dy, d.dx - c.dx) / (d - c).distance;
  final localNormal = rotateOffset(normal, -object.rotation);
  final axis = Offset(
    localNormal.dx * object.scaleX,
    localNormal.dy * object.scaleY,
  );
  final brush = object.brushPreset;
  final width = math.max(a.width, b.width);
  // At fixed orientation take the wider minor ratio and the larger width
  // independently, so interpolation cannot undercut the envelope.
  final rounder =
      inkNibMinorRatio(a.point, brush) >= inkNibMinorRatio(b.point, brush)
      ? a
      : b;
  final reach =
      radius +
      dot(inkNibSupport(rounder.point, width, axis, brush), axis).abs();
  final position = dot(pageA - c, normal), delta = dot(pageB - pageA, normal);
  return [
    for (final cut in candidates) ?_slab(cut, position, delta, -reach, reach),
  ];
}

/// Exact parameter intervals on a..b inside the radius-capsule of c..d.
/// The at-most-three intervals can overlap; callers may inspect them directly
/// or merge them. Inputs are finite page coordinates and a nonnegative radius.
List<(double, double)> inkSegmentContactIntervals(
  Offset a,
  Offset b,
  Offset c,
  Offset d,
  double radius,
) => [
  for (final cut in _capsuleIntervals(a, b, c, d, radius)) (cut.start, cut.end),
];

// Minkowski sum of the eraser segment and the reflected rectangular nib.
// Constant nibs are exact; varying nibs retain the existing conservative
// endpoint envelope, now anisotropic rather than a long-edge-radius circle.
List<Offset> _rectangularSweepOffsets(
  InkDisplaySample a,
  InkDisplaySample b,
  NoteObject object,
) {
  final origin = objectToPage(object, Offset.zero);
  final offsets = <Offset>[];
  final centeredA = InkDisplaySample(a.point.copyWith(x: 0, y: 0), a.width);
  final centeredB = InkDisplaySample(b.point.copyWith(x: 0, y: 0), b.width);
  for (final polygon in inkRectangularSweep(
    centeredB,
    centeredA,
    object.brushPreset,
  )) {
    for (final point in polygon) {
      offsets.add(objectToPage(object, point) - origin);
    }
  }
  return offsets;
}

List<_Interval> _rectangularContactIntervals(
  Offset pageA,
  Offset pageB,
  List<Offset> offsets,
  Offset c,
  Offset d,
  double radius,
) {
  final points =
      [
        for (final offset in offsets) ...[c - offset, d - offset],
      ]..sort((a, b) {
        final x = a.dx.compareTo(b.dx);
        return x != 0 ? x : a.dy.compareTo(b.dy);
      });
  final polygon = sortedConvexHull(points);
  final result = <_Interval>[];
  var interior = _Interval(0, 1);
  var inside = true;
  for (var i = 0; i < polygon.length; i++) {
    final start = polygon[i], end = polygon[(i + 1) % polygon.length];
    result.addAll(_capsuleIntervals(pageA, pageB, start, end, radius));
    if (inside) {
      final edge = end - start;
      final clipped = _slab(
        interior,
        cross(edge, pageA - start),
        cross(edge, pageB - pageA),
        0,
        double.infinity,
      );
      if (clipped == null) {
        inside = false;
      } else {
        interior = clipped;
      }
    }
  }
  if (inside) result.add(interior);
  return result;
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

/// Rebase a cut stroke without changing its page transform. The first
/// remainder keeps the original ID; subsequent pieces are independent ink.
NoteObject inkFragment(
  NoteObject original,
  List<InkPoint> points, {
  required bool first,
  required double smoothing,
}) {
  final b = boundsOfPoints(points.map((p) => p.offset));
  final width = math.max(0.01, b.width), height = math.max(0.01, b.height);
  final center = objectToPage(
    original,
    b.topLeft + Offset(width / 2, height / 2),
  );
  return original.copyWith(
    id: first ? original.id : newId('ink'),
    smoothing: smoothing,
    position: center - Offset(width / 2, height / 2),
    width: width,
    height: height,
    points: points.map((p) => p.translated(-b.topLeft)).toList(),
  );
}

/// A capsule is convex. If all four corners of the transformed raw-sample
/// bounds lie inside one capsule, every quadratic display segment does too:
/// its control points are raw points or their convex combinations. Deliberately
/// ignore brush width here, so this is sufficient, never approximate, coverage.
bool _fullyCoveredInk(NoteObject object, List<Offset> path, double radius) {
  final bounds = boundsOfPoints(object.points.map((point) => point.offset));
  final corners = [
    bounds.topLeft,
    bounds.topRight,
    bounds.bottomLeft,
    bounds.bottomRight,
  ].map((point) => objectToPage(object, point)).toList();
  for (var j = 0; j < path.length; j++) {
    final end = path[math.min(j + 1, path.length - 1)];
    if (corners.every(
      (point) => distanceToSegment(point, path[j], end) < radius - 1e-7,
    )) {
      return true;
    }
  }
  return false;
}

// Endpoints are reached exactly by the displayed spline. A hit on either
// centerline endpoint therefore suffices for whole-stroke deletion, without
// allocating the complete smoothed path first.
bool _inkEndpointHit(NoteObject object, List<Offset> path, double radius) {
  for (final sample in [object.points.first, object.points.last]) {
    final point = objectToPage(object, sample.offset);
    for (var j = 0; j < path.length; j++) {
      if (distanceToSegment(
            point,
            path[j],
            path[math.min(j + 1, path.length - 1)],
          ) <
          radius - 1e-7) {
        return true;
      }
    }
  }
  return false;
}

/// Segment/capsule clipping of the same tessellated spline used by the renderer,
/// including sparse two-point strokes. The narrow phase uses page coordinates,
/// so rotated/scaled ink and rounded corners align with the visible eraser.
/// Only changed strokes become dense interpolated fragments; unchanged objects
/// and their original hardware samples retain identity (and undo retains the
/// original changed stroke). Non-ink and locked objects never enter clipping.
InkEraseResult eraseInkObjects(
  List<NoteObject> objects,
  List<Offset> eraserPath, {
  double radius = 8,
  bool wholeStroke = false,
  SpatialIndex? index,
}) {
  InkEraseResult miss() => InkEraseResult(
    objects,
    changed: false,
    affectedStrokes: 0,
    candidateCount: 0,
  );
  if (eraserPath.isEmpty || radius <= 0 || !radius.isFinite) return miss();
  final region = boundsOfPoints(eraserPath).inflate(radius + 0.0001);
  final candidates = index?.query(region);
  if (candidates != null && candidates.isEmpty) return miss();
  EraserSegmentIndex? eraserSegments;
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
    if ((wholeStroke && _inkEndpointHit(object, eraserPath, radius)) ||
        _fullyCoveredInk(object, eraserPath, radius)) {
      affected++;
      continue;
    }
    final display = inkDisplaySamples(object);
    final scale = math.max(object.scaleX.abs(), object.scaleY.abs());
    final rectangular = usesRectangularInkNib(object.brushPreset);
    // Width changes continuously; using the larger segment endpoint is a
    // conservative envelope that also removes the visible edge of a brush.
    if (display.length == 1) {
      final p = objectToPage(object, display.first.point.offset);
      final offsets = rectangular
          ? _rectangularSweepOffsets(display.first, display.first, object)
          : const <Offset>[];
      final r = radius + display.first.width * scale / 2;
      var hit = false;
      for (var j = 0; j < eraserPath.length; j++) {
        if (rectangular
            ? _rectangularContactIntervals(
                p,
                p,
                offsets,
                eraserPath[j],
                eraserPath[math.min(j + 1, eraserPath.length - 1)],
                radius,
              ).isNotEmpty
            : distanceToSegment(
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
    final firstFragment = output.length;
    final current = <InkPoint>[];
    void finish() {
      if (current.length >= 2) {
        output.add(
          inkFragment(
            object,
            current,
            first: output.length == firstFragment,
            smoothing: object.smoothing,
          ),
        );
      }
      current.clear();
    }

    final cuts = <_Interval>[];
    var pageB = objectToPage(object, display.first.point.offset);
    for (var i = 1; i < display.length; i++) {
      final a = display[i - 1].point, b = display[i].point;
      final pageA = pageB;
      pageB = objectToPage(object, b.offset);
      final r =
          radius +
          math.max(display[i - 1].width, display[i].width) *
              scale *
              (rectangular ? math.sqrt(10) / 6 : .5);
      cuts.clear();
      final segmentBox = Rect.fromPoints(pageA, pageB).inflate(r);
      // Build only if clipping is needed; empty pages and full-coverage fast
      // paths do not pay for an index. Reuse it across all affected objects.
      final nearby = (eraserSegments ??= EraserSegmentIndex(
        eraserPath,
      )).query(segmentBox);
      // Nib geometry depends on this display edge, not the eraser segment.
      // Prepare it lazily once, even when many candidate sweeps overlap.
      List<Offset>? rectangularOffsets;
      for (final j in nearby) {
        // The final point already belongs to the preceding sweep. Testing it
        // again as a circular tap would overcut a wide elliptical side nib.
        if (eraserPath.length > 1 && j == eraserPath.length - 1) continue;
        final c = eraserPath[j],
            d = eraserPath[math.min(j + 1, eraserPath.length - 1)];
        cuts.addAll(
          rectangular
              ? _rectangularContactIntervals(
                  pageA,
                  pageB,
                  rectangularOffsets ??= _rectangularSweepOffsets(
                    display[i - 1],
                    display[i],
                    object,
                  ),
                  c,
                  d,
                  radius,
                )
              : object.inkVersion >= 6 &&
                    (object.brush == BrushKind.pencil ||
                        object.brush == BrushKind.brush)
              ? _tiltedSweepCuts(
                  display[i - 1],
                  display[i],
                  object,
                  pageA,
                  pageB,
                  c,
                  d,
                  radius,
                  r,
                )
              : _capsuleIntervals(pageA, pageB, c, d, r),
        );
        if (wholeStroke && cuts.isNotEmpty) break;
      }
      if (cuts.isEmpty) {
        // Leave the entire prefix in display until the first actual hit.
        if (changed) {
          if (current.isEmpty) current.add(a);
          current.add(b);
        }
        continue;
      }
      if (wholeStroke) {
        changed = true;
        break;
      }
      if (!changed && i > 1) {
        current.addAll(display.take(i).map((sample) => sample.point));
      }
      changed = true;
      var from = 0.0;
      for (final cut in _mergeIntervals(cuts)) {
        if (cut.start > from + 1e-8) {
          if (current.isEmpty) current.add(InkPoint.lerp(a, b, from));
          current.add(InkPoint.lerp(a, b, cut.start));
        }
        finish();
        from = math.max(from, cut.end);
      }
      if (from < 1 - 1e-8) {
        current.add(InkPoint.lerp(a, b, from));
        current.add(b);
      }
    }
    if (!changed) {
      output.add(object);
      continue;
    }
    affected++;
    if (!wholeStroke) finish();
  }
  return InkEraseResult(
    affected == 0 ? objects : output,
    changed: affected > 0,
    affectedStrokes: affected,
    candidateCount: candidateCount,
  );
}

import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';
import 'ink_smoothing.dart';

/// Local vertices shared by preview, selection, raster and vector output.
List<Offset> polygonCorners(NoteObject object) {
  final w = object.width, h = object.height;
  if (object.shape == ShapeKind.triangle) {
    return [Offset(w / 2, 0), Offset(w, h), Offset(0, h)];
  }
  final d =
      object.sideOffsets ??
      switch (object.shape) {
        ShapeKind.parallelogram => const Offset(.22, .22),
        ShapeKind.trapezoid => const Offset(.2, -.2),
        _ => Offset.zero,
      };
  return [
    Offset(w * math.max(0, d.dx), 0),
    Offset(w * (1 + math.min(0, d.dy)), 0),
    Offset(w * (1 - math.max(0, d.dy)), h),
    Offset(w * math.max(0, -d.dx), h),
  ];
}

List<Offset> _closedPolygon(NoteObject object) {
  final points = polygonCorners(object);
  return points..add(points.first);
}

Offset rotateOffset(Offset p, double angle) {
  final c = math.cos(angle), s = math.sin(angle);
  return Offset(c * p.dx - s * p.dy, s * p.dx + c * p.dy);
}

Offset objectToPage(NoteObject object, Offset local) {
  final p = local - Offset(object.width / 2, object.height / 2);
  return object.center +
      rotateOffset(
        Offset(p.dx * object.scaleX, p.dy * object.scaleY),
        object.rotation,
      );
}

Offset pageToObject(NoteObject object, Offset page) {
  final p = rotateOffset(page - object.center, -object.rotation);
  return Offset(p.dx / object.scaleX, p.dy / object.scaleY) +
      Offset(object.width / 2, object.height / 2);
}

Rect boundsOfPoints(Iterable<Offset> points) {
  final iterator = points.iterator;
  if (!iterator.moveNext()) return Rect.zero;
  var left = iterator.current.dx, right = iterator.current.dx;
  var top = iterator.current.dy, bottom = iterator.current.dy;
  while (iterator.moveNext()) {
    final p = iterator.current;
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

Rect objectBounds(NoteObject object) {
  final type = object.type;
  final Rect bounds;
  if (type == ObjectType.shape && object.shape == ShapeKind.arrow) {
    bounds = boundsOfPoints(
      [
        Offset.zero,
        Offset(object.width, object.height),
        ...arrowHeadPoints(object),
      ].map((p) => objectToPage(object, p)),
    );
  } else {
    // Project the two half-axes instead of rotating all four corners.
    final center = object.center;
    final x = object.width.abs() / 2 * object.scaleX.abs();
    final y = object.height.abs() / 2 * object.scaleY.abs();
    final angle = object.rotation;
    final c = angle == 0 ? 1.0 : math.cos(angle).abs();
    final s = angle == 0 ? 0.0 : math.sin(angle).abs();
    final half = Offset(x * c + y * s, x * s + y * c);
    bounds = Rect.fromPoints(center - half, center + half);
  }
  if (type != ObjectType.ink && type != ObjectType.shape) return bounds;
  final radius = type == ObjectType.ink
      ? inkRadiusFactor(object.brushPreset)
      : 0.5;
  return bounds.inflate(
    object.strokeWidth *
        math.max(object.scaleX.abs(), object.scaleY.abs()) *
        radius,
  );
}

/// Maximum nib radius in multiples of brush width, including full side contact.
double inkRadiusFactor(BrushPreset brush) =>
    brush.inkVersion >= 4 &&
        const {
          BrushKind.pencil,
          BrushKind.brush,
          BrushKind.highlighter,
        }.contains(brush.kind)
    ? _maxV4InkRadius(brush)
    : switch (brush.kind) {
        BrushKind.ballpoint => 0.575,
        BrushKind.fountain => 0.85,
        BrushKind.pencil => 1.44,
        BrushKind.brush => brush.inkVersion >= 3 ? 4.47 : 2.94,
        BrushKind.highlighter => brush.inkVersion >= 3 ? .925 : .5,
      };

// Broad phase bound for a maximally pressed, fully tilted sample.
double _maxV4InkRadius(BrushPreset brush) =>
    inkFullFaceGain(brush) *
    (1 + (brush.tiltEnabled ? inkTiltSpread(brush) : 0)) *
    switch (brush.kind) {
      BrushKind.pencil => .52 / 2,
      BrushKind.brush => 2.55 / 2,
      BrushKind.highlighter => math.sqrt(10) / 6,
      _ => 1.0,
    };

List<Offset> arrowHeadPoints(NoteObject object) {
  final angle = math.atan2(object.height, object.width);
  final length = math.min(
    18.0,
    math.sqrt(object.width * object.width + object.height * object.height) / 3,
  );
  return [
    for (final direction in [angle - 0.48, angle + 0.48])
      Offset(
        object.width - length * math.cos(direction),
        object.height - length * math.sin(direction),
      ),
  ];
}

Rect? unionBounds(Iterable<NoteObject> objects) {
  Rect? result;
  for (final object in objects) {
    final bounds = objectBounds(object);
    result = result == null ? bounds : result.expandToInclude(bounds);
  }
  return result;
}

double dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
double cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;

double distanceToSegment(Offset point, Offset a, Offset b) {
  final d = b - a;
  if (d.distanceSquared < 1e-15) return (point - a).distance;
  final t = (dot(point - a, d) / d.distanceSquared).clamp(0.0, 1.0);
  return (point - (a + d * t)).distance;
}

bool segmentsIntersect(
  Offset a,
  Offset b,
  Offset c,
  Offset d, {
  double tolerance = 1e-8,
}) {
  final ab = b - a, cd = d - c;
  final denominator = cross(ab, cd);
  if (denominator.abs() < tolerance) {
    return distanceToSegment(a, c, d) <= tolerance ||
        distanceToSegment(b, c, d) <= tolerance ||
        distanceToSegment(c, a, b) <= tolerance ||
        distanceToSegment(d, a, b) <= tolerance;
  }
  final t = cross(c - a, cd) / denominator;
  final u = cross(c - a, ab) / denominator;
  return t >= -tolerance &&
      t <= 1 + tolerance &&
      u >= -tolerance &&
      u <= 1 + tolerance;
}

bool pointInPolygon(Offset point, List<Offset> polygon) {
  if (polygon.length < 3) return false;
  var inside = false;
  for (int i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
    final a = polygon[i], b = polygon[j];
    if (distanceToSegment(point, a, b) < 1e-7) return true;
    if ((a.dy > point.dy) != (b.dy > point.dy) &&
        point.dx < (b.dx - a.dx) * (point.dy - a.dy) / (b.dy - a.dy) + a.dx) {
      inside = !inside;
    }
  }
  return inside;
}

bool hitTestObject(NoteObject object, Offset point, {double tolerance = 6}) {
  if (!objectBounds(object).inflate(tolerance).contains(point)) return false;
  final local = pageToObject(object, point);
  final localTolerance =
      tolerance /
      math.min(object.scaleX.abs(), object.scaleY.abs()).clamp(0.0001, 1000);
  final rect = Rect.fromLTWH(0, 0, object.width, object.height);
  if (object.type == ObjectType.ink) {
    final display = inkDisplaySamples(object);
    if (usesRectangularInkNib(object.brushPreset)) {
      for (var i = 0; i < display.length; i++) {
        for (final polygon in inkRectangularSweep(
          display[i],
          i == 0 ? null : display[i - 1],
          object.brushPreset,
        )) {
          if (pointInPolygon(local, polygon)) return true;
          for (var j = 0; j < polygon.length; j++) {
            if (distanceToSegment(
                  local,
                  polygon[j],
                  polygon[(j + 1) % polygon.length],
                ) <=
                localTolerance) {
              return true;
            }
          }
        }
      }
      return false;
    }
    if (object.inkVersion >= 4 &&
        (object.brush == BrushKind.brush ||
            object.brush == BrushKind.pencil ||
            object.brush == BrushKind.highlighter)) {
      // Test the local nib rather than granting an upright line the maximum
      // sideways selection radius. Interpolate pressure and azimuth on edges.
      for (var i = 0; i < display.length; i++) {
        final a = display[i == 0 ? 0 : i - 1], b = display[i];
        final d = b.point.offset - a.point.offset;
        final t = d.distanceSquared == 0
            ? 1.0
            : (dot(local - a.point.offset, d) / d.distanceSquared).clamp(
                0.0,
                1.0,
              );
        final sample = InkDisplaySample.lerp(a, b, t);
        final v = rotateOffset(
          local - sample.point.offset,
          -inkNibAngle(sample.point, object.brushPreset),
        );
        final major = sample.width / 2 + localTolerance;
        final minor =
            sample.width /
                2 *
                inkNibMinorRatio(sample.point, object.brushPreset) +
            localTolerance;
        if (v.dx * v.dx / (major * major) + v.dy * v.dy / (minor * minor) <=
            1) {
          return true;
        }
      }
      return false;
    }
    final radius =
        localTolerance +
        object.strokeWidth *
            (object.brush == BrushKind.brush
                ? (object.inkVersion >= 3 ? 4.47 : 2.94)
                : object.brush == BrushKind.pencil
                ? 1.44
                : object.brush == BrushKind.highlighter &&
                      object.inkVersion >= 3
                ? .925
                : 0.85);
    if (display.length == 1) {
      return (local - display.first.point.offset).distance <= radius;
    }
    for (var i = 1; i < display.length; i++) {
      if (distanceToSegment(
            local,
            display[i - 1].point.offset,
            display[i].point.offset,
          ) <=
          radius) {
        return true;
      }
    }
    return false;
  }
  if (object.type != ObjectType.shape) {
    return rect.inflate(localTolerance).contains(local);
  }
  final radius = localTolerance + object.strokeWidth / 2;
  switch (object.shape) {
    case ShapeKind.line:
      return distanceToSegment(
            local,
            Offset.zero,
            Offset(object.width, object.height),
          ) <=
          radius;
    case ShapeKind.arrow:
      final tip = Offset(object.width, object.height);
      return distanceToSegment(local, Offset.zero, tip) <= radius ||
          arrowHeadPoints(object)
              .any((end) => distanceToSegment(local, tip, end) <= radius);
    case ShapeKind.circle:
    case ShapeKind.ellipse:
      final rx = object.width / 2, ry = object.height / 2;
      final u = (local.dx - rx) / rx, v = (local.dy - ry) / ry;
      final r = math.sqrt(u * u + v * v);
      if (object.fillColor != null && r <= 1) return true;
      return (r - 1).abs() * math.min(rx, ry) <= radius;
    case ShapeKind.triangle:
    case ShapeKind.parallelogram:
    case ShapeKind.trapezoid:
      final corners = polygonCorners(object);
      if (object.fillColor != null && pointInPolygon(local, corners)) {
        return true;
      }
      for (var i = 0; i < corners.length; i++) {
        if (distanceToSegment(
              local,
              corners[i],
              corners[(i + 1) % corners.length],
            ) <=
            radius) {
          return true;
        }
      }
      return false;
    case ShapeKind.rectangle:
      if (object.fillColor != null && rect.contains(local)) return true;
      return rect.inflate(radius).contains(local) &&
          !rect.deflate(radius).contains(local);
  }
}

/// Intersecting a lasso is sufficient; a long stroke is selectable even when
/// neither endpoint falls inside the polygon.
bool objectIntersectsLasso(
  NoteObject object,
  List<Offset> polygon, {
  Rect? polygonBounds,
}) {
  if (polygon.length < 3) return false;
  final box = polygonBounds ?? boundsOfPoints(polygon);
  if (!objectBounds(object).overlaps(box) && !box.contains(object.center)) {
    return false;
  }
  if (object.type == ObjectType.ink &&
      usesRectangularInkNib(object.brushPreset)) {
    final display = inkDisplaySamples(object);
    for (var i = 0; i < display.length; i++) {
      for (final local in inkRectangularSweep(
        display[i],
        i == 0 ? null : display[i - 1],
        object.brushPreset,
      )) {
        final nib = local.map((p) => objectToPage(object, p)).toList();
        if (nib.any((p) => pointInPolygon(p, polygon)) ||
            polygon.any((p) => pointInPolygon(p, nib))) {
          return true;
        }
        for (var j = 0; j < nib.length; j++) {
          for (var k = 0; k < polygon.length; k++) {
            if (segmentsIntersect(
              nib[j],
              nib[(j + 1) % nib.length],
              polygon[k],
              polygon[(k + 1) % polygon.length],
            )) {
              return true;
            }
          }
        }
      }
    }
    return false;
  }
  final localVertices = object.type == ObjectType.ink
      ? inkDisplaySamples(object).map((sample) => sample.point.offset).toList()
      : object.type == ObjectType.shape
      ? switch (object.shape) {
          ShapeKind.line => [Offset.zero, Offset(object.width, object.height)],
          ShapeKind.arrow => [
            Offset.zero,
            Offset(object.width, object.height),
            arrowHeadPoints(object).first,
            Offset(object.width, object.height),
            arrowHeadPoints(object).last,
          ],
          ShapeKind.triangle ||
          ShapeKind.parallelogram ||
          ShapeKind.trapezoid => _closedPolygon(object),
          ShapeKind.circle || ShapeKind.ellipse => [
            for (var i = 0; i <= 64; i++)
              Offset(
                object.width / 2 * (1 + math.cos(i * math.pi / 32)),
                object.height / 2 * (1 + math.sin(i * math.pi / 32)),
              ),
          ],
          ShapeKind.rectangle => [
            Offset.zero,
            Offset(object.width, 0),
            Offset(object.width, object.height),
            Offset(0, object.height),
            Offset.zero,
          ],
        }
      : [
          Offset.zero,
          Offset(object.width, 0),
          Offset(object.width, object.height),
          Offset(0, object.height),
          Offset.zero,
        ];
  final vertices = localVertices.map((p) => objectToPage(object, p)).toList();
  if (vertices.any((v) => pointInPolygon(v, polygon))) return true;
  if (object.type != ObjectType.ink &&
      polygon.any((p) => hitTestObject(object, p, tolerance: 0))) {
    return true;
  }
  for (var i = 1; i < vertices.length; i++) {
    for (var j = 0; j < polygon.length; j++) {
      if (segmentsIntersect(
        vertices[i - 1],
        vertices[i],
        polygon[j],
        polygon[(j + 1) % polygon.length],
      )) {
        return true;
      }
    }
  }
  return false;
}

/// Uniform-grid broad phase. Giant objects use a bounded overflow set, so a
/// malformed or very large object cannot allocate millions of grid entries.
class SpatialIndex {
  SpatialIndex({this.cellSize = 96});
  final double cellSize;
  final Map<(int, int), Set<String>> _cells = {};
  final Map<String, Rect> _bounds = {};
  final Set<String> _overflow = {};
  int get length => _bounds.length;
  bool containsId(String id) => _bounds.containsKey(id);
  void clear() {
    _cells.clear();
    _bounds.clear();
    _overflow.clear();
  }

  int _cellBudget(Rect r) =>
      ((r.width / cellSize).ceil() + 2) * ((r.height / cellSize).ceil() + 2);

  Iterable<(int, int)> _keys(Rect r) sync* {
    final l = (r.left / cellSize).floor(), t = (r.top / cellSize).floor();
    final right = (r.right / cellSize).floor(),
        bottom = (r.bottom / cellSize).floor();
    for (var x = l; x <= right; x++) {
      for (var y = t; y <= bottom; y++) {
        yield (x, y);
      }
    }
  }

  void rebuild(Iterable<NoteObject> objects) {
    clear();
    for (final object in objects) {
      insert(object);
    }
  }

  void insert(NoteObject object) {
    final id = object.id;
    remove(id);
    final bounds = _bounds[id] = objectBounds(object);
    if (_cellBudget(bounds) > 4096) {
      _overflow.add(id);
      return;
    }
    for (final key in _keys(bounds)) {
      (_cells[key] ??= {}).add(id);
    }
  }

  void remove(String id) {
    // The stored rectangle and fixed cell size already describe membership.
    final bounds = _bounds.remove(id);
    if (bounds == null || _overflow.remove(id)) return;
    for (final key in _keys(bounds)) {
      final ids = _cells[key]!..remove(id);
      if (ids.isEmpty) _cells.remove(key);
    }
  }

  Set<String> query(Rect region) {
    final ids = <String>{};
    if (_cellBudget(region) > 16384) {
      ids.addAll(_bounds.keys);
    } else {
      ids.addAll(_overflow);
      for (final key in _keys(region)) {
        if (_cells[key] case final cell?) ids.addAll(cell);
      }
    }
    ids.removeWhere((id) {
      final bounds = _bounds[id]!;
      return !bounds.overlaps(region) && !region.contains(bounds.center);
    });
    return ids;
  }
}

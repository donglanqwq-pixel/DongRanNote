import 'dart:math' as math;
import 'dart:ui';

import 'geometry.dart';

/// Clamp both centered inserts and drag anchors, including batch offsets.
Offset initialImagePosition(Offset desired, Size imageSize, Size pageSize) =>
    Offset(
      desired.dx.clamp(0.0, math.max(0.0, pageSize.width - imageSize.width)),
      desired.dy.clamp(0.0, math.max(0.0, pageSize.height - imageSize.height)),
    );

/// Display geometry only: original image bytes and crop are never resampled.
/// Account for zoom and rotation so both screen dimensions fit, not just width.
Size initialImageSize({
  required Size aspectSize,
  required Size viewportSize,
  required Size pageSize,
  required double scale,
  required double rotation,
}) {
  if (aspectSize.isEmpty ||
      viewportSize.isEmpty ||
      pageSize.isEmpty ||
      !aspectSize.width.isFinite ||
      !aspectSize.height.isFinite ||
      !viewportSize.width.isFinite ||
      !viewportSize.height.isFinite ||
      !pageSize.width.isFinite ||
      !pageSize.height.isFinite ||
      !scale.isFinite ||
      scale <= 0 ||
      !rotation.isFinite) {
    return aspectSize;
  }
  final c = math.cos(rotation).abs(), s = math.sin(rotation).abs();
  final rotatedWidth = aspectSize.width * c + aspectSize.height * s;
  final rotatedHeight = aspectSize.width * s + aspectSize.height * c;
  final factor = [
    viewportSize.width * .7 / (rotatedWidth * scale),
    viewportSize.height * .7 / (rotatedHeight * scale),
    pageSize.width * .9 / aspectSize.width,
    pageSize.height * .9 / aspectSize.height,
  ].reduce(math.min);
  return Size(aspectSize.width * factor, aspectSize.height * factor);
}

/// A page-aligned region that fits the visible paper even after rotation.
/// [viewport] is the four ordered screen corners in page coordinates.
Rect visibleImageBatchArea(Rect paper, List<Offset> viewport) {
  List<Offset> clip(List<Offset> polygon, double Function(Offset) distance) {
    if (polygon.isEmpty) return polygon;
    final result = <Offset>[];
    var from = polygon.last;
    var before = distance(from);
    for (final to in polygon) {
      final after = distance(to);
      if (before * after < 0) {
        result.add(Offset.lerp(from, to, before / (before - after))!);
      }
      if (after >= 0) result.add(to);
      from = to;
      before = after;
    }
    return result;
  }

  var visible = clip(viewport, (p) => p.dx - paper.left);
  visible = clip(visible, (p) => paper.right - p.dx);
  visible = clip(visible, (p) => p.dy - paper.top);
  visible = clip(visible, (p) => paper.bottom - p.dy);
  if (visible.length < 3) return Rect.zero;
  final bounds = boundsOfPoints(visible);
  if (bounds.isEmpty) return Rect.zero;
  final center =
      visible.fold(Offset.zero, (sum, point) => sum + point) /
      visible.length.toDouble();

  // Fit a centered box against each edge, including the angled edges left
  // by the viewport. Checking only the enclosing bounds can hide corners.
  var factor = 1.0;
  for (var i = 0; i < visible.length; i++) {
    final from = visible[i];
    final edge = visible[(i + 1) % visible.length] - from;
    final reach =
        (edge.dy.abs() * bounds.width + edge.dx.abs() * bounds.height) / 2;
    if (reach == 0) continue;
    final relative = center - from;
    final room = (edge.dx * relative.dy - edge.dy * relative.dx).abs();
    factor = math.min(factor, room / reach);
  }
  return Rect.fromCenter(
    center: center,
    width: bounds.width * factor,
    height: bounds.height * factor,
  );
}

/// Layout for a file-picker batch. [sizes] are the maximum sizes derived
/// from the ordinary one-image insert; only display geometry changes.
List<Rect> initialImageBatchRects(
  List<Size> sizes,
  Rect area, {
  Rect? replacement,
}) {
  if (sizes.isEmpty) return const [];
  List<Rect> grid(Rect region) {
    final columns = math
        .sqrt(sizes.length * region.width / region.height)
        .round()
        .clamp(1, sizes.length);
    final rows = (sizes.length / columns).ceil();
    final width = region.width / columns;
    final height = region.height / rows;
    final inset = math.min(6.0, math.min(width, height) * .08);
    return List.generate(sizes.length, (i) {
      final size = sizes[i];
      final scale = math.min(
        1.0,
        math.min(
          (width - 2 * inset) / size.width,
          (height - 2 * inset) / size.height,
        ),
      );
      return Rect.fromCenter(
        center: Offset(
          region.left + (i % columns + .5) * width,
          region.top + (i ~/ columns + .5) * height,
        ),
        width: size.width * scale,
        height: size.height * scale,
      );
    });
  }

  if (replacement == null || !area.overlaps(replacement)) return grid(area);
  final obstacle = area.intersect(replacement.inflate(12));
  var best = <Rect>[];
  var bestArea = 0.0;
  for (final region in [
    Rect.fromLTRB(area.left, obstacle.bottom, area.right, area.bottom),
    Rect.fromLTRB(obstacle.right, area.top, area.right, area.bottom),
    Rect.fromLTRB(area.left, area.top, obstacle.left, area.bottom),
    Rect.fromLTRB(area.left, area.top, area.right, obstacle.top),
  ]) {
    if (region.isEmpty) continue;
    final candidate = grid(region);
    final score = candidate.fold(0.0, (sum, r) => sum + r.width * r.height);
    if (score > bestArea) {
      best = candidate;
      bestArea = score;
    }
  }
  final desiredArea = sizes.fold(0.0, (sum, s) => sum + s.width * s.height);
  if (bestArea >= .05 * desiredArea) return best;
  // A picture can already fill the paper. Use a compact corner group so the
  // replacement stays visible and the extra images remain on the same page.
  return grid(
    Rect.fromLTRB(
      area.right - area.width * .4,
      area.top,
      area.right,
      area.top + area.height * .4,
    ),
  );
}

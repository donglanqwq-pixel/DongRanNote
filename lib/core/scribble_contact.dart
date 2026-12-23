import 'dart:math' as math;
import 'dart:ui';

import 'eraser_segment_index.dart';
import 'geometry.dart';
import 'ink.dart';
import 'models.dart';
import 'scribble_range/nib_contact.dart';

/// Page-local, independently clipped fragments. Never join separate fragments
/// or pages with a synthetic segment. Objects must be the existing ink context,
/// excluding the candidate gesture and annotations used as labels.
class ScribbleContactPage {
  const ScribbleContactPage({
    required this.clip,
    required this.fragments,
    required this.objects,
    this.index,
  });
  final Rect clip;
  final List<List<Offset>> fragments;
  final List<NoteObject> objects;
  final SpatialIndex? index;
}

/// Activation requires proven contact with pre-existing editable ink. The
/// candidate is never part of [ScribbleContactPage.objects]. Self-crossings,
/// a filled gesture hull and nearby bounding boxes do not prove contact.
/// This is an execution precondition, independent of the classifier's score.
bool hasScribbleInkContact(
  Iterable<ScribbleContactPage> pages, {
  int maxWork = 1000000,
}) {
  var remaining = maxWork;
  bool take([int count = 1]) => (remaining -= count) >= 0;
  for (final page in pages) {
    if (!take() ||
        !page.clip.left.isFinite ||
        !page.clip.top.isFinite ||
        !page.clip.right.isFinite ||
        !page.clip.bottom.isFinite ||
        page.clip.isEmpty) {
      return false;
    }
    final parts = <(List<Offset>, EraserSegmentIndex)>[];
    Rect? bounds;
    for (final part in page.fragments) {
      if (!take(part.length)) return false;
      if (part.isEmpty) continue;
      if (part.any((p) => !p.dx.isFinite || !p.dy.isFinite)) return false;
      parts.add((part, EraserSegmentIndex(part)));
      final box = boundsOfPoints(part).inflate(.0001);
      bounds = bounds == null ? box : bounds.expandToInclude(box);
    }
    if (bounds == null) continue;
    final ids = page.index?.query(bounds);
    if (ids != null && ids.isEmpty) continue;
    for (final object in page.objects) {
      if (!take()) return false;
      if (object.type != ObjectType.ink ||
          object.locked ||
          object.opacity <= 0 ||
          (object.color >> 24) == 0 ||
          object.points.isEmpty ||
          (ids != null && !ids.contains(object.id)) ||
          !objectBounds(object).overlaps(bounds)) {
        continue;
      }
      if (!take(object.points.length)) return false;
      final display = inkDisplaySamplesWithinBudget(
        object,
        maxSamples: remaining,
      );
      if (display == null || !take(display.length)) return false;
      final scale = math.min(object.scaleX.abs(), object.scaleY.abs());
      for (var i = 0; i < display.length; i++) {
        if (!take()) return false;
        final before = display[math.max(0, i - 1)], current = display[i];
        // Clip the gesture, not the target centerline: an off-page nib can
        // still paint visible ink on the paper. A contact with the clipped
        // gesture is necessarily inside the visible page.
        final target = (
          objectToPage(object, before.point.offset),
          objectToPage(object, current.point.offset),
        );
        if (!target.$1.dx.isFinite ||
            !target.$1.dy.isFinite ||
            !target.$2.dx.isFinite ||
            !target.$2.dy.isFinite) {
          return false;
        }
        final startRadius =
            before.width *
            inkNibMinorRatio(before.point, object.brushPreset) *
            scale /
            2;
        final endRadius =
            current.width *
            inkNibMinorRatio(current.point, object.brushPreset) *
            scale /
            2;
        if (!startRadius.isFinite ||
            !endRadius.isFinite ||
            math.max(startRadius, endRadius) <= 0) {
          continue;
        }
        final search = Rect.fromPoints(
          target.$1,
          target.$2,
        ).inflate(math.max(startRadius, endRadius) + .0001);
        for (final (part, index) in parts) {
          final candidates = index.query(search);
          if (!take(candidates.length)) return false;
          for (final j in candidates) {
            final gesture = _clip(
              part[j],
              part[math.min(j + 1, part.length - 1)],
              page.clip,
            );
            if (gesture != null &&
                linearNibTouchesSegment(
                  target.$1,
                  target.$2,
                  startRadius,
                  endRadius,
                  gesture.$1,
                  gesture.$2,
                )) {
              return true;
            }
          }
        }
      }
    }
  }
  return false;
}

/// Exact segment/capsule contact with the rendered ink centerline and a
/// conservative inscribed nib radius. Both travel directions must touch ink;
/// one small target is sufficient. No object IDs, counts or density thresholds
/// carry intent. All geometry uses the same page units as the production canvas.
/// A shared work budget rejects the entire extra proposal, never old intent.
bool hasOpposingScribbleInkContact(
  List<ScribbleContactPage> pages,
  Offset axis, {
  int maxComparisons = 20000,
}) {
  if (!axis.dx.isFinite || !axis.dy.isFinite || axis.distance < 1e-8) {
    return false;
  }
  axis /= axis.distance;
  var remaining = maxComparisons;
  bool take([int count = 1]) => (remaining -= count) >= 0;
  var forward = false, backward = false;
  for (final page in pages) {
    if (!take() ||
        !page.clip.left.isFinite ||
        !page.clip.top.isFinite ||
        !page.clip.right.isFinite ||
        !page.clip.bottom.isFinite ||
        page.clip.isEmpty) {
      return false;
    }
    final segments = <(Offset, Offset, bool)>[];
    for (final part in page.fragments) {
      if (!take()) return false;
      for (var i = 1; i < part.length; i++) {
        if (!take()) return false;
        final segment = _clip(part[i - 1], part[i], page.clip);
        if (segment == null) continue;
        final delta = segment.$2 - segment.$1;
        final along = delta.dx * axis.dx + delta.dy * axis.dy;
        if (delta.distance < 1e-8 || along.abs() < delta.distance * .5) {
          continue;
        }
        segments.add((segment.$1, segment.$2, along > 0));
      }
    }
    if (segments.isEmpty) continue;
    final bounds = boundsOfPoints([
      for (final segment in segments) ...[segment.$1, segment.$2],
    ]).inflate(.001);
    for (final object in page.objects) {
      if (!take()) return false;
      if (object.type != ObjectType.ink ||
          object.locked ||
          object.opacity <= 0 ||
          (object.color >> 24) == 0 ||
          object.points.isEmpty ||
          !objectBounds(object).overlaps(bounds)) {
        continue;
      }
      if (!take(object.points.length)) return false;
      final display = inkDisplaySamplesWithinBudget(
        object,
        maxSamples: remaining,
      );
      if (display == null || !take(display.length)) return false;
      final scale = math.min(object.scaleX.abs(), object.scaleY.abs());
      for (var i = 0; i < display.length; i++) {
        if (!take()) return false;
        final previous = display[math.max(0, i - 1)], current = display[i];
        final target = _clip(
          objectToPage(object, previous.point.offset),
          objectToPage(object, current.point.offset),
          page.clip,
        );
        if (target == null) continue;
        final radius =
            math.min(
              previous.width *
                  inkNibMinorRatio(previous.point, object.brushPreset),
              current.width *
                  inkNibMinorRatio(current.point, object.brushPreset),
            ) *
            scale /
            2;
        if (!radius.isFinite || radius <= 0) continue;
        for (final segment in segments) {
          if (!take()) return false;
          if (inkSegmentContactIntervals(
            segment.$1,
            segment.$2,
            target.$1,
            target.$2,
            radius,
          ).isEmpty) {
            continue;
          }
          if (segment.$3) {
            forward = true;
          } else {
            backward = true;
          }
          if (forward && backward) return true;
        }
      }
    }
  }
  return forward && backward;
}

/// Liang–Barsky clipping retains real segment boundaries, including segments
/// crossing a page with neither endpoint inside it. No off-page bridge exists.
(Offset, Offset)? _clip(Offset a, Offset b, Rect rect) {
  if (!a.dx.isFinite || !a.dy.isFinite || !b.dx.isFinite || !b.dy.isFinite) {
    return null;
  }
  final delta = b - a;
  var start = 0.0, end = 1.0;
  for (final pair in [
    (-delta.dx, a.dx - rect.left),
    (delta.dx, rect.right - a.dx),
    (-delta.dy, a.dy - rect.top),
    (delta.dy, rect.bottom - a.dy),
  ]) {
    if (pair.$1.abs() < 1e-12) {
      if (pair.$2 < 0) return null;
      continue;
    }
    final t = pair.$2 / pair.$1;
    if (pair.$1 < 0) {
      start = math.max(start, t);
    } else {
      end = math.min(end, t);
    }
    if (end < start) return null;
  }
  return (Offset.lerp(a, b, start)!, Offset.lerp(a, b, end)!);
}

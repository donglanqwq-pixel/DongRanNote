import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

/// Stable page-local coordinates inside one vertically stacked document space.
/// Gaps are navigation space and can never receive document objects.
class ContinuousPageLayout {
  ContinuousPageLayout(List<NotePage> pages, {double? gap})
    : this._(List.unmodifiable(pages), gap);

  /// Notebook pages are immutable. A new content revision can share the
  /// placement and ID index without retaining any previous page bodies.
  ContinuousPageLayout.forNotebook(
    Notebook note, [
    ContinuousPageLayout? previous,
  ]) : this._(note.pages, note.pageGap, previous);

  ContinuousPageLayout._(
    this.pages,
    this.pageGap, [
    ContinuousPageLayout? previous,
  ]) {
    if (previous != null &&
        previous.pageGap == pageGap &&
        previous.pages.length == pages.length &&
        preservesPlacement(
          previous.pages,
          pages,
          beforeGap: pageGap,
          afterGap: pageGap,
        )) {
      bounds = previous.bounds;
      size = previous.size;
      _indices = previous._indices;
      return;
    }
    final width = pages.fold<double>(0, (w, p) => math.max(w, p.width));
    var top = 0.0;
    final rects = <Rect>[];
    _indices = {};
    for (final (index, page) in pages.indexed) {
      _indices[page.id] = index;
      rects.add(
        Rect.fromLTWH((width - page.width) / 2, top, page.width, page.height),
      );
      top += page.height;
      if (index + 1 < pages.length && !joinsNext(index)) top += gap;
    }
    bounds = UnmodifiableListView(rects);
    size = Size(width, top);
  }

  late final Map<String, int> _indices;
  int indexOf(String? id) => _indices[id] ?? -1;
  bool contains(String id) => _indices.containsKey(id);

  final List<NotePage> pages;
  final double? pageGap;
  double get gap => pageGap ?? 24;
  late final List<Rect> bounds;
  late final Size size;

  /// Zero manual spacing joins every pair; automatic spacing joins only
  /// explicitly continuous sheets of the same Markdown source.
  bool joinsNext(int index) =>
      index >= 0 &&
      index + 1 < pages.length &&
      (gap == 0 || pageGap == null && _joined(pages[index], pages[index + 1]));

  static bool _joined(NotePage top, NotePage bottom) {
    final before = top.background, after = bottom.background;
    return before.kind == BackgroundKind.markdown &&
        after.kind == BackgroundKind.markdown &&
        before.markdownContinuous &&
        after.markdownContinuous &&
        before.assetId != null &&
        before.assetId == after.assetId &&
        after.sourcePage == before.sourcePage + 1;
  }

  /// An edit can change paper contents without moving any page. Only the
  /// ordered dimensions, joins and maximum width determine existing bounds.
  static bool preservesPlacement(
    List<NotePage> before,
    List<NotePage> after, {
    double? beforeGap,
    double? afterGap,
  }) {
    if (identical(before, after) && beforeGap == afterGap) return true;
    if (after.length < before.length) return false;
    for (var i = 0; i < before.length; i++) {
      final a = before[i], b = after[i];
      if (i > 0 &&
          (beforeGap != afterGap ||
              !identical(a, b) ||
              !identical(before[i - 1], after[i - 1])) &&
          _gapBetween(before[i - 1], a, beforeGap) !=
              _gapBetween(after[i - 1], b, afterGap)) {
        return false;
      }
      if (identical(a, b)) continue;
      if (a.id != b.id || a.width != b.width || a.height != b.height) {
        return false;
      }
    }
    if (before.length == after.length) return true;
    final width = before.fold<double>(0, (w, p) => math.max(w, p.width));
    return after.skip(before.length).every((p) => p.width <= width);
  }

  static double _gapBetween(NotePage before, NotePage after, double? gap) =>
      gap ?? (_joined(before, after) ? 0 : 24);

  Offset offsetOf(int pageIndex) => bounds[pageIndex].topLeft;
  Offset toPage(int pageIndex, Offset point) => point - offsetOf(pageIndex);
  Offset toDocument(int pageIndex, Offset point) => point + offsetOf(pageIndex);

  int? pageAt(Offset point) {
    var index = _firstPageAt(point.dy);
    if (index >= bounds.length) return null;
    var rect = bounds[index];
    if (point.dy == rect.bottom && joinsNext(index)) {
      final next = bounds[index + 1];
      if (next.width >= rect.width &&
          point.dx >= next.left &&
          point.dx <= next.right) {
        index++;
        rect = next;
      }
    }
    return point.dy >= rect.top &&
            point.dx >= rect.left &&
            point.dx <= rect.right
        ? index
        : null;
  }

  /// Includes a small prefetch margin without mounting an entire long notebook.
  List<int> visiblePages(Rect viewport, {double margin = 120}) {
    final expanded = viewport.inflate(margin);
    final result = <int>[];
    for (var i = _firstPageAt(expanded.top); i < bounds.length; i++) {
      if (bounds[i].top > expanded.bottom) break;
      if (bounds[i].overlaps(expanded)) result.add(i);
    }
    return result;
  }

  /// Tests the actual viewport polygon, excluding pages that merely intersect
  /// its bounding box after rotation. Edge-only contact is not visible paper.
  List<int> pagesIntersectingPolygon(List<Offset> polygon) {
    if (polygon.length < 3) return const [];
    final left = polygon.map((p) => p.dx).reduce(math.min);
    final top = polygon.map((p) => p.dy).reduce(math.min);
    final right = polygon.map((p) => p.dx).reduce(math.max);
    final bottom = polygon.map((p) => p.dy).reduce(math.max);
    return [
      for (final index in visiblePages(
        Rect.fromLTRB(left, top, right, bottom),
        margin: 0,
      ))
        if (_polygonOverlapsRect(polygon, bounds[index])) index,
    ];
  }

  int _firstPageAt(double y) {
    var low = 0, high = bounds.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (bounds[middle].bottom < y) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  static bool _polygonOverlapsRect(List<Offset> polygon, Rect rect) {
    final corners = [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ];
    final axes = [
      const Offset(1, 0),
      const Offset(0, 1),
      for (var i = 0; i < polygon.length; i++)
        Offset(
          -(polygon[(i + 1) % polygon.length].dy - polygon[i].dy),
          polygon[(i + 1) % polygon.length].dx - polygon[i].dx,
        ),
    ];
    for (final axis in axes) {
      if (axis.distanceSquared < 1e-16) continue;
      double project(Offset p) => p.dx * axis.dx + p.dy * axis.dy;
      final p = polygon.map(project), r = corners.map(project);
      if (p.reduce(math.max) <= r.reduce(math.min) ||
          r.reduce(math.max) <= p.reduce(math.min)) {
        return false;
      }
    }
    return true;
  }

  /// Clips each polyline segment, including the interpolated boundary samples.
  /// Separate re-entries stay separate so no invisible gap becomes a diagonal.
  Map<int, List<List<InkPoint>>> splitInk(
    Iterable<InkPoint> points, {
    Set<String>? allowedPageIds,
  }) {
    final stroke = _PageSamples(this);
    for (final point in points) {
      stroke.add(point);
    }
    final indices = stroke.fragments.keys.toList()..sort();
    return {
      for (final index in indices)
        if (allowedPageIds == null || allowedPageIds.contains(pages[index].id))
          index: stroke.fragments[index]!,
    };
  }

  (InkPoint, InkPoint)? _clipForPage(int index, InkPoint a, InkPoint b) {
    final rect = bounds[index];
    final clipped = _clip(a, b, rect);
    if (clipped == null) return null;
    // Shared horizontal strokes belong to the wider sheet (the next one on
    // ties). Crossings retain both boundary samples, without isolated dots.
    if (joinsNext(index) &&
        clipped.$1.y == rect.bottom &&
        clipped.$2.y == rect.bottom &&
        (bounds[index + 1].width >= rect.width ||
            a.y > rect.bottom ||
            b.y > rect.bottom)) {
      return null;
    }
    if (joinsNext(index - 1) &&
        clipped.$1.y == rect.top &&
        clipped.$2.y == rect.top &&
        (bounds[index - 1].width > rect.width ||
            a.y < rect.top ||
            b.y < rect.top)) {
      return null;
    }
    return clipped;
  }

  static (InkPoint, InkPoint)? _clip(InkPoint a, InkPoint b, Rect rect) {
    // Most segments are entirely on one page. Preserve hardware endpoints
    // exactly: lerp(a,b,1) can round away from b and falsely end the stroke.
    bool inside(InkPoint p) =>
        p.x >= rect.left &&
        p.x <= rect.right &&
        p.y >= rect.top &&
        p.y <= rect.bottom;
    if (inside(a) && inside(b)) return (a, b);
    final dx = b.x - a.x, dy = b.y - a.y;
    var enter = 0.0, leave = 1.0;
    final p = [-dx, dx, -dy, dy];
    final q = [
      a.x - rect.left,
      rect.right - a.x,
      a.y - rect.top,
      rect.bottom - a.y,
    ];
    for (var i = 0; i < 4; i++) {
      if (p[i].abs() < 1e-12) {
        if (q[i] < 0) return null;
        continue;
      }
      final t = q[i] / p[i];
      if (p[i] < 0) {
        enter = math.max(enter, t);
      } else {
        leave = math.min(leave, t);
      }
      if (enter > leave) return null;
    }
    InkPoint at(double t) => t == 0
        ? a
        : t == 1
        ? b
        : InkPoint.lerp(a, b, t);
    return (at(enter), at(leave));
  }
}

/// One clipping cursor for both a live gesture and the samples stored on lift.
/// Only fragments ending inside their page can accept the next segment.
abstract class PageInkStream<T extends Object> {
  PageInkStream(this.layout);

  PageInkStream.continuation(PageInkStream<T> source, T Function(T) fork)
    : layout = source.layout,
      _previous = source._previous,
      sampleCount = source.sampleCount {
    for (final entry in source._fragments.entries) {
      final parts = _fragments[entry.key] = List.of(entry.value);
      if (source._endedAt[entry.key] == sampleCount) {
        _endedAt[entry.key] = sampleCount;
        parts.last = fork(parts.last);
      }
    }
  }

  final ContinuousPageLayout layout;
  final _fragments = <int, List<T>>{};
  late final Map<int, List<T>> fragments = UnmodifiableMapView(_fragments);
  final _endedAt = <int, int>{};
  InkPoint? _previous;
  int sampleCount = 0, clippedSegments = 0, appendedPoints = 0;

  T startFragment(InkPoint point);
  InkPoint lastPoint(T fragment);
  void appendPoint(T fragment, InkPoint point);

  void add(InkPoint point) {
    final previous = _previous;
    _previous = point;
    sampleCount++;
    if (previous == null) {
      final index = layout.pageAt(point.offset);
      if (index != null) {
        _fragments[index] = [
          startFragment(point.translated(-layout.offsetOf(index))),
        ];
        appendedPoints++;
      }
      return;
    }
    // The first segment replaces the provisional dot, including at a seam.
    if (sampleCount == 2) _fragments.clear();
    final minY = math.min(previous.y, point.y);
    final maxY = math.max(previous.y, point.y);
    for (
      var index = layout._firstPageAt(minY);
      index < layout.bounds.length;
      index++
    ) {
      final rect = layout.bounds[index];
      if (rect.top > maxY) break;
      final hit = layout._clipForPage(index, previous, point);
      if (hit == null) continue;
      clippedSegments++;
      final parts = _fragments[index] ??= [];
      // The previous segment ended at this exact input sample on this sheet.
      // Re-entry after even one missed segment must start a new fragment.
      if (_endedAt[index] != sampleCount - 1 || !identical(hit.$1, previous)) {
        parts.add(startFragment(hit.$1.translated(-rect.topLeft)));
        appendedPoints++;
      }
      final end = hit.$2.translated(-rect.topLeft);
      if (!end.sameSampleAs(lastPoint(parts.last))) {
        appendPoint(parts.last, end);
        appendedPoints++;
      }
      if (identical(hit.$2, point)) _endedAt[index] = sampleCount;
    }
  }
}

class _PageSamples extends PageInkStream<List<InkPoint>> {
  _PageSamples(super.layout);

  @override
  List<InkPoint> startFragment(InkPoint point) => [point];
  @override
  InkPoint lastPoint(List<InkPoint> fragment) => fragment.last;
  @override
  void appendPoint(List<InkPoint> fragment, InkPoint point) =>
      fragment.add(point);
}

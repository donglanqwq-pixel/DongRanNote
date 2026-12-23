import 'dart:collection';

import 'continuous_layout.dart';
import 'ink.dart';
import 'models.dart';

/// One independently smoothed page-local fragment. A completed fragment is
/// retained; extending a different fragment never rebuilds its geometry.
class ContinuousInkFragment {
  ContinuousInkFragment(BrushPreset brush, InkPoint first)
    : outline = InkOutlineBuilder(brush),
      grain = InkGrainBuilder(brush),
      last = first {
    add(first);
  }

  ContinuousInkFragment._preview(ContinuousInkFragment source)
    : outline = source.outline.previewContinuation(),
      grain = source.grain.previewContinuation(),
      last = source.last,
      pointCount = source.pointCount;

  final InkOutlineBuilder outline;
  final InkGrainBuilder grain;
  InkPoint last;
  int pointCount = 0;
  void add(InkPoint point) {
    outline.add(point);
    grain.add(point);
    last = point;
    pointCount++;
  }
}

/// Incremental equivalent of ContinuousPageLayout.splitInk for one gesture.
/// Input is in document coordinates; outputs are page-local. Recreate this
/// builder when the layout or the source-page coordinate frame changes.
class ContinuousInkPreview {
  ContinuousInkPreview(this.layout, this.brush);
  final ContinuousPageLayout layout;
  final BrushPreset brush;
  final Map<int, List<ContinuousInkFragment>> _fragments = {};
  late final Map<int, List<ContinuousInkFragment>> fragments =
      UnmodifiableMapView(_fragments);
  Map<int, ContinuousInkFragment> _active = {};
  InkPoint? _previous;
  int sampleCount = 0, clippedSegments = 0, appendedPoints = 0;

  /// Reuses completed page fragments and borrows only active fragment prefixes.
  /// The returned preview expires when this source receives another sample.
  ContinuousInkPreview previewContinuation() {
    final next = ContinuousInkPreview(layout, brush)
      .._previous = _previous
      ..sampleCount = sampleCount;
    for (final entry in _fragments.entries) {
      final active = _active[entry.key];
      next._fragments[entry.key] = [
        for (final fragment in entry.value)
          if (identical(fragment, active))
            ContinuousInkFragment._preview(fragment)
          else
            fragment,
      ];
      if (active != null) {
        next._active[entry.key] = next._fragments[entry.key]!.last;
      }
    }
    return next;
  }

  void add(InkPoint point) {
    final previous = _previous;
    _previous = point;
    sampleCount++;
    if (previous == null) {
      final index = layout.pageAt(point.offset);
      if (index != null) {
        _fragments[index] = [
          ContinuousInkFragment(
            brush,
            point.translated(-layout.offsetOf(index)),
          ),
        ];
        appendedPoints++;
      }
      return;
    }
    // Batch splitting treats the singleton separately; at the second input
    // its first real clipped segment replaces the provisional dot.
    if (sampleCount == 2) _fragments.clear();
    final nextActive = <int, ContinuousInkFragment>{};
    for (final (index, start, end, endsInside) in layout.clipInkSegment(
      previous,
      point,
    )) {
      clippedSegments++;
      var current = _active[index];
      if (current == null ||
          (current.last.offset - start.offset).distance > 1e-7 ||
          (current.last.time - start.time).abs() > 1e-7) {
        current = ContinuousInkFragment(brush, start);
        (_fragments[index] ??= []).add(current);
        appendedPoints++;
      }
      if (!end.sameSampleAs(current.last)) {
        current.add(end);
        appendedPoints++;
      }
      if (endsInside) nextActive[index] = current;
    }
    // A segment missing a page or exiting it breaks that page's continuity.
    _active = nextActive;
  }
}

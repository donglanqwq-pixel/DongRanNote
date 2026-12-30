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

  ContinuousInkFragment.previewContinuation(ContinuousInkFragment source)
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
class ContinuousInkPreview extends PageInkStream<ContinuousInkFragment> {
  ContinuousInkPreview(super.layout, this.brush);
  final BrushPreset brush;

  ContinuousInkPreview._preview(ContinuousInkPreview source)
    : brush = source.brush,
      super.continuation(source, ContinuousInkFragment.previewContinuation);

  /// The returned preview expires when this source receives another sample.
  ContinuousInkPreview previewContinuation() =>
      ContinuousInkPreview._preview(this);

  @override
  ContinuousInkFragment startFragment(InkPoint point) =>
      ContinuousInkFragment(brush, point);
  @override
  InkPoint lastPoint(ContinuousInkFragment fragment) => fragment.last;
  @override
  void appendPoint(ContinuousInkFragment fragment, InkPoint point) =>
      fragment.add(point);
}

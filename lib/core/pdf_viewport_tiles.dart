import 'dart:math' as math;
import 'dart:ui';

/// A source-grid tile, including its sampling gutter, and its paper placement.
class PdfTileRegion {
  const PdfTileRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.fullWidth,
    required this.fullHeight,
    required this.destination,
    required this.clip,
  });

  final int x;
  final int y;
  final int width;
  final int height;
  final int fullWidth;
  final int fullHeight;

  /// Placement of the complete rendered image, including its gutter.
  final Rect destination;

  /// The tile's core area within the paper, independent of the viewport.
  final Rect clip;

  int get bytes => width * height * 4;
}

const _tilePixels = 512;
const _gutterPixels = 2;
const _maximumFullPixels = 1 << 30;

/// Plans only tiles intersecting [visible], in paper-local points.
///
/// [crop] locates the paper within the normalized original PDF page. Source
/// tiles stay anchored to that original page so panning reuses rendered tiles.
/// Start at screen density. Reduce both axes together only when the visible
/// grid plus its gutters would exceed the aggregate RGBA [byteBudget].
List<PdfTileRegion> pdfViewportTiles({
  required Size pageSize,
  required Rect crop,
  required Rect visible,
  required double pixelScale,
  required int byteBudget,
}) {
  if (!pageSize.width.isFinite ||
      !pageSize.height.isFinite ||
      pageSize.isEmpty ||
      !_finiteRect(crop) ||
      !_finiteRect(visible) ||
      !pixelScale.isFinite ||
      pixelScale <= 0 ||
      byteBudget < 4) {
    return const [];
  }
  crop = crop.intersect(const Rect.fromLTWH(0, 0, 1, 1));
  final paper = Offset.zero & pageSize;
  visible = visible.intersect(paper);
  if (crop.isEmpty || visible.isEmpty) return const [];

  final scale = math.min(
    pixelScale,
    math.min(
      _maximumFullPixels * crop.width / pageSize.width,
      _maximumFullPixels * crop.height / pageSize.height,
    ),
  );
  var fullWidth = math.max(1, (pageSize.width * scale / crop.width).ceil());
  var fullHeight = math.max(1, (pageSize.height * scale / crop.height).ceil());

  while (true) {
    final columns = _TileAxis(
      fullPixels: fullWidth,
      cropStart: crop.left,
      cropExtent: crop.width,
      paperExtent: pageSize.width,
      visibleStart: visible.left,
      visibleEnd: visible.right,
    );
    final rows = _TileAxis(
      fullPixels: fullHeight,
      cropStart: crop.top,
      cropExtent: crop.height,
      paperExtent: pageSize.height,
      visibleStart: visible.top,
      visibleEnd: visible.bottom,
    );
    if (columns.totalPixels * rows.totalPixels * 4 <= byteBudget) {
      final tiles = <PdfTileRegion>[];
      for (var row = rows.first; row <= rows.last; row++) {
        final top = rows.start(row);
        final bottom = rows.end(row);
        for (var column = columns.first; column <= columns.last; column++) {
          final left = columns.start(column);
          final right = columns.end(column);
          final clip = Rect.fromLTRB(
            columns.paperPosition(column * _tilePixels),
            rows.paperPosition(row * _tilePixels),
            columns.paperPosition(
              math.min((column + 1) * _tilePixels, fullWidth),
            ),
            rows.paperPosition(math.min((row + 1) * _tilePixels, fullHeight)),
          ).intersect(paper);
          if (clip.isEmpty) continue;
          tiles.add(
            PdfTileRegion(
              x: left,
              y: top,
              width: right - left,
              height: bottom - top,
              fullWidth: fullWidth,
              fullHeight: fullHeight,
              destination: Rect.fromLTRB(
                columns.paperPosition(left),
                rows.paperPosition(top),
                columns.paperPosition(right),
                rows.paperPosition(bottom),
              ),
              clip: clip,
            ),
          );
        }
      }
      final center = visible.center;
      tiles.sort((a, b) {
        final distance = (a.clip.center - center).distanceSquared.compareTo(
          (b.clip.center - center).distanceSquared,
        );
        if (distance != 0) return distance;
        final row = a.y.compareTo(b.y);
        return row != 0 ? row : a.x.compareTo(b.x);
      });
      return tiles;
    }
    // Always make progress, including 2-pixel dimensions at the lowest budget.
    fullWidth = _lowerResolution(fullWidth);
    fullHeight = _lowerResolution(fullHeight);
  }
}

bool _finiteRect(Rect rect) =>
    rect.left.isFinite &&
    rect.top.isFinite &&
    rect.right.isFinite &&
    rect.bottom.isFinite;

int _lowerResolution(int pixels) =>
    pixels <= 1 ? 1 : math.min(pixels - 1, (pixels / math.sqrt(2)).ceil());

class _TileAxis {
  _TileAxis({
    required this.fullPixels,
    required this.cropStart,
    required this.cropExtent,
    required this.paperExtent,
    required double visibleStart,
    required double visibleEnd,
  }) {
    final maxIndex = (fullPixels - 1) ~/ _tilePixels;
    first =
        ((cropStart + visibleStart / paperExtent * cropExtent) *
                fullPixels /
                _tilePixels)
            .floor()
            .clamp(0, maxIndex);
    last =
        (((cropStart + visibleEnd / paperExtent * cropExtent) *
                        fullPixels /
                        _tilePixels)
                    .ceil() -
                1)
            .clamp(first, maxIndex);
  }

  final int fullPixels;
  final double cropStart;
  final double cropExtent;
  final double paperExtent;
  late final int first;
  late final int last;

  int start(int index) => math.max(0, index * _tilePixels - _gutterPixels);
  int end(int index) =>
      math.min(fullPixels, (index + 1) * _tilePixels + _gutterPixels);

  // Interior borders contribute two gutters each; no enumeration is needed
  // until the entire plan is known to fit the caller's budget.
  int get totalPixels =>
      end(last) - start(first) + (last - first) * _gutterPixels * 2;

  double paperPosition(int pixel) =>
      (pixel / fullPixels - cropStart) / cropExtent * paperExtent;
}

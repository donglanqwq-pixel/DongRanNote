import 'dart:math' as math;
import 'dart:ui';

/// Beyond this long edge the editor refines only the visible part of the PDF.
const pdfPreviewLimit = 2048;

/// Full-source resolution needed by a cropped page at its current screen scale.
/// Quantized to avoid a new PDF render for every pinch sample. MediaService's
/// shared decoded-memory budget may choose a smaller actual bitmap.
int pdfDisplayPixels({
  required Size pageSize,
  required Rect crop,
  required double scale,
  required double devicePixelRatio,
}) {
  if (pageSize.isEmpty ||
      !pageSize.width.isFinite ||
      !pageSize.height.isFinite ||
      crop.isEmpty ||
      !crop.width.isFinite ||
      !crop.height.isFinite ||
      !scale.isFinite ||
      scale <= 0 ||
      !devicePixelRatio.isFinite ||
      devicePixelRatio <= 0) {
    return 1600;
  }
  final requested =
      math.max(pageSize.width / crop.width, pageSize.height / crop.height) *
      scale *
      devicePixelRatio;
  for (final bucket in [512, 1024, 1600, 2048, 3072, 4096, 6144, 8192]) {
    if (requested <= bucket) return bucket;
  }
  return 8192;
}

import 'dart:math' as math;
import 'dart:ui';

import 'geometry.dart';
import 'models.dart';

/// Full-source pixel demand, not a request to alter the original asset.
/// Keep both axes: a stretched object may need more source samples on either
/// axis even when its on-screen longest edge remains unchanged.
typedef ImagePixelDemand = ({double width, double height});

ImagePixelDemand imageDisplayPixelDemand({
  required double width,
  required double height,
  double scaleX = 1,
  double scaleY = 1,
  double cropWidth = 1,
  double cropHeight = 1,
  required double viewportScale,
  required double devicePixelRatio,
}) {
  if (!width.isFinite ||
      !height.isFinite ||
      width <= 0 ||
      height <= 0 ||
      !scaleX.isFinite ||
      !scaleY.isFinite ||
      !viewportScale.isFinite ||
      viewportScale <= 0 ||
      !devicePixelRatio.isFinite ||
      devicePixelRatio <= 0 ||
      !cropWidth.isFinite ||
      cropWidth <= 0 ||
      cropWidth > 1 ||
      !cropHeight.isFinite ||
      cropHeight <= 0 ||
      cropHeight > 1) {
    throw ArgumentError('Image display geometry must be finite and valid');
  }
  final density = viewportScale * devicePixelRatio;
  return (
    width: width * scaleX.abs() * density / cropWidth,
    height: height * scaleY.abs() * density / cropHeight,
  );
}

/// Merge demands before decoding a shared asset, independently on both axes.
ImagePixelDemand mergeImagePixelDemand(
  ImagePixelDemand a,
  ImagePixelDemand b,
) => (width: math.max(a.width, b.width), height: math.max(a.height, b.height));

/// Base image demands for one page, using its own coordinates. Shared by the
/// first visible frame and the editor's later viewport updates.
Map<String, ImagePixelDemand> pageImagePixelDemands(
  NotePage page,
  Rect visible,
  double scale,
  double dpr,
) {
  final demands = <String, ImagePixelDemand>{};
  void add(String id, ImagePixelDemand demand) {
    // Group adjacent viewport sizes to avoid churn during small zoom changes.
    final rounded = (
      width: (demand.width / 128).ceil() * 128.0,
      height: (demand.height / 128).ceil() * 128.0,
    );
    final previous = demands[id];
    demands[id] = previous == null
        ? rounded
        : mergeImagePixelDemand(previous, rounded);
  }

  final background = page.background;
  final backgroundId = background.assetId;
  if (background.kind == BackgroundKind.image && backgroundId != null) {
    add(
      backgroundId,
      imageDisplayPixelDemand(
        width: page.width,
        height: page.height,
        cropWidth: background.crop.width,
        cropHeight: background.crop.height,
        viewportScale: scale,
        devicePixelRatio: dpr,
      ),
    );
  }
  for (final object in page.objects) {
    final id = object.assetId;
    if (object.type != ObjectType.image ||
        id == null ||
        !objectBounds(object).overlaps(visible)) {
      continue;
    }
    add(
      id,
      imageDisplayPixelDemand(
        width: object.width,
        height: object.height,
        scaleX: object.scaleX,
        scaleY: object.scaleY,
        cropWidth: object.crop.width,
        cropHeight: object.crop.height,
        viewportScale: scale,
        devicePixelRatio: dpr,
      ),
    );
  }
  return demands;
}

/// Quantize decode upgrades so tiny pinch changes do not repeatedly decode.
/// The caller must still enforce its shared byte budget and not upscale beyond
/// the source. Crop reconstruction requires source aspect ratio at this stage.
int imageDecodeLongEdge({
  required ImagePixelDemand demand,
  required int sourceWidth,
  required int sourceHeight,
  int maxDimension = 8192,
}) {
  if (sourceWidth < 1 ||
      sourceHeight < 1 ||
      maxDimension < 1 ||
      !demand.width.isFinite ||
      !demand.height.isFinite ||
      demand.width < 0 ||
      demand.height < 0) {
    throw ArgumentError('Invalid image decode demand or source dimensions');
  }
  final sourceEdge = math.max(sourceWidth, sourceHeight);
  final cap = math.min(sourceEdge, maxDimension);
  final ratio = math.max(
    demand.width / sourceWidth,
    demand.height / sourceHeight,
  );
  final desired = (sourceEdge * ratio).clamp(1.0, cap.toDouble());
  var bucket = math.min(256, cap);
  while (bucket < desired && bucket < cap) {
    bucket = math.min(bucket * 2, cap);
  }
  return bucket;
}

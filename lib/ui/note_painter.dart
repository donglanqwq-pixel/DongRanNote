import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/geometry.dart';
import '../core/models.dart';
import '../core/paper_space.dart';
import '../core/paper_appearance.dart';
import '../core/brand_watermark.dart';
import '../core/brand_watermark_icon.dart';
import '../core/ink.dart';
import '../core/text_fonts.dart';
import '../core/note_text_layout.dart';
import '../data/media_service.dart';

void applyObjectTransform(Canvas canvas, NoteObject object) {
  canvas.translate(object.center.dx, object.center.dy);
  canvas.rotate(object.rotation);
  canvas.scale(object.scaleX, object.scaleY);
  canvas.translate(-object.width / 2, -object.height / 2);
}

Path shapePath(NoteObject object) {
  final w = object.width, h = object.height;
  final path = Path();
  switch (object.shape) {
    case ShapeKind.line:
      path.moveTo(0, 0);
      path.lineTo(w, h);
    case ShapeKind.arrow:
      path.moveTo(0, 0);
      path.lineTo(w, h);
      final angle = math.atan2(h, w),
          length = math.min(18.0, math.sqrt(w * w + h * h) / 3);
      path.moveTo(
        w - length * math.cos(angle - .48),
        h - length * math.sin(angle - .48),
      );
      path.lineTo(w, h);
      path.lineTo(
        w - length * math.cos(angle + .48),
        h - length * math.sin(angle + .48),
      );
    case ShapeKind.rectangle:
      path.addRect(Rect.fromLTWH(0, 0, w, h));
    case ShapeKind.circle:
    case ShapeKind.ellipse:
      path.addOval(Rect.fromLTWH(0, 0, w, h));
    case ShapeKind.triangle:
    case ShapeKind.parallelogram:
    case ShapeKind.trapezoid:
      path.addPolygon(polygonCorners(object), true);
  }
  return path;
}

final _inkPaintBounds = Expando<Rect>();
final _inkLocalPaintBounds = Expando<({NoteObject object, Rect bounds})>();
final _repeatedInkSamples = Expando<Set<List<InkPoint>>>();

Set<List<InkPoint>> _repeatedSamples(List<NoteObject> objects) =>
    _repeatedInkSamples[objects] ??= () {
      final seen = <List<InkPoint>>{}, repeated = <List<InkPoint>>{};
      for (final object in objects) {
        if (object.type == ObjectType.ink && !seen.add(object.points)) {
          repeated.add(object.points);
        }
      }
      return repeated;
    }();

Rect inkPaintBounds(NoteObject object) {
  if (object.points.isEmpty) return Rect.zero;
  return _inkPaintBounds[object] ??= () {
    // Imported samples can exceed their object's nominal width or height.
    // The midpoint splines stay inside the raw sample envelope.
    var cached = _inkLocalPaintBounds[object.points];
    if (cached == null || !cached.object.hasSameInkAppearance(object)) {
      final local = boundsOfPoints(object.points.map((point) => point.offset))
          .inflate(
            math.max(
              .04,
              object.strokeWidth * inkRadiusFactor(object.brushPreset),
            ),
          );
      cached = (object: object, bounds: local);
      _inkLocalPaintBounds[object.points] = cached;
    }
    final local = cached.bounds;
    return boundsOfPoints([
      objectToPage(object, local.topLeft),
      objectToPage(object, local.topRight),
      objectToPage(object, local.bottomLeft),
      objectToPage(object, local.bottomRight),
    ]);
  }();
}

bool _inkMayIntersect(NoteObject object, Rect viewport) {
  if (object.points.isEmpty || viewport.isEmpty) return false;
  final bounds = inkPaintBounds(object);
  return !bounds.isFinite || bounds.overlaps(viewport);
}

class NotePainter extends CustomPainter {
  NotePainter({
    required this.page,
    required this.media,
    this.inkCache,
    this.inkViewport,
    this.appearance = const PaperRenderOptions(),
    this.backgroundEnabled = true,
    this.joinedPaper = false,
    this.pdfPixels = 1600,
    this.allowBackgroundPreview = false,
    this.watermark,
    this.watermarkOpacity = .35,
    this.watermarkSize = 12,
    this.watermarkMargin = 18,
    this.showMissing = true,
  }) : super(repaint: media);
  final NotePage page;
  final MediaService media;
  final InkRenderCache? inkCache;

  /// Conservative page-local region for on-screen ink. Full page exports
  /// and thumbnails paint without this bound.
  final Rect? inkViewport;
  final PaperRenderOptions appearance;
  final bool backgroundEnabled, showMissing;

  /// Shared continuous edges are ownership boundaries, not paper silhouettes.
  final bool joinedPaper;
  final int pdfPixels;
  final bool allowBackgroundPreview;
  final String? watermark;
  final double watermarkOpacity, watermarkSize, watermarkMargin;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / page.width, size.height / page.height);
    canvas.clipRect(Offset.zero & page.size, doAntiAlias: !joinedPaper);
    if (backgroundEnabled) paintBackground(canvas);
    if (inkCache != null) {
      _paintCachedObjects(canvas);
    } else {
      for (final object in page.objects) {
        paintObject(canvas, object);
      }
    }
    if (watermark?.isNotEmpty ?? false) {
      final color = const Color(0xff53616c).withValues(alpha: watermarkOpacity);
      if (watermark == defaultBrandWatermark) {
        final mark = BrandWatermark(watermarkSize, page.width * .7);
        canvas.save();
        canvas.translate(
          page.width - mark.size.width - watermarkMargin,
          page.height - mark.size.height - watermarkMargin,
        );
        paintWatermarkIcon(
          canvas,
          watermarkSize,
          1.16 * watermarkSize,
          watermarkOpacity,
        );
        canvas.drawPath(mark.path, Paint()..color = color);
        canvas.restore();
      } else {
        final prefix = brandWatermarkPrefixWidth * watermarkSize;
        final painter = TextPainter(
          text: TextSpan(
            text: watermark,
            style: noteTextStyle(
              storedFamily: 'sans-serif',
              fontSize: watermarkSize,
              color: color,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(0, page.width * .7 - prefix));
        final origin = Offset(
          page.width - painter.width - prefix - watermarkMargin,
          page.height - painter.height - watermarkMargin,
        );
        canvas.save();
        canvas.translate(origin.dx, origin.dy);
        paintWatermarkIcon(
          canvas,
          watermarkSize,
          painter.computeLineMetrics().first.baseline,
          watermarkOpacity,
        );
        painter.paint(canvas, Offset(prefix, 0));
        canvas.restore();
        painter.dispose();
      }
    }
    canvas.restore();
  }

  /// Prepare the same whole-page bounded cache used by ordinary painting.
  /// Background, non-ink objects and unadmitted strokes are left to retained
  /// layers; preparing metadata must not repaint their unchanged content.
  void prepareInkCache() {
    if (inkCache != null) _paintCachedObjects(null);
  }

  NoteObject _appearanceObject(NoteObject object) =>
      paperAppearanceObject(object, page.background, appearance);

  void _paintCachedObjects(Canvas? canvas) {
    final cache = inkCache!;
    final view = inkViewport;
    final visible = view == null
        ? null
        : {
            for (final object in page.objects)
              if (object.type != ObjectType.ink ||
                  _inkMayIntersect(object, view))
                object,
          };
    final signature = (
      page.background.kind,
      appearance.paperColor(page.background),
      appearance.effectiveTheme(page.background),
      appearance.pdfLightness(page.background),
      appearance.adaptInkLightness,
    );
    cache.retainPage(page.id, (visible ?? page.objects).map(_appearanceObject));
    var preparedOverflow = false;
    void drawUncached(Canvas target, NoteObject object) {
      if (visible != null && !visible.contains(object)) return;
      if (!preparedOverflow) {
        cache.releaseBatchedInk(page.id);
        preparedOverflow = true;
      }
      paintObject(target, object);
    }

    try {
      cache.batches.paint(
        canvas,
        page.id,
        page.objects,
        (target, object) => paintObject(target, object, useInkCache: false),
        drawUncached: drawUncached,
        mayPaintInk: visible?.contains,
        appearance: signature,
      );
    } finally {
      cache.releaseBatchedInk(page.id);
    }
  }

  void paintBackground(Canvas canvas) {
    final bg = page.background;
    final paper = appearance.paperColor(bg);
    final bounds = Offset.zero & page.size;
    if (joinedPaper) {
      // Only the clip owns the fractional edge. A second transformed quad
      // ending on that edge can leave a partially covered row on Android.
      canvas.save();
      canvas.clipRect(bounds, doAntiAlias: false);
      canvas.drawColor(Color(paper), BlendMode.srcOver);
      canvas.restore();
    } else {
      canvas.drawRect(bounds, Paint()..color = Color(paper));
    }
    if (!bg.kind.hasSource ||
        page.folds.isEmpty ||
        !page.folds.any((f) => !f.collapsed)) {
      _paintPaperContent(canvas, paper);
      return;
    }
    // The content (especially a Markdown formula) is drawn once in its
    // original coordinates. Reuse the same picture for each exposed strip.
    final recorder = ui.PictureRecorder();
    _paintPaperContent(Canvas(recorder), paper);
    final source = recorder.endRecording();
    try {
      for (final b in page.paperBands) {
        canvas.save();
        canvas.translate(0, b.offset);
        canvas.clipRect(
          Rect.fromLTRB(0, b.sourceTop, page.width, b.sourceBottom),
          doAntiAlias: false,
        );
        canvas.drawPicture(source);
        canvas.restore();
      }
    } finally {
      source.dispose();
    }
  }

  void _paintPaperContent(Canvas canvas, int paper) {
    final bg = page.background;
    if (bg.kind == BackgroundKind.markdown) {
      final frame = media.markdown.cached(page);
      if (frame != null) {
        frame.paint(
          canvas,
          page.sourceSize,
          dark: paperLightness(paper) < .5,
          antialiasPageEdges: !joinedPaper,
        );
      } else if (showMissing) {
        _placeholder(
          canvas,
          Offset.zero & page.sourceSize,
          media.errors.containsKey(media.backgroundKey(page))
              ? '底稿加载失败 · 原始资源仍保留'
              : '正在加载底稿…',
        );
      }
      return;
    }
    if (bg.kind == BackgroundKind.image || bg.kind == BackgroundKind.pdf) {
      final image = media.background(
        page,
        pixels: pdfPixels,
        fallback: allowBackgroundPreview,
        pdfLightness: appearance.pdfLightness(bg),
      );
      if (image != null) {
        drawCropped(canvas, image, bg.crop, Offset.zero & page.sourceSize, 1);
        if (allowBackgroundPreview && bg.kind == BackgroundKind.pdf) {
          media.paintPdfViewport(canvas, page, appearance.pdfLightness(bg));
        }
      } else if (showMissing) {
        _placeholder(
          canvas,
          Offset.zero & page.sourceSize,
          media.errors.containsKey(
                media.backgroundKey(
                  page,
                  pixels: pdfPixels,
                  pdfLightness: appearance.pdfLightness(bg),
                ),
              )
              ? '底稿加载失败 · 原始资源仍保留'
              : '正在加载底稿…',
        );
      }
      return;
    }
    final paint = Paint()
      ..color = Color(paperLightness(paper) < .5 ? 0xffbdc6d4 : 0xffa5a2a0)
          .withValues(alpha: .28)
      ..strokeWidth = .55;
    const spacing = 24.0;
    if (bg.kind == BackgroundKind.ruled || bg.kind == BackgroundKind.grid) {
      for (var y = spacing; y < page.height; y += spacing) {
        canvas.drawLine(Offset(0, y), Offset(page.width, y), paint);
      }
    }
    if (bg.kind == BackgroundKind.grid) {
      for (var x = spacing; x < page.width; x += spacing) {
        canvas.drawLine(Offset(x, 0), Offset(x, page.height), paint);
      }
    }
    if (bg.kind == BackgroundKind.dots) {
      for (var x = spacing; x < page.width; x += spacing) {
        for (var y = spacing; y < page.height; y += spacing) {
          canvas.drawCircle(Offset(x, y), .8, paint);
        }
      }
    }
  }

  void paintObject(
    Canvas canvas,
    NoteObject object, {
    bool useInkCache = true,
    bool clipInkToCanvas = false,
    double inkPixelScale = 1,
  }) {
    // A fully visible first preview can use the existing bounded full-vector
    // cache. Otherwise every partial raster publication re-generates all the
    // still-pending pencil material in its parent retained layer.
    final completeInk =
        clipInkToCanvas &&
        object.type == ObjectType.ink &&
        inkCache != null &&
        _containsRect(canvas.getLocalClipBounds(), inkSelectionBounds(object));
    object = _appearanceObject(object);
    canvas.save();
    applyObjectTransform(canvas, object);
    final rect = Offset.zero & object.size;
    switch (object.type) {
      case ObjectType.ink:
        final shared =
            inkCache != null &&
            _repeatedSamples(page.objects).contains(object.points);
        if (clipInkToCanvas) {
          if (completeInk) {
            inkCache!.paint(
              canvas,
              object,
              pageId: page.id,
              shareGeometry: shared,
            );
          } else if (inkCache?.paintRecorded(
                canvas,
                object,
                pageId: page.id,
                shareGeometry: shared,
              ) !=
              true) {
            // A viewport recording must never be admitted as a complete stroke.
            final localScale =
                inkPixelScale *
                math.min(object.scaleX.abs(), object.scaleY.abs());
            paintInk(
              canvas,
              object,
              viewport: canvas.getLocalClipBounds(),
              viewportPadding: 2 / math.max(1e-8, localScale),
              geometryCache: inkCache,
              pageId: page.id,
              shareGeometry: shared,
            );
          }
        } else if ((useInkCache || shared) && inkCache != null) {
          inkCache!.paint(
            canvas,
            object,
            pageId: page.id,
            shareGeometry: shared,
          );
        } else {
          paintInk(canvas, object);
        }
      case ObjectType.image:
        final image = object.assetId == null
            ? null
            : media.image(object.assetId!);
        if (image != null) {
          drawCropped(canvas, image, object.crop, rect, object.opacity);
        } else if (showMissing) {
          _placeholder(canvas, rect, '图片');
        }
        final borderWidth = object.imageBorderWidth;
        if (borderWidth > 0) {
          final color = Color(object.color);
          canvas.drawRect(
            rect.deflate(borderWidth / 2),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = borderWidth
              ..color = color.withValues(alpha: color.a * object.opacity),
          );
        }
      case ObjectType.text:
        final painter = layoutNoteText(
          object,
          color: Color(object.color).withValues(alpha: object.opacity),
        );
        canvas.save();
        canvas.clipRect(rect);
        painter.paint(canvas, Offset.zero);
        painter.dispose();
        canvas.restore();
      case ObjectType.shape:
        final path = shapePath(object);
        if (object.fillColor != null &&
            object.shape != ShapeKind.line &&
            object.shape != ShapeKind.arrow) {
          canvas.drawPath(
            path,
            Paint()
              ..color = Color(object.fillColor!)
                  .withValues(alpha: object.opacity),
          );
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = Color(object.color).withValues(alpha: object.opacity)
            ..strokeWidth = object.strokeWidth
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
    }
    canvas.restore();
  }

  static bool _containsRect(Rect outer, Rect inner) =>
      outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom;

  /// Full-page thumbnail drawing with the same appearance and object transform.
  /// The caller retains exclusive canvas ownership while ink work yields.
  Future<void> paintObjectCooperatively(
    Canvas canvas,
    NoteObject object, {
    required void Function() checkShouldContinue,
  }) async {
    checkShouldContinue();
    if (object.type != ObjectType.ink) {
      paintObject(canvas, object);
      return;
    }
    object = _appearanceObject(object);
    canvas.save();
    try {
      applyObjectTransform(canvas, object);
      await paintInkCooperatively(
        canvas,
        object,
        checkShouldContinue: checkShouldContinue,
      );
    } finally {
      canvas.restore();
    }
  }

  /// Only the native viewport refinement path uses cooperative material work.
  /// Export, live-pen previews and the complete-vector cache retain their APIs.
  Future<void> prepareInkObject(
    Canvas canvas,
    NoteObject object, {
    required void Function(int microseconds) reportWorkSlice,
  }) async {
    final slice = Stopwatch()..start();
    final completeInk =
        inkCache != null &&
        _containsRect(canvas.getLocalClipBounds(), inkSelectionBounds(object));
    object = _appearanceObject(object);
    canvas.save();
    try {
      applyObjectTransform(canvas, object);
      // Whole visible strokes already recorded for the first frame need no
      // second material build. Partial crops must still omit offscreen grains.
      if (completeInk &&
          inkCache!.paintRecorded(
            canvas,
            object,
            pageId: page.id,
            shareGeometry: _repeatedSamples(page.objects)
                .contains(object.points),
          )) {
        reportWorkSlice(slice.elapsedMicroseconds);
        return;
      }
      await paintInkCooperatively(
        canvas,
        object,
        viewport: canvas.getLocalClipBounds(),
        viewportPadding: 0, // The image request already includes two texels.
        geometryCache: inkCache,
        pageId: page.id,
        shareGeometry:
            inkCache != null &&
            _repeatedSamples(page.objects).contains(object.points),
        onWorkSlice: reportWorkSlice,
      );
    } finally {
      canvas.restore();
    }
  }

  static void drawCropped(
    Canvas canvas,
    ui.Image image,
    Rect crop,
    Rect destination,
    double opacity,
  ) {
    final source = Rect.fromLTWH(
      crop.left * image.width,
      crop.top * image.height,
      crop.width * image.width,
      crop.height * image.height,
    );
    canvas.drawImageRect(
      image,
      source,
      destination,
      Paint()
        ..color = Colors.white.withValues(alpha: opacity)
        ..filterQuality = FilterQuality.medium,
    );
  }

  void _placeholder(Canvas canvas, Rect rect, String label) {
    canvas.drawRect(rect, Paint()..color = const Color(0xffefedeb));
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: noteTextStyle(
          storedFamily: 'sans-serif',
          fontSize: 12,
          color: Color(0xff8c8a89),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: rect.width);
    painter.paint(
      canvas,
      rect.center - Offset(painter.width / 2, painter.height / 2),
    );
    painter.dispose();
  }

  @override
  bool shouldRepaint(NotePainter oldDelegate) =>
      oldDelegate.page != page ||
      oldDelegate.inkViewport != inkViewport ||
      oldDelegate.backgroundEnabled != backgroundEnabled ||
      oldDelegate.joinedPaper != joinedPaper ||
      oldDelegate.watermark != watermark ||
      oldDelegate.pdfPixels != pdfPixels ||
      oldDelegate.allowBackgroundPreview != allowBackgroundPreview ||
      oldDelegate.appearance.theme != appearance.theme ||
      oldDelegate.appearance.adaptInkLightness !=
          appearance.adaptInkLightness ||
      oldDelegate.appearance.adjustPdfBackground !=
          appearance.adjustPdfBackground;
}

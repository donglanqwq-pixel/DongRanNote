import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

import '../core/geometry.dart';
import '../core/continuous_layout.dart';
import '../core/models.dart';
import '../core/paper_appearance.dart';
import '../core/paper_space.dart';
import '../ui/note_painter.dart';
import 'media_service.dart';
import 'pdf_lightness.dart';

/// Share one transform between the drag preview and the actual drop. Leave
/// room for the source line even when dropping on a smaller sheet.
({ui.Offset center, double scale}) excerptLanding(
  ui.Rect region,
  NotePage sheet,
  ui.Offset point, {
  ui.Offset grab = ui.Offset.zero,
  bool arrange = false,
}) {
  final width = math.max(120.0, region.width);
  final height = region.height + 35;
  final margin = math.min(12.0, sheet.size.shortestSide * .04);
  final scale = math.min(
    1.0,
    math.min(
      (sheet.width - 2 * margin) / width,
      (sheet.height - 2 * margin) / height,
    ),
  );
  final requested = point - grab * scale;
  final dx = region.width * scale / 2, dy = region.height * scale / 2;
  final left = (requested.dx - dx).clamp(
    margin,
    math.max(margin, sheet.width - margin - width * scale),
  );
  final limit = math.max(margin, sheet.height - margin - height * scale);
  var top = (requested.dy - dy).clamp(margin, limit);
  if (arrange && !sheet.background.kind.hasSource) {
    final used = unionBounds(sheet.objects);
    final next = used == null ? margin : used.bottom + margin;
    if (next <= limit) top = next;
  }
  return (center: ui.Offset(left + dx, top + dy), scale: scale);
}

/// A detached, page-local excerpt. Original immutable assets remain shared.
class PaperExcerpt {
  PaperExcerpt({required this.region, required List<NoteObject> objects})
    : objects = List.unmodifiable(objects);

  final ui.Rect region;
  final List<NoteObject> objects;

  /// Fresh identities belong to the destination, never the source manuscript.
  List<NoteObject> placed(ui.Offset center, {double scale = 1}) {
    final groups = <String, String>{};
    return [
      for (final object in objects)
        object
            .clone(
              offset:
                  center +
                  (object.center - region.center) * scale -
                  object.center,
              groupId: object.groupId == null
                  ? null
                  : groups.putIfAbsent(object.groupId!, () => newId('excerpt')),
            )
            .copyWith(
              scaleX: object.scaleX * scale,
              scaleY: object.scaleY * scale,
            ),
    ];
  }
}

/// Crop coordinates are always document coordinates, independent of the screen.
ui.Rect paperExcerptRegion(NotePage page, ui.Rect requested) {
  if (!requested.isFinite || requested.isEmpty) {
    throw const FormatException('请选择有效的摘录区域');
  }
  final region = requested.intersect(ui.Offset.zero & page.size);
  if (region.isEmpty || region.width < 1 || region.height < 1) {
    throw const FormatException('摘录区域不在纸张内');
  }
  return region;
}

({int width, int height}) paperExcerptPixels(ui.Rect region, double scale) {
  if (!scale.isFinite || scale <= 0 || !region.isFinite || region.isEmpty) {
    throw const FormatException('摘录尺寸无效');
  }
  final width = (region.width * scale).ceil();
  final height = (region.height * scale).ceil();
  if (width > 8192 || height > 8192 || width * height > 12000000) {
    throw const FormatException('摘录区域过大，请缩小选区');
  }
  return (width: width, height: height);
}

class PaperExcerptService {
  PaperExcerptService(this.media);
  final MediaService media;

  NoteObject _sourceLabel(
    Notebook note,
    NotePage page,
    ui.Rect region,
    String group,
    PageBackground? target,
  ) {
    final pageNumber = note.pages.indexWhere((p) => p.id == page.id) + 1;
    final face = page.faces.isEmpty ? '' : ' · ${page.faceName}';
    final background = target ?? page.background;
    return NoteObject(
      id: newId('excerpt-source'),
      type: ObjectType.text,
      text: '${note.title} · 第 $pageNumber 页$face',
      fontSize: 10,
      position: ui.Offset(region.left, region.bottom + 5),
      width: math.max(120, region.width),
      height: 30,
      color: paperLightness(background.color) < .5 ? 0xffd5dbe4 : 0xff4b5563,
      groupId: group,
      link: NoteLink(noteId: note.id, pageId: page.id, region: region),
    );
  }

  PaperExcerpt selection({
    required Notebook note,
    required NotePage page,
    required List<NoteObject> objects,
    PageBackground? targetBackground,
  }) {
    final bounds = unionBounds(objects);
    if (bounds == null || bounds.isEmpty) throw const FormatException('选区为空');
    final group = newId('excerpt');
    return PaperExcerpt(
      region: bounds,
      objects: [
        for (final object in objects)
          object.copyWith(groupId: group, crossPageId: null, locked: false),
        _sourceLabel(note, page, bounds, group, targetBackground),
      ],
    );
  }

  /// Raster layers contain only the crop; fully enclosed strokes stay editable.
  /// Separate layers preserve ordering when a clipped picture covers a stroke.
  Future<PaperExcerpt> crop({
    required Notebook note,
    required NotePage page,
    required ui.Rect region,
    double scale = 3,
    PageBackground? targetBackground,
    required bool Function() isCurrent,
  }) async {
    final crop = paperExcerptRegion(page, region);
    final pixels = paperExcerptPixels(crop, scale);
    void check() {
      if (!isCurrent()) throw StateError('摘录已取消');
    }

    check();
    return media.withExportCache((cache) async {
      final group = newId('excerpt');
      final result = <NoteObject>[];
      final painter = NotePainter(page: page, media: cache, showMissing: false);
      Future<void> layer(
        List<NoteObject> objects, {
        bool background = false,
      }) async {
        check();
        ui.Picture? picture;
        ui.Image? image;
        final recorder = ui.PictureRecorder();
        try {
          if (background && page.background.kind == BackgroundKind.markdown) {
            await cache.loadMarkdown(page);
          } else if (background &&
              page.background.kind == BackgroundKind.image) {
            await cache.loadBackground(page);
          }
          for (final object in objects) {
            check();
            if (object.type == ObjectType.image && object.assetId != null) {
              await cache.loadImage(object.assetId!);
            }
          }
          check();
          final canvas = ui.Canvas(recorder);
          canvas.scale(pixels.width / crop.width, pixels.height / crop.height);
          canvas.translate(-crop.left, -crop.top);
          canvas.clipRect(crop);
          if (background) {
            if (page.background.kind == BackgroundKind.pdf) {
              await _paintPdfCrop(cache, page, crop, scale, canvas, check);
            } else {
              painter.paintBackground(canvas);
            }
          }

          for (final object in objects) {
            painter.paintObject(canvas, object);
          }
          picture = recorder.endRecording();
          image = await picture.toImage(pixels.width, pixels.height);
          check();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) throw StateError('无法编码摘录');
          check();
          final object = await media.importImage(
            Uint8List.view(data.buffer, data.offsetInBytes, data.lengthInBytes),
            '摘录.png',
          );
          check();
          result.add(
            object.copyWith(
              position: crop.topLeft,
              width: crop.width,
              height: crop.height,
              groupId: group,
            ),
          );
        } finally {
          if (recorder.isRecording) recorder.endRecording().dispose();
          image?.dispose();
          picture?.dispose();
        }
      }

      bool keepsAppearance(NoteObject object) {
        if (targetBackground == null || targetBackground == page.background) {
          return true;
        }
        final original = paperAppearanceObject(object, page.background);
        final placed = paperAppearanceObject(object, targetBackground);
        return original.color == placed.color &&
            original.fillColor == placed.fillColor;
      }

      var pending = <NoteObject>[];
      var needsPaper = true;
      Future<void> flush() async {
        if (!needsPaper && pending.isEmpty) return;
        await layer(pending, background: needsPaper);
        needsPaper = false;
        pending = [];
      }

      for (final object in page.objects) {
        final bounds = object.type == ObjectType.ink
            ? inkPaintBounds(object)
            : objectBounds(object);
        if (!bounds.overlaps(crop)) continue;
        if (object.type == ObjectType.ink &&
            crop.contains(bounds.topLeft) &&
            bounds.right <= crop.right &&
            bounds.bottom <= crop.bottom &&
            keepsAppearance(object)) {
          if (needsPaper || pending.isNotEmpty) await flush();
          result.add(
            object.copyWith(groupId: group, crossPageId: null, locked: false),
          );
        } else {
          pending.add(object);
        }
      }
      await flush();
      check();
      result.add(_sourceLabel(note, page, crop, group, targetBackground));
      return PaperExcerpt(region: crop, objects: result);
    });
  }
}

final _excerptLayouts = Expando<ContinuousPageLayout>();

/// Position a page within the controller's current selection coordinates.
ui.Offset paperExcerptPageOffset(Notebook note, int index, int current) {
  if (note.scratchpadMode) return ui.Offset.zero;
  final layout = _excerptLayouts[note] ??= ContinuousPageLayout.forNotebook(
    note,
  );
  return layout.offsetOf(index) - layout.offsetOf(current);
}

/// A transient drag shadow uses existing display resources, never a screenshot.
void paintPaperExcerptPreview(
  ui.Canvas canvas,
  NotePage page,
  MediaService media,
  ui.Rect region,
  List<NoteObject>? selected,
) {
  canvas.clipRect(region);
  final painter = NotePainter(
    page: page,
    media: media,
    allowBackgroundPreview: true,
    showMissing: false,
  );
  if (selected == null) painter.paintBackground(canvas);
  for (final object in selected ?? page.objects) {
    painter.paintObject(canvas, object);
  }
}

Future<void> _paintPdfCrop(
  MediaService media,
  NotePage page,
  ui.Rect crop,
  double scale,
  ui.Canvas canvas,
  void Function() check,
) async {
  await media.initializePdf();
  check();
  final document = await PdfDocument.openData(
    await media.pdfBytes(page.background),
  );
  try {
    check();
    if (page.background.sourcePage < 0 ||
        page.background.sourcePage >= document.pages.length) {
      throw const FormatException('PDF 页面映射损坏');
    }
    final source = document.pages[page.background.sourcePage];
    final sourceCrop = page.background.crop;
    final fullWidth = page.width * scale / sourceCrop.width;
    final fullHeight = page.sourceHeight * scale / sourceCrop.height;
    final originX = sourceCrop.left * fullWidth;
    final originY = sourceCrop.top * fullHeight;
    canvas.drawRect(
      crop,
      ui.Paint()
        ..color = ui.Color(
          const PaperRenderOptions().paperColor(page.background),
        ),
    );
    for (final band in page.paperBands) {
      final target = crop.intersect(
        ui.Rect.fromLTRB(
          0,
          band.sourceTop + band.offset,
          page.width,
          band.sourceBottom + band.offset,
        ),
      );
      if (target.isEmpty) continue;
      final x = (originX + target.left * scale).floor();
      final y = (originY + (target.top - band.offset) * scale).floor();
      final width = (originX + target.right * scale).ceil() - x;
      final height =
          (originY + (target.bottom - band.offset) * scale).ceil() - y;
      check();
      var image = await source.renderForDisplay(
        fullWidth: fullWidth,
        fullHeight: fullHeight,
        x: x,
        y: y,
        width: width,
        height: height,
      );
      if (image == null) throw StateError('无法绘制 PDF 摘录');
      try {
        final toned = await applyPdfLightness(
          image,
          const PaperRenderOptions().pdfLightness(page.background),
        );
        if (!identical(toned, image)) {
          image.dispose();
          image = toned;
        }
        check();
        canvas.save();
        canvas.clipRect(target);
        canvas.drawImageRect(
          image,
          ui.Offset.zero &
              ui.Size(image.width.toDouble(), image.height.toDouble()),
          ui.Rect.fromLTWH(
            (x - originX) / scale,
            (y - originY) / scale + band.offset,
            width / scale,
            height / scale,
          ),
          ui.Paint()..filterQuality = ui.FilterQuality.high,
        );
        canvas.restore();
      } finally {
        image?.dispose();
      }
    }
  } finally {
    await document.dispose();
  }
}

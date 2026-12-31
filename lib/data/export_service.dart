import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pdf;
import 'package:vector_math/vector_math_64.dart' as vm;

import '../core/ink.dart';
import '../core/geometry.dart' show polygonCorners;
import '../core/brand_watermark.dart';
import '../core/brand_watermark_icon.dart';
import '../core/models.dart';
import '../core/paper_appearance.dart';
import '../core/paper_space.dart';
import '../core/text_fonts.dart';
import '../ui/note_painter.dart';
import 'media_service.dart';
import 'pdf_ink_form.dart';

enum ExportFormat { pdf, png, jpg }

enum ExportFoldMode { original, expanded, collapsed }

/// The thumbnail is no longer needed; no partial raster is published.
class ThumbnailRenderCancelled implements Exception {
  const ThumbnailRenderCancelled();
}

class ExportOptions {
  const ExportOptions({
    this.format = ExportFormat.pdf,
    this.pageIndices = const [],
    this.scale = 2,
    this.quality = 90,
    this.includeBackground = true,
    this.includeInk = true,
    this.watermark = false,
    this.watermarkText = '冬冉Note',
    this.watermarkSize = 12,
    this.watermarkMargin = 18,
    this.watermarkOpacity = .35,
    this.paperTheme = PaperTheme.original,
    this.adaptInkLightness = true,
    this.adjustPdfBackground = false,
    this.foldMode = ExportFoldMode.original,
  });
  final ExportFormat format;

  /// Empty means the whole notebook. Indices are zero-based and order is kept.
  final List<int> pageIndices;
  final double scale;
  final int quality;
  final bool includeBackground, includeInk, watermark;
  final String watermarkText;
  final double watermarkSize, watermarkMargin, watermarkOpacity;
  final PaperTheme paperTheme;
  final bool adaptInkLightness, adjustPdfBackground;
  final ExportFoldMode foldMode;
  static final _foldProjections = Expando<Map<ExportFoldMode, NotePage>>(
    'export-fold-projections',
  );

  /// A detached display projection; the notebook and its source remain intact.
  NotePage pageForOutput(NotePage page) {
    if (foldMode == ExportFoldMode.original ||
        page.folds.every(
          (fold) => fold.collapsed == (foldMode == ExportFoldMode.collapsed),
        )) {
      return page;
    }
    final cached = _foldProjections[page] ??= {};
    return cached.putIfAbsent(
      foldMode,
      () => page.withFoldsExpanded(foldMode == ExportFoldMode.expanded),
    );
  }

  List<NoteObject> objectsOn(NotePage page) => includeInk
      ? page.objects
      : page.objects.where((object) => object.type != ObjectType.ink).toList();

  List<({int number, NotePage page})> pagesOf(Notebook notebook) {
    final pages = notebook.pages;
    final indices = pageIndices.isEmpty
        ? Iterable<int>.generate(pages.length)
        : pageIndices;
    if (pageIndices.isNotEmpty &&
        (indices.any((i) => i < 0 || i >= pages.length) ||
            indices.toSet().length != indices.length)) {
      throw const FormatException('导出页码不存在或有重复');
    }
    return [
      for (final index in indices)
        if (!pages[index].isBlank)
          (number: index + 1, page: pageForOutput(pages[index])),
    ];
  }

  PaperRenderOptions get appearance => PaperRenderOptions(
    theme: paperTheme,
    adaptInkLightness: adaptInkLightness,
    adjustPdfBackground: adjustPdfBackground,
  );
}

class ExportResult {
  const ExportResult({
    required this.bytes,
    required this.extension,
    required this.mimeType,
    required this.pageCount,
    this.warnings = const [],
    this.preservedSourcePdfVectors = false,
  });
  final Uint8List bytes;
  final String extension, mimeType;
  final int pageCount;
  final List<String> warnings;
  final bool preservedSourcePdfVectors;
}

/// Parses user-visible one-based pages such as `1-3, 5, 7–9`.
/// Explicit ordering is preserved and duplicated pages are included only once.
List<int> parsePageRange(String text, int pageCount) {
  if (pageCount < 1) throw const FormatException('笔记没有可导出的页面');
  if (text.trim().isEmpty || text.trim() == '全部') {
    return List.generate(pageCount, (i) => i);
  }
  final result = <int>[];
  final seen = <int>{};
  for (final raw in text.replaceAll('，', ',').split(',')) {
    final part = raw.trim().replaceAll('–', '-').replaceAll('—', '-');
    final match = RegExp(r'^(\d+)(?:\s*-\s*(\d+))?$').firstMatch(part);
    if (match == null) throw FormatException('页码范围无效：$raw');
    final start = int.parse(match.group(1)!);
    final end = match.group(2) == null ? start : int.parse(match.group(2)!);
    if (start < 1 || end < start || end > pageCount) {
      throw FormatException('页码必须在 1–$pageCount 之间，且起始页不能大于结束页');
    }
    for (var page = start; page <= end; page++) {
      if (seen.add(page - 1)) result.add(page - 1);
    }
  }
  return result;
}

class ExportService {
  ExportService(this.media);
  final MediaService media;
  int _pdfRasterBytes = 0;
  static const _files = MethodChannel('lightweight_notes/files');
  static Future<ByteData>? _fontData;

  Future<ByteData> _loadFont() =>
      _fontData ??= rootBundle.load(noteFontAssets[noteSansFont]!);

  Future<ExportResult> export(
    Notebook notebook,
    ExportOptions options, {
    void Function(double fraction)? onProgress,
  }) async {
    return media.withExportCache(
      (cache) =>
          ExportService(cache)
              ._exportInternal(notebook, options, onProgress: onProgress),
    );
  }

  Future<ExportResult> _exportInternal(
    Notebook notebook,
    ExportOptions options, {
    void Function(double fraction)? onProgress,
  }) async {
    if (!options.scale.isFinite ||
        options.scale < .25 ||
        options.scale > 8 ||
        options.quality < 1 ||
        options.quality > 100 ||
        !options.watermarkSize.isFinite ||
        options.watermarkSize <= 0 ||
        options.watermarkSize > 1000 ||
        !options.watermarkMargin.isFinite ||
        options.watermarkMargin < 0 ||
        !options.watermarkOpacity.isFinite ||
        options.watermarkOpacity < 0 ||
        options.watermarkOpacity > 1) {
      throw const FormatException('导出分辨率、质量或水印参数无效');
    }
    final pages = options.pagesOf(notebook);
    if (pages.isEmpty) {
      throw const FormatException('所选页面均为空白，请先添加内容再导出');
    }
    if (kIsWeb &&
        (options.watermark ||
            pages.any(
              (p) => p.page.objects.any((o) => o.type == ObjectType.text),
            ))) {
      await loadWebNoteFonts();
    }
    if (options.format == ExportFormat.pdf) {
      return _exportPdf(pages.map((p) => p.page).toList(), options, onProgress);
    }
    final archive = Archive();
    final extension = options.format.name;
    var encodedTotal = 0;
    for (final (index, entry) in pages.indexed) {
      final bytes = await renderImage(entry.page, options);
      encodedTotal += bytes.length;
      if (encodedTotal > 128 * 1024 * 1024) {
        throw const FormatException('图像序列超过 128 MiB 限制，请按页码分批导出');
      }
      onProgress?.call((index + 1) / pages.length);
      if (pages.length == 1) {
        return ExportResult(
          bytes: bytes,
          extension: extension,
          mimeType: extension == 'png' ? 'image/png' : 'image/jpeg',
          pageCount: 1,
        );
      }
      final filename =
          'page_${entry.number.toString().padLeft(4, '0')}.$extension';
      archive.addFile(ArchiveFile.noCompress(filename, bytes.length, bytes));
      await Future<void>.delayed(Duration.zero);
    }
    return ExportResult(
      bytes: Uint8List.fromList(ZipEncoder().encode(archive)),
      extension: 'zip',
      mimeType: 'application/zip',
      pageCount: pages.length,
    );
  }

  int _pdfPixels(NotePage page, double scale) =>
      (page.size.longestSide * scale).ceil().clamp(320, 4096);

  Future<Uint8List> renderImage(
    NotePage page,
    ExportOptions options, {
    bool Function()? shouldContinue,
    int? maxEdge,
  }) async {
    page = options.pageForOutput(page);
    void checkShouldContinue() {
      if (shouldContinue != null && !shouldContinue()) {
        throw const ThumbnailRenderCancelled();
      }
    }

    checkShouldContinue();
    final workSlice = Stopwatch()..start();
    Future<void> checkpoint() async {
      checkShouldContinue();
      if (shouldContinue != null && workSlice.elapsedMicroseconds >= 2000) {
        await Future<void>.delayed(Duration.zero);
        checkShouldContinue();
        workSlice.reset();
      }
    }

    final scale = maxEdge == null
        ? options.scale
        : math.min(options.scale, maxEdge / page.size.longestSide);
    final width = (page.width * scale).ceil();
    final height = (page.height * scale).ceil();
    if (width < 1 ||
        height < 1 ||
        width > 8192 ||
        height > 8192 ||
        width * height > 24000000) {
      throw const FormatException('导出图像超过 8192 像素边长或 2400 万像素限制，请降低倍率');
    }
    final pixels = _pdfPixels(page, scale);
    if (maxEdge != null) media.pinPage(page, pixels: pixels);
    var recorder = ui.PictureRecorder();
    var canvas = Canvas(recorder);
    ui.Image? flattened;
    ui.Image? output;
    ui.Picture? finalPicture;
    var recordedImageBytes = 0, recordedImages = 0;
    void documentCoordinates() {
      canvas.save();
      canvas.scale(width / page.width, height / page.height);
      canvas.clipRect(Offset.zero & page.size);
    }

    Future<void> flattenBatch() async {
      canvas.restore();
      final picture = recorder.endRecording();
      ui.Image next;
      try {
        next = await picture.toImage(width, height);
      } finally {
        picture.dispose();
      }
      flattened?.dispose();
      flattened = next;
      checkShouldContinue();
      recorder = ui.PictureRecorder();
      canvas = Canvas(recorder)..drawImage(next, Offset.zero, Paint());
      documentCoordinates();
      recordedImageBytes = 0;
      recordedImages = 0;
    }

    try {
      if (shouldContinue != null) await checkpoint();
      if (options.format == ExportFormat.jpg) {
        canvas.drawRect(
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          Paint()..color = Colors.white,
        );
      }
      final painter = NotePainter(
        page: page,
        media: media,
        pdfPixels: pixels,
        showMissing: false,
        appearance: options.appearance,
      );
      documentCoordinates();
      if (options.includeBackground) {
        if (page.background.kind == BackgroundKind.markdown) {
          await media.loadMarkdown(page);
          if (shouldContinue != null) await checkpoint();
        } else if (page.background.assetId != null) {
          final image = await media.loadBackground(
            page,
            pixels: pixels,
            pdfLightness: options.appearance.pdfLightness(page.background),
          );
          recordedImageBytes += image.width * image.height * 4;
          recordedImages++;
          if (shouldContinue != null) await checkpoint();
        }
        painter.paintBackground(canvas);
      }
      final objects = options.objectsOn(page);
      for (var index = 0; index < objects.length; index++) {
        if (shouldContinue != null) await checkpoint();
        final object = objects[index];
        if (object.type == ObjectType.image) {
          if (object.assetId == null) throw const FormatException('图片缺少原始资源');
          final image = await media.loadImage(object.assetId!);
          recordedImageBytes += image.width * image.height * 4;
          recordedImages++;
          if (shouldContinue != null) await checkpoint();
        }
        if (shouldContinue == null) {
          painter.paintObject(canvas, object);
        } else {
          await painter.paintObjectCooperatively(
            canvas,
            object,
            checkShouldContinue: checkShouldContinue,
          );
        }
        // A recorded picture retains every source image, independently of the
        // LRU. Flatten batches so a long page does not retain all decoded originals.
        if (index < objects.length - 1 &&
            (recordedImages >= 4 || recordedImageBytes >= 24 * 1024 * 1024)) {
          await flattenBatch();
        }
      }
      if (shouldContinue != null) await checkpoint();
      canvas.restore();
      NotePainter(
        page: page.copyWith(objects: []),
        media: media,
        backgroundEnabled: false,
        showMissing: false,
        watermark: options.watermark ? options.watermarkText : null,
        watermarkOpacity: options.watermarkOpacity,
        watermarkSize: options.watermarkSize,
        watermarkMargin: options.watermarkMargin,
      ).paint(canvas, Size(width.toDouble(), height.toDouble()));
      finalPicture = recorder.endRecording();
      output = await finalPicture.toImage(width, height);
      checkShouldContinue();
      if (options.format != ExportFormat.jpg) {
        final bytes = await output.toByteData(format: ui.ImageByteFormat.png);
        checkShouldContinue();
        if (bytes == null) throw StateError('PNG 编码失败');
        return bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      }
      final raw = await output.toByteData(format: ui.ImageByteFormat.rawRgba);
      checkShouldContinue();
      if (raw == null) throw StateError('图像读取失败');
      final encoded = await compute(
        _encodeJpeg,
        _JpegTask(
          width,
          height,
          raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
          options.quality,
        ),
        debugLabel: 'notes.export.jpeg',
      );
      checkShouldContinue();
      return encoded;
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
      finalPicture?.dispose();
      flattened?.dispose();
      output?.dispose();
    }
  }

  Future<ExportResult> _exportPdf(
    List<NotePage> pages,
    ExportOptions options,
    void Function(double)? onProgress,
  ) async {
    final warnings = <String>{};
    final sourcePages = options.includeBackground
        ? pages.where((p) => p.background.kind == BackgroundKind.pdf).toList()
        : <NotePage>[];
    final tryNative =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        sourcePages.every(
          (page) =>
              page.folds.isEmpty &&
              options.appearance.pdfLightness(page.background) ==
                  PdfLightness.original,
        ) &&
        sourcePages.isNotEmpty;
    if (tryNative) {
      final overlay = await _buildVectorPdf(
        pages,
        options,
        omitPdfBackground: true,
        onProgress: onProgress,
        warnings: warnings,
      );
      try {
        final definitions = <Map<String, Object?>>[];
        final sources = <String, Uint8List>{};
        for (final page in pages) {
          final bg = page.background;
          final id = bg.kind == BackgroundKind.pdf && bg.assetId != null
              ? '${bg.assetId}:${bg.pdfNotesHidden}'
              : null;
          if (id != null && !sources.containsKey(id)) {
            sources[id] = await media.pdfBytes(bg);
          }
          definitions.add({
            'width': page.width,
            'height': page.height,
            'backgroundColor': options.appearance.paperColor(page.background),
            'sourceId': id,
            'sourcePage': page.background.sourcePage,
            'crop': rectToJson(page.background.crop),
          });
        }
        final composed = await _files.invokeMethod<Uint8List>('composePdf', {
          'overlay': overlay,
          'pages': definitions,
          'sources': sources,
        });
        if (composed == null || composed.isEmpty) {
          throw StateError('原生 PDF 合成没有返回数据');
        }
        return ExportResult(
          bytes: composed,
          extension: 'pdf',
          mimeType: 'application/pdf',
          pageCount: pages.length,
          preservedSourcePdfVectors: true,
          warnings: warnings.toList(),
        );
      } on Object {
        // Keep source documents untouched. Rebuild a complete PDF rather than
        // returning an overlay with missing pages when native composition fails.
      }
    }
    final bytes = await _buildVectorPdf(
      pages,
      options,
      onProgress: onProgress,
      warnings: warnings,
    );
    if (sourcePages.isNotEmpty) {
      warnings.add(
        '此平台将 PDF 底稿按所选分辨率渲染；新增笔迹、图形与支持内嵌字体的文字保持矢量。原始 PDF 完整保存在原生笔记中。',
      );
    }
    return ExportResult(
      bytes: bytes,
      extension: 'pdf',
      mimeType: 'application/pdf',
      pageCount: pages.length,
      warnings: warnings.toList(),
    );
  }

  Future<Uint8List> _buildVectorPdf(
    List<NotePage> pages,
    ExportOptions options, {
    bool omitPdfBackground = false,
    void Function(double)? onProgress,
    required Set<String> warnings,
  }) async {
    _pdfRasterBytes = 0;
    final document = pdf.PdfDocument();
    final images = <String, pdf.PdfImage>{};
    final inkForms = PdfInkForms(document);
    pdf.PdfFont? embeddedFont;
    Future<pdf.PdfFont> textFont() async => embeddedFont ??= kIsWeb
        ? pdf.PdfTtfFont(document, await _loadFont())
        : pdf.PdfFont.helvetica(document);
    for (var index = 0; index < pages.length; index++) {
      final page = pages[index];
      final pixels = _pdfPixels(page, options.scale);
      final outputPage = pdf.PdfPage(
        document,
        pageFormat: pdf.PdfPageFormat(page.width, page.height, marginAll: 0),
      );
      final canvas = outputPage.getGraphics();
      canvas.setTransform(
        vm.Matrix4.identity()
          ..translateByDouble(0, page.height, 0, 1)
          ..scaleByDouble(1, -1, 1, 1),
      );
      canvas.drawRect(0, 0, page.width, page.height);
      canvas.clipPath();
      if (options.includeBackground &&
          !(omitPdfBackground && page.background.kind == BackgroundKind.pdf)) {
        await _background(
          canvas,
          document,
          page,
          pixels,
          images,
          options.appearance,
        );
      }
      for (final sourceObject in options.objectsOn(page)) {
        final object = paperAppearanceObject(
          sourceObject,
          page.background,
          options.appearance,
        );
        canvas.saveContext();
        canvas.setTransform(
          vm.Matrix4.identity()
            ..translateByDouble(object.center.dx, object.center.dy, 0, 1)
            ..rotateZ(object.rotation)
            ..scaleByDouble(object.scaleX, object.scaleY, 1, 1)
            ..translateByDouble(-object.width / 2, -object.height / 2, 0, 1),
        );
        canvas.setGraphicState(pdf.PdfGraphicState(opacity: object.opacity));
        switch (object.type) {
          case ObjectType.ink:
            _ink(canvas, document, object, inkForms, outputPage);
          case ObjectType.shape:
            _shape(canvas, object);
          case ObjectType.image:
            if (object.assetId == null) throw const FormatException('导出图片资源缺失');
            await _image(
              canvas,
              document,
              () => media.loadImage(object.assetId!),
              object.crop,
              object.width,
              object.height,
              cache: images,
              cacheKey: media.imageKey(object.assetId!),
            );
            final borderWidth = object.imageBorderWidth;
            if (borderWidth > 0) {
              canvas.setGraphicState(
                pdf.PdfGraphicState(
                  opacity: object.opacity * ((object.color >> 24) & 255) / 255,
                ),
              );
              canvas.setStrokeColor(_color(object.color));
              canvas.setLineWidth(borderWidth);
              canvas.drawRect(
                borderWidth / 2,
                borderWidth / 2,
                object.width - borderWidth,
                object.height - borderWidth,
              );
              canvas.strokePath();
            }
          case ObjectType.text:
            final font = embeddedFont ?? await textFont();
            final supported =
                {'sans-serif', 'NotoSansSC'}.contains(object.fontFamily) &&
                object.text.runes
                    .where((r) => r != 10 && r != 13)
                    .every(
                      (r) => kIsWeb
                          ? font.isRuneSupported(r)
                          : r >= 32 && r <= 126,
                    );
            if (supported) {
              _text(canvas, font, object);
            } else {
              warnings.add('未内嵌的字体或特殊字形仅将对应文本框渲染为图像以保持外观；原生笔记仍保留可编辑文字和字体。');
              await _rasterText(
                canvas,
                document,
                object,
                options.scale *
                    math.max(object.scaleX.abs(), object.scaleY.abs()),
              );
            }
        }
        canvas.restoreContext();
      }
      if (options.watermark && options.watermarkText.isNotEmpty) {
        if (options.watermarkText == defaultBrandWatermark) {
          final mark = BrandWatermark(options.watermarkSize, page.width * .7);
          canvas.saveContext();
          canvas.setTransform(
            vm.Matrix4.identity()..translateByDouble(
              page.width - mark.size.width - options.watermarkMargin,
              page.height - mark.size.height - options.watermarkMargin,
              0,
              1,
            ),
          );
          paintPdfWatermarkIcon(
            canvas,
            document,
            outputPage,
            options.watermarkSize,
            1.16 * options.watermarkSize,
            options.watermarkOpacity,
          );
          canvas.setFillColor(_color(0xff53616c));
          canvas.setGraphicState(
            pdf.PdfGraphicState(opacity: options.watermarkOpacity),
          );
          mark.visit(
            options.watermarkSize,
            canvas.moveTo,
            canvas.lineTo,
            canvas.curveTo,
            canvas.closePath,
          );
          canvas.fillPath();
          canvas.restoreContext();
        } else {
          final font = embeddedFont ?? await textFont();
          final text = options.watermarkText;
          final prefix = brandWatermarkPrefixWidth * options.watermarkSize;
          final painter = TextPainter(
            text: TextSpan(
              text: text,
              style: noteTextStyle(
                storedFamily: 'sans-serif',
                fontSize: options.watermarkSize,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: math.max(0, page.width * .7 - prefix));
          canvas.saveContext();
          canvas.setTransform(
            vm.Matrix4.identity()..translateByDouble(
              page.width - painter.width - prefix - options.watermarkMargin,
              page.height - painter.height - options.watermarkMargin,
              0,
              1,
            ),
          );
          canvas.setFillColor(_color(0xff53616c));
          canvas.setGraphicState(
            pdf.PdfGraphicState(opacity: options.watermarkOpacity),
          );
          paintPdfWatermarkIcon(
            canvas,
            document,
            outputPage,
            options.watermarkSize,
            painter.computeLineMetrics().first.baseline,
            options.watermarkOpacity,
          );
          canvas.setTransform(
            vm.Matrix4.identity()..translateByDouble(prefix, 0, 0, 1),
          );
          final mark = NoteObject(
            id: 'export_watermark',
            type: ObjectType.text,
            text: text,
            fontFamily: 'sans-serif',
            fontSize: options.watermarkSize,
            width: painter.width + .01,
            height: painter.height + .01,
            color: 0xff53616c,
            opacity: options.watermarkOpacity,
          );
          if (text.runes.every(
            (r) => kIsWeb ? font.isRuneSupported(r) : r >= 32 && r <= 126,
          )) {
            _text(canvas, font, mark, lineHeight: null);
          } else {
            warnings.add('水印含未内嵌字形，水印按图像绘制以保持外观。');
            await _rasterText(
              canvas,
              document,
              mark,
              options.scale,
              lineHeight: null,
            );
          }
          canvas.restoreContext();
          painter.dispose();
        }
      }
      onProgress?.call((index + 1) / pages.length);
      await Future<void>.delayed(Duration.zero);
    }
    return document.save(enableEventLoopBalancing: true);
  }

  pdf.PdfColor _color(int argb) => pdf.PdfColor.fromInt(argb);

  Future<void> _background(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    NotePage page,
    int pixels,
    Map<String, pdf.PdfImage> images,
    PaperRenderOptions appearance,
  ) async {
    canvas.saveContext();
    final paper = appearance.paperColor(page.background);
    canvas.setFillColor(_color(paper));
    canvas.setGraphicState(
      pdf.PdfGraphicState(opacity: ((paper >> 24) & 255) / 255),
    );
    canvas.drawRect(0, 0, page.width, page.height);
    canvas.fillPath();
    canvas.setGraphicState(const pdf.PdfGraphicState(opacity: 1));
    final kind = page.background.kind;
    if (kind == BackgroundKind.markdown) {
      final frame = await media.loadMarkdown(page);
      final recorder = ui.PictureRecorder();
      final scale = pixels / page.size.longestSide;
      final raster = ui.Canvas(recorder)..scale(scale);
      if (page.folds.isEmpty) {
        frame.paint(raster, page.size, dark: paperLightness(paper) < .5);
      } else {
        NotePainter(
          page: page,
          media: media,
          pdfPixels: pixels,
          showMissing: false,
          appearance: appearance,
        ).paintBackground(raster);
      }
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(
          (page.width * scale).ceil(),
          (page.height * scale).ceil(),
        );
        try {
          await _image(
            canvas,
            document,
            () async => image,
            page.folds.isEmpty
                ? page.background.crop
                : const Rect.fromLTWH(0, 0, 1, 1),
            page.width,
            page.height,
          );
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
      canvas.restoreContext();
      return;
    }
    if (kind == BackgroundKind.pdf || kind == BackgroundKind.image) {
      final tone = appearance.pdfLightness(page.background);
      for (final band in page.paperBands) {
        canvas.saveContext();
        canvas.drawRect(
          0,
          band.sourceTop + band.offset,
          page.width,
          band.sourceBottom - band.sourceTop,
        );
        canvas.clipPath();
        canvas.setTransform(vm.Matrix4.translationValues(0, band.offset, 0));
        await _image(
          canvas,
          document,
          () => media.loadBackground(page, pixels: pixels, pdfLightness: tone),
          page.background.crop,
          page.width,
          page.sourceHeight,
          cache: images,
          cacheKey: media.backgroundKey(
            page,
            pixels: pixels,
            pdfLightness: tone,
          ),
        );
        canvas.restoreContext();
      }
      canvas.restoreContext();
      return;
    }
    final gridColor = paperLightness(paper) < .5 ? 0xffbdc6d4 : 0xffa5a2a0;
    canvas.setStrokeColor(_color(gridColor));
    canvas.setFillColor(_color(gridColor));
    canvas.setGraphicState(const pdf.PdfGraphicState(opacity: .28));
    canvas.setLineWidth(.55);
    const spacing = 24.0;
    if (kind == BackgroundKind.ruled || kind == BackgroundKind.grid) {
      for (var y = spacing; y < page.height; y += spacing) {
        canvas.drawLine(0, y, page.width, y);
      }
    }
    if (kind == BackgroundKind.grid) {
      for (var x = spacing; x < page.width; x += spacing) {
        canvas.drawLine(x, 0, x, page.height);
      }
    }
    canvas.strokePath();
    if (kind == BackgroundKind.dots) {
      for (var x = spacing; x < page.width; x += spacing) {
        for (var y = spacing; y < page.height; y += spacing) {
          canvas.drawEllipse(x, y, .8, .8);
        }
      }
      canvas.fillPath();
    }
    canvas.restoreContext();
  }

  Future<void> _image(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    Future<ui.Image> Function() loadImage,
    Rect crop,
    double width,
    double height, {
    Map<String, pdf.PdfImage>? cache,
    String? cacheKey,
  }) async {
    final key = cacheKey;
    var embedded = key == null ? null : cache?[key];
    if (embedded == null) {
      // The PDF owns its embedded pixels independently of the display LRU.
      // Do not read/decode an evicted original just to reuse that same stream.
      final image = await loadImage();
      final byteCost = image.width * image.height * 4;
      if (_pdfRasterBytes + byteCost > 96 * 1024 * 1024) {
        throw const FormatException('PDF 原图展开预算超过 96 MiB，请按页码分批导出或调整原图尺寸');
      }
      final raw = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (raw == null) throw StateError('图片资源读取失败');
      embedded = pdf.PdfImage(
        document,
        image: raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
        width: image.width,
        height: image.height,
      );
      _pdfRasterBytes += byteCost;
      if (cache != null && key != null) cache[key] = embedded;
    }
    canvas.saveContext();
    canvas.drawRect(0, 0, width, height);
    canvas.clipPath();
    final fullWidth = width / crop.width, fullHeight = height / crop.height;
    canvas.drawImage(
      embedded,
      -crop.left * fullWidth,
      -crop.top * fullHeight + fullHeight,
      fullWidth,
      -fullHeight,
    );
    canvas.restoreContext();
  }

  Future<void> _rasterText(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    NoteObject object,
    double scale, {
    double? lineHeight = 1.4,
  }) async {
    final targetScale = math.min(
      math.max(2.0, scale),
      math.min(4096 / object.width, 4096 / object.height),
    );
    final width = math.max(1, (object.width * targetScale).ceil());
    final height = math.max(1, (object.height * targetScale).ceil());
    if (width * height > 16000000) throw const FormatException('文本框导出尺寸过大');
    final recorder = ui.PictureRecorder();
    final rasterCanvas = Canvas(recorder)..scale(targetScale);
    rasterCanvas.clipRect(Offset.zero & object.size);
    final painter = TextPainter(
      text: TextSpan(
        text: object.text,
        style: noteTextStyle(
          storedFamily: object.fontFamily,
          fontSize: object.fontSize,
          height: lineHeight,
          fontWeight: object.bold ? FontWeight.bold : FontWeight.normal,
          color: Color(object.color).withValues(alpha: 1),
        ),
      ),
      textAlign: switch (object.textAlign) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        _ => TextAlign.left,
      },
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: object.width);
    painter.paint(rasterCanvas, Offset.zero);
    painter.dispose();
    final picture = recorder.endRecording();
    ui.Image? image;
    try {
      image = await picture.toImage(width, height);
      await _image(
        canvas,
        document,
        () async => image!,
        const Rect.fromLTWH(0, 0, 1, 1),
        object.width,
        object.height,
      );
    } finally {
      image?.dispose();
      picture.dispose();
    }
  }

  void _ink(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    NoteObject object,
    PdfInkForms forms,
    pdf.PdfPage outputPage,
  ) {
    final opacity =
        (object.opacity *
                (object.brush == BrushKind.highlighter
                    ? .38
                    : object.brush == BrushKind.pencil
                    ? .76
                    : 1))
            .clamp(0.0, 1.0);
    final shaded = usesInkTones(object.brushPreset);
    final levels = inkToneLevelsFor(object.brushPreset);
    final samples = inkDisplaySamples(object);
    if (usesPaperTooth(object.brushPreset) ||
        usesBrushWash(object.brushPreset)) {
      _maskedMaterial(canvas, document, object, samples);
      return;
    }
    if (samples.isEmpty) return;
    final encoding = PdfInkEncoding(object.scaleX, object.scaleY);
    final bounds = samples
        .map((s) => Rect.fromCircle(center: s.point.offset, radius: s.width))
        .reduce((a, b) => a.expandToInclude(b))
        .inflate(1);
    for (var level = 0; level < (shaded ? levels.length : 1); level++) {
      forms.drawLayer(
        canvas,
        page: outputPage,
        left: bounds.left,
        top: bounds.top,
        width: bounds.width,
        height: bounds.height,
        opacity: shaded ? inkPdfToneAlpha(opacity, level, levels) : opacity,
        color: _color(object.color),
        paint: (layer) {
          for (var i = 0; i < samples.length; i++) {
            final rawPrevious = i == 0 ? null : samples[i - 1];
            final edge = !shaded || level == 0
                ? (samples[i], rawPrevious)
                : clipInkToneEdge(
                    samples[i],
                    rawPrevious,
                    levels[level],
                    object.brushPreset,
                  );
            if (edge == null) continue;
            final sample = edge.$1, prior = edge.$2;
            if (usesRectangularInkNib(object.brushPreset)) {
              _rectangularInkEdge(layer, sample, prior, object.brushPreset);
              layer.fillPath();
              continue;
            }
            final point = sample.point;
            final previous = prior?.point;
            final width = sample.width;
            final minor =
                width / 2 * inkNibMinorRatio(point, object.brushPreset);
            final angle = inkNibAngle(point, object.brushPreset);
            forms.drawNib(
              layer,
              point.x,
              point.y,
              width / 2,
              minor,
              math.cos(angle),
              math.sin(angle),
              encoding: encoding,
            );
            if (previous == null) continue;
            final delta = point.offset - previous.offset;
            if (delta.distance < .00001) continue;
            final previousWidth = prior!.width;
            final normal = Offset(-delta.dy, delta.dx) / delta.distance;
            final priorNib = inkNibSupport(
              previous,
              previousWidth,
              normal,
              object.brushPreset,
            );
            final currentNib = inkNibSupport(
              point,
              width,
              normal,
              object.brushPreset,
            );
            layer.moveTo(
              encoding.coordinate(previous.x - priorNib.dx),
              encoding.coordinate(previous.y - priorNib.dy),
            );
            layer.lineTo(
              encoding.coordinate(point.x - currentNib.dx),
              encoding.coordinate(point.y - currentNib.dy),
            );
            layer.lineTo(
              encoding.coordinate(point.x + currentNib.dx),
              encoding.coordinate(point.y + currentNib.dy),
            );
            layer.lineTo(
              encoding.coordinate(previous.x + priorNib.dx),
              encoding.coordinate(previous.y + priorNib.dy),
            );
            layer.closePath();
            layer.fillPath();
          }
        },
      );
    }
    if (object.brush == BrushKind.pencil && object.strokeWidth > 1.5) {
      canvas.setFillColor(_color(object.color));
      canvas.setGraphicState(pdf.PdfGraphicState(opacity: opacity * .2));
      for (final dot in inkGrainDots(object)) {
        canvas.drawEllipse(dot.$1.dx, dot.$1.dy, dot.$2, dot.$2);
      }
      canvas.fillPath();
    }
  }

  // Paint absolute coverage into a vector luminosity mask, then apply ink once.
  // Overlapping grains and nested washes replace rather than compound density.
  void _maskedMaterial(
    pdf.PdfGraphics canvas,
    pdf.PdfDocument document,
    NoteObject object,
    List<InkDisplaySample> samples,
  ) {
    if (samples.isEmpty) return;
    final brush = object.brushPreset;
    final wash = usesBrushWash(brush);
    final levels = wash ? brushWashLevels : inkToneLevelsFor(brush);
    final bounds = samples
        .map(
          (s) => Rect.fromCircle(center: s.point.offset, radius: s.width / 2),
        )
        .reduce((a, b) => a.expandToInclude(b))
        .inflate(1);
    final mask = pdf.PdfSoftMask(
      document,
      boundingBox: pdf.PdfRect(0, 0, bounds.width, bounds.height),
    );
    final layer = mask.getGraphics()!;
    layer.setTransform(
      vm.Matrix4.translationValues(-bounds.left, -bounds.top, 0),
    );
    for (var level = 0; level < levels.length; level++) {
      final gray = levels[level];
      layer.setFillColor(pdf.PdfColor(gray, gray, gray));
      if (wash) {
        for (var i = 0; i < samples.length; i++) {
          final edge = brushWashEdge(
            samples[i],
            i == 0 ? null : samples[i - 1],
            brush,
            samples.first.point.offset,
            gray,
          );
          if (edge != null) {
            _inkEdgePath(
              layer,
              [if (edge.$2 != null) edge.$2!, edge.$1],
              brush,
              skipFirstNib: edge.$2 != null,
            );
          }
        }
        layer.fillPath();
        continue;
      }
      final origin = samples.first.point.offset;
      final grains = <Rect>{};
      for (var i = 0; i < samples.length; i++) {
        final prior = i == 0 ? null : samples[i - 1];
        final edge = clipInkDensityBand(
          samples[i],
          prior,
          inkDensity(prior?.point ?? samples[i].point, object.brushPreset),
          inkDensity(samples[i].point, object.brushPreset),
          levels[level],
          level == levels.length - 1 ? 1.000001 : levels[level + 1],
        );
        if (edge == null) continue;
        for (final grain in inkPaperGrains(
          edge.$1,
          edge.$2,
          object.brushPreset,
          origin,
        )) {
          if (!grains.add(grain)) continue;
          layer.drawEllipse(
            grain.center.dx,
            grain.center.dy,
            grain.width / 2,
            grain.height / 2,
          );
          layer.closePath();
        }
      }
      layer.fillPath();
    }
    canvas.saveContext();
    if (!wash) {
      _inkEdgePath(canvas, samples, brush);
      canvas.clipPath();
    }
    canvas.setTransform(
      vm.Matrix4.translationValues(bounds.left, bounds.top, 0),
    );
    canvas.setGraphicState(
      pdf.PdfGraphicState(softMask: mask, opacity: inkOpacity(brush)),
    );
    canvas.setFillColor(_color(object.color));
    canvas.drawRect(0, 0, bounds.width, bounds.height);
    canvas.fillPath();
    canvas.restoreContext();
  }

  void _inkEdgePath(
    pdf.PdfGraphics canvas,
    List<InkDisplaySample> samples,
    BrushPreset brush, {
    bool skipFirstNib = false,
  }) {
    for (var i = 0; i < samples.length; i++) {
      final edge = (samples[i], i == 0 ? null : samples[i - 1]);
      final sample = edge.$1, prior = edge.$2;
      if (usesRectangularInkNib(brush)) {
        if (!skipFirstNib || i != 0) {
          _rectangularInkEdge(canvas, sample, prior, brush);
        }
        continue;
      }
      final point = sample.point;
      final previous = prior?.point;
      final width = sample.width;
      final minor = width / 2 * inkNibMinorRatio(point, brush);
      // Keep the whole ink silhouette in one coordinate system and one fill,
      // rotating the Bézier control points rather than changing the path CTM.
      if (!skipFirstNib || i != 0) {
        _nibEllipse(canvas, point, width / 2, minor, brush);
      }
      if (previous == null) continue;
      final delta = point.offset - previous.offset;
      if (delta.distance < .00001) continue;
      final previousWidth = prior!.width;
      final normal = Offset(-delta.dy, delta.dx) / delta.distance;
      final priorNib = inkNibSupport(previous, previousWidth, normal, brush);
      final currentNib = inkNibSupport(point, width, normal, brush);
      canvas.moveTo(previous.x - priorNib.dx, previous.y - priorNib.dy);
      canvas.lineTo(point.x - currentNib.dx, point.y - currentNib.dy);
      canvas.lineTo(point.x + currentNib.dx, point.y + currentNib.dy);
      canvas.lineTo(previous.x + priorNib.dx, previous.y + priorNib.dy);
      canvas.closePath();
    }
  }

  void _rectangularInkEdge(
    pdf.PdfGraphics canvas,
    InkDisplaySample sample,
    InkDisplaySample? prior,
    BrushPreset brush,
  ) {
    for (final polygon in inkRectangularSweep(sample, prior, brush)) {
      canvas.moveTo(polygon.first.dx, polygon.first.dy);
      for (final point in polygon.skip(1)) {
        canvas.lineTo(point.dx, point.dy);
      }
      canvas.closePath();
    }
  }

  void _nibEllipse(
    pdf.PdfGraphics canvas,
    InkPoint point,
    double major,
    double minor,
    BrushPreset preset,
  ) {
    const k = .5522847498307936;
    final c = math.cos(inkNibAngle(point, preset)),
        s = math.sin(inkNibAngle(point, preset));
    Offset coordinate(double x, double y) =>
        Offset(point.x + x * c - y * s, point.y + x * s + y * c);
    void curve(
      double x1,
      double y1,
      double x2,
      double y2,
      double x3,
      double y3,
    ) {
      final a = coordinate(x1, y1),
          b = coordinate(x2, y2),
          end = coordinate(x3, y3);
      canvas.curveTo(a.dx, a.dy, b.dx, b.dy, end.dx, end.dy);
    }

    final start = coordinate(0, -minor);
    canvas.moveTo(start.dx, start.dy);
    curve(k * major, -minor, major, -k * minor, major, 0);
    curve(major, k * minor, k * major, minor, 0, minor);
    curve(-k * major, minor, -major, k * minor, -major, 0);
    curve(-major, -k * minor, -k * major, -minor, 0, -minor);
    canvas.closePath();
  }

  void _shape(pdf.PdfGraphics canvas, NoteObject object) {
    final w = object.width, h = object.height;
    canvas.setFillColor(_color(object.fillColor ?? object.color));
    canvas.setStrokeColor(_color(object.color));
    canvas.setLineWidth(object.strokeWidth);
    canvas.setLineCap(pdf.PdfLineCap.round);
    canvas.setLineJoin(pdf.PdfLineJoin.round);
    switch (object.shape) {
      case ShapeKind.line:
        canvas.drawLine(0, 0, w, h);
      case ShapeKind.arrow:
        canvas.drawLine(0, 0, w, h);
        final angle = math.atan2(h, w),
            length = math.min(18.0, math.sqrt(w * w + h * h) / 3);
        canvas.moveTo(
          w - length * math.cos(angle - .48),
          h - length * math.sin(angle - .48),
        );
        canvas.lineTo(w, h);
        canvas.lineTo(
          w - length * math.cos(angle + .48),
          h - length * math.sin(angle + .48),
        );
      case ShapeKind.rectangle:
        canvas.drawRect(0, 0, w, h);
      case ShapeKind.circle:
      case ShapeKind.ellipse:
        canvas.drawEllipse(w / 2, h / 2, w / 2, h / 2);
      case ShapeKind.triangle:
      case ShapeKind.parallelogram:
      case ShapeKind.trapezoid:
        final vertices = polygonCorners(object);
        canvas.moveTo(vertices.first.dx, vertices.first.dy);
        for (final point in vertices.skip(1)) {
          canvas.lineTo(point.dx, point.dy);
        }
        canvas.closePath();
    }
    if (object.fillColor != null &&
        object.shape != ShapeKind.line &&
        object.shape != ShapeKind.arrow) {
      canvas.fillAndStrokePath();
    } else {
      canvas.strokePath();
    }
  }

  void _text(
    pdf.PdfGraphics canvas,
    pdf.PdfFont font,
    NoteObject object, {
    double? lineHeight = 1.4,
  }) {
    canvas.saveContext();
    canvas.drawRect(0, 0, object.width, object.height);
    canvas.clipPath();
    canvas.setFillColor(_color(object.color));
    canvas.setStrokeColor(_color(object.color));
    canvas.setLineWidth(object.fontSize * .018);
    canvas.setGraphicState(pdf.PdfGraphicState(opacity: object.opacity));
    final painter = TextPainter(
      text: TextSpan(
        text: object.text,
        style: noteTextStyle(
          storedFamily: object.fontFamily,
          fontSize: object.fontSize,
          height: lineHeight,
          fontWeight: object.bold ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      textAlign: switch (object.textAlign) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        _ => TextAlign.left,
      },
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: object.width);
    canvas.setTransform(vm.Matrix4.diagonal3Values(1, -1, 1));
    for (final line in painter.computeLineMetrics()) {
      final position = painter.getPositionForOffset(
        Offset(line.left, line.baseline - line.ascent / 2),
      );
      final range = painter.getLineBoundary(position);
      final value = object.text
          .substring(range.start, range.end)
          .replaceAll(RegExp(r'[\r\n]+$'), '');
      if (value.isEmpty) continue;
      final natural = font.stringMetrics(value).width * object.fontSize;
      canvas.drawString(
        font,
        object.fontSize,
        value,
        line.left,
        -line.baseline,
        scale: natural > 0 ? line.width / natural : 1,
        mode: object.bold
            ? pdf.PdfTextRenderingMode.fillAndStroke
            : pdf.PdfTextRenderingMode.fill,
      );
    }
    painter.dispose();
    canvas.restoreContext();
  }
}

class _JpegTask {
  const _JpegTask(this.width, this.height, this.bytes, this.quality);
  final int width, height, quality;
  final Uint8List bytes;
}

Uint8List _encodeJpeg(_JpegTask task) {
  final decoded = img.Image.fromBytes(
    width: task.width,
    height: task.height,
    bytes: task.bytes.buffer,
    bytesOffset: task.bytes.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodeJpg(decoded, quality: task.quality));
}

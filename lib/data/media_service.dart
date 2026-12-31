import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/serial_queue.dart';
import '../core/models.dart';
import '../core/paper_appearance.dart';
import '../core/pdf_viewport_tiles.dart';
import 'pdf_lightness.dart';
import 'pdf_display_source.dart';
import 'pdf_notes.dart';
import 'markdown_paper.dart';
import 'pdf_search_text.dart';
import 'pdf_import.dart';
import 'pdf_fonts_native.dart'
    if (dart.library.js_interop) 'pdf_fonts_web.dart';
export 'pdf_import.dart' show PaperImportResult;
import '../core/image_display_resolution.dart';
import 'library_repository.dart';
import 'image_import.dart';
import 'encoded_image_size.dart';

part 'pdf_viewport_cache.dart';

/// Invalid input content, distinguished from repository and runtime failures.
class MediaContentFormatException extends FormatException {
  const MediaContentFormatException(super.message);
}

class _ObsoleteImageRequest implements Exception {}

typedef _PageMedia = ({
  Map<String, ({NotePage page, int pixels})> documents,
  Set<String> images,
});

/// Rebuildable display caches. Original bytes always stay in the repository.
/// Active-page resources are pinned; their decode sizes share a pixel budget.
class MediaService extends ChangeNotifier {
  MediaService(
    this.repository, {
    this.pixelBudget = maxPixelBytes,
    this.preserveImagePixels = false,
    this.reuseSourcePdf = false,
    this.readOriginal,
    this.beforeCacheCommitForTesting,
  }) {
    if (pixelBudget < 4) throw ArgumentError.value(pixelBudget, 'pixelBudget');
  }
  final LibraryRepository repository;
  final markdown = MarkdownPaper();

  /// A read-only historical view supplies its own immutable asset namespace.
  /// Never resolve a historical asset ID through the current library aliases.
  final Future<Uint8List?> Function(String id)? readOriginal;
  final int pixelBudget;

  /// Export caches decode source images at their original dimensions. Assets
  /// exceeding the memory budget fail explicitly instead of losing resolution.
  final bool preserveImagePixels;

  /// Test-only scheduling seam to exercise pin changes after pixel decoding.
  @visibleForTesting
  final Future<void> Function()? beforeCacheCommitForTesting;
  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Map<String, Future<ui.Image>> _pending = {};
  final Map<String, String> _pdfPreviews = {};
  final Map<String, ({int width, int height})> _imageSourceSizes = {};
  Map<String, ImagePixelDemand>? _imageDemands;
  final Map<String, String> errors = {};
  Set<String> _pinned = {};
  String? _activePage;
  int _pinGeneration = 0;
  int _pixelBytes = 0;
  int _pdfRenderCount = 0;
  bool _disposed = false;
  final _decodes = SerialQueue();
  final _tiles = _PdfViewportCache();
  static const maxPixelBytes = 96 * 1024 * 1024;
  static const maxCacheEntries = 24;
  // PDFium shares its font mapper across editor, preview and export caches.
  static Future<void>? _pdfInit;
  final bool reuseSourcePdf;
  ({(String, bool) key, PdfDocument document, Uint8List? forDetail})? _source;
  ({String id, Future<PdfNotes> result})? _notes;

  // A single derived source per asset, shared by the preview and export caches.
  // Ordinary PDF imports, searches and renders never run the layer parser.
  Future<PdfNotes> pdfNotes(String id) {
    final cached = _notes;
    if (cached != null && cached.id == id) return cached.result;
    final result = _separateNotes(id);
    _notes = (id: id, result: result);
    return result;
  }

  Future<PdfNotes> _separateNotes(String id) async {
    try {
      return await compute(separatePdfNotes, await bytes(id));
    } catch (_) {
      if (_notes?.id == id) _notes = null;
      rethrow;
    }
  }

  Future<Uint8List> pdfBytes(PageBackground bg) async {
    final id = bg.assetId!;
    if (!bg.pdfNotesHidden) return bytes(id);
    final notes = await pdfNotes(id);
    if (notes.clean == null || !notes.pages.contains(bg.sourcePage)) {
      throw const FormatException('无法分离此页的原笔记，请恢复显示后重试');
    }
    return notes.clean!;
  }

  /// Display decodes are already serialized. Search uses a short-lived handle
  /// so it never occupies the foreground raster queue.
  Future<T> _withPdfPage<T>(
    PageBackground bg,
    Future<T> Function(PdfPage) read, {
    bool reuse = false,
    bool detail = false,
    void Function()? checkCurrent,
  }) async {
    await initializePdf();
    checkCurrent?.call();
    final key = (bg.assetId!, bg.pdfNotesHidden);
    if (reuse && _source != null && _source!.key != key) {
      await _source!.document.dispose();
      _source = null;
    }
    var document = reuse ? _source?.document : null;
    if (document == null) {
      final data = await pdfBytes(bg);
      checkCurrent?.call();
      document = await PdfDocument.openData(data);
      if (reuse) {
        // Only a deep zoom needs image interpolation. Keep one reference to
        // the existing source; don't parse during first paint or export.
        _source = (
          key: key,
          document: document,
          forDetail: !preserveImagePixels && data.length <= pixelBudget ~/ 4
              ? data
              : null,
        );
      }
    }
    final data = detail && reuse ? _source?.forDetail : null;
    if (data != null) {
      _source = (key: key, document: document, forDetail: null);
      PdfDocument? display;
      try {
        final bytes = await compute(smoothPdfImages, data);
        if (bytes != null && !_disposed) {
          display = await PdfDocument.openData(bytes);
        }
      } catch (_) {
        // PDFium can display PDFs that the optional image parser cannot edit.
      }
      if (display != null && display.pages.length == document.pages.length) {
        final original = document;
        document = display;
        _source = (key: key, document: document, forDetail: null);
        await original.dispose();
      } else {
        await display?.dispose();
      }
      checkCurrent?.call();
    }
    try {
      if (bg.sourcePage < 0 || bg.sourcePage >= document.pages.length) {
        throw const FormatException('PDF 页面映射损坏');
      }
      return await read(document.pages[bg.sourcePage]);
    } finally {
      if (!reuse) await document.dispose();
    }
  }

  /// Each sequential export owns its pixel cache and at most one source PDF.
  /// Never share the editor's lower-resolution previews or its decode queue.
  Future<T> withExportCache<T>(
    Future<T> Function(MediaService) run, {
    bool preview = false,
  }) async {
    final cache = MediaService(
      repository,
      pixelBudget: preview ? 12 * 1024 * 1024 : maxPixelBytes,
      preserveImagePixels: !preview,
      reuseSourcePdf: true,
      readOriginal: readOriginal,
    ).._notes = _notes;
    try {
      return await run(cache);
    } finally {
      cache.dispose();
      await cache._decodes.settled;
    }
  }

  /// Retained RGBA bytes, used by owners that bound several display caches.
  /// This excludes source PDF handles and temporary decoder memory.
  int get cachedPixelBytes => _pixelBytes + _tiles.bytes;
  @visibleForTesting
  int get pdfTileCount => _tiles.images.length;
  Listenable get pdfTileChanges => _tiles;

  void suspendPdfViewport() => _tiles.suspend();

  Future<void> preparePdfViewport(
    Map<NotePage, ui.Rect> visible,
    double pixelScale,
  ) => _tiles.prepare(this, visible, pixelScale);

  void paintPdfViewport(ui.Canvas canvas, NotePage page, PdfLightness tone) {
    if (_tiles.images.isNotEmpty) {
      _tiles.paint(canvas, _pdfPrefix(page, tone), page.background.crop);
    }
  }
  @visibleForTesting
  int get cachedImageCount => _images.length;
  @visibleForTesting
  int get pdfRenderCount => _pdfRenderCount;
  @visibleForTesting
  Set<String> get pinnedKeys => Set.unmodifiable(_pinned);

  Future<void> initializePdf() => _pdfInit ??= _initializePdf();

  static Future<void> _initializePdf() async {
    try {
      await pdfrxFlutterInitialize();
      // PDFium retains the chosen glyph mapping for the open document.
      // Register substitutes before even the first page is measured.
      await registerPdfFonts();
    } catch (_) {
      _pdfInit = null;
      rethrow;
    }
  }

  String imageKey(String assetId) => 'image:$assetId';
  PdfLightness _pdfLightness(NotePage page, PdfLightness? requested) =>
      requested ?? const PaperRenderOptions().pdfLightness(page.background);

  String _pdfPrefix(NotePage page, PdfLightness? pdfLightness) =>
      'pdf:${page.background.assetId}:${page.background.sourcePage}:'
      '${page.background.pdfNotesHidden}:${_pdfLightness(page, pdfLightness).name}:'
      '${page.width / page.background.crop.width}:'
      '${page.sourceHeight / page.background.crop.height}:';

  String backgroundKey(
    NotePage page, {
    int pixels = 1600,
    PdfLightness? pdfLightness,
  }) => page.background.kind == BackgroundKind.markdown
      ? markdown.key(page)
      : page.background.kind == BackgroundKind.pdf
      ? '${_pdfPrefix(page, pdfLightness)}${pixels.clamp(320, 8192)}'
      : imageKey(page.background.assetId ?? '');

  ui.Image? cached(String key) {
    final image = _images.remove(key);
    if (image != null) _images[key] = image;
    return image;
  }

  ui.Image? image(String assetId) => cached(imageKey(assetId));
  ui.Image? background(
    NotePage page, {
    int pixels = 1600,
    bool fallback = false,
    PdfLightness? pdfLightness,
  }) {
    final exact = cached(
      backgroundKey(page, pixels: pixels, pdfLightness: pdfLightness),
    );
    if (exact != null ||
        !fallback ||
        page.background.kind != BackgroundKind.pdf) {
      return exact;
    }
    // Display-only fallback keeps the old preview visible during an upgrade.
    // Exports and thumbnail callers retain exact-resolution lookup by default.
    final best = _bestPreview(_pdfPrefix(page, pdfLightness));
    return best == null ? null : cached(best);
  }

  String? _bestPreview(String prefix) {
    String? best;
    var largest = 0;
    for (final entry in _images.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final size = _imageBytes(entry.value);
      if (size > largest) {
        largest = size;
        best = entry.key;
      }
    }
    return best;
  }

  /// Only the main editor should pin. Thumbnails and fine-writing mirrors use
  /// preparePage(pin: false), and exports should have their own service/cache.
  void pinPage(NotePage page, {int pixels = 1600}) {
    pinPages([page], pixels: pixels);
  }

  /// Continuous canvases pin their visible pages as one budgeted resource set.
  /// Shared images/PDF pages use one cache key regardless of their view count.
  void pinPages(
    List<NotePage> pages, {
    int pixels = 1600,
    Map<String, int>? pdfPixelsByPage,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
  }) {
    final resources = _pageMedia(
      pages,
      pixels,
      pdfPixelsByPage,
      imageDemandsByAsset,
    );
    _pin(pages, resources, imageDemandsByAsset);
  }

  _PageMedia _pageMedia(
    List<NotePage> pages,
    int pixels,
    Map<String, int>? resolutions,
    Map<String, ImagePixelDemand>? demands,
  ) {
    final documents = <String, ({NotePage page, int pixels})>{};
    final images = <String>{};
    for (final page in pages) {
      final bg = page.background;
      if (bg.kind.isDocument) {
        final edge = resolutions?[page.id] ?? pixels;
        final key = backgroundKey(page, pixels: edge);
        documents[key] = (page: page, pixels: edge);
      } else if (bg.assetId != null) {
        images.add(bg.assetId!);
      }
      for (final image in page.images) {
        if (image.assetId case final id?) images.add(id);
      }
    }
    if (demands != null) images.retainAll(demands.keys);
    return (documents: documents, images: images);
  }

  void _pin(
    List<NotePage> pages,
    _PageMedia media,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
  ) {
    final keys = media.images.map(imageKey).toSet();
    final markdownKeys = <String>{};
    for (final entry in media.documents.entries) {
      if (entry.value.page.background.kind == BackgroundKind.markdown) {
        markdownKeys.add(entry.key);
      } else {
        keys.add(entry.key);
      }
    }
    markdown.pinned = markdownKeys;
    final pageId = pages.map((p) => p.id).join('|');
    if (_activePage == pageId &&
        setEquals(keys, _pinned) &&
        mapEquals(_imageDemands, imageDemandsByAsset)) {
      return;
    }
    _imageDemands = imageDemandsByAsset == null
        ? null
        : Map.of(imageDemandsByAsset);
    _activePage = pageId;
    _pinned = keys;
    _pinGeneration++;
    _pdfPreviews.clear();
    for (final entry in media.documents.entries) {
      final page = entry.value.page;
      if (page.background.kind != BackgroundKind.pdf) continue;
      final key = entry.key;
      if (_images.containsKey(key)) continue;
      final best = _bestPreview(_pdfPrefix(page, null));
      if (best != null) _pdfPreviews[key] = best;
    }
    // PDF previews remain visible while a replacement is prepared. A changed
    // page count does not invalidate pixels or require another PDF render.
    for (final key in keys) {
      final image = _images[key];
      final newBudget = _byteBudget(key);
      if (key.startsWith('image:') &&
          image != null &&
          _imageBytes(image) > newBudget) {
        _remove(key);
      }
    }
    _trim();
    if (!_disposed) notifyListeners();
  }

  void unpinPage([String? pageId]) {
    if (pageId != null && pageId != _activePage) return;
    _tiles.clear();
    _activePage = null;
    markdown.pinned = {};
    _pinned = {};
    _pdfPreviews.clear();
    _imageDemands = null;
    _pinGeneration++;
    _trim();
  }

  int _byteBudget(String key) {
    final available = math.max(4, pixelBudget);
    if (_pinned.contains(key)) {
      // Reserve a quarter of the budget for thumbnails/transient output.
      return math.max(
        4,
        (available * .75 / math.max(1, _pinned.length)).floor(),
      );
    }
    return _pinned.isEmpty ? available : math.max(4, (available * .25).floor());
  }

  int _imageBytes(ui.Image image) => image.width * image.height * 4;

  void _remove(String key) {
    final old = _images.remove(key);
    if (old == null) return;
    _pixelBytes -= _imageBytes(old);
    // Source dimensions remain valid while a replacement is being decoded.
    old.dispose();
  }

  void _trim({String? protect}) {
    final entryLimit = math.max(maxCacheEntries, _pinned.length + 1);
    while (cachedPixelBytes > pixelBudget || _images.length > entryLimit) {
      String? victim;
      for (final key in _images.keys) {
        if (!_retained(key) && key != protect) {
          victim = key;
          break;
        }
      }
      if (victim == null) break;
      _remove(victim);
    }
    _tiles.trim(pixelBudget - _pixelBytes);
  }

  bool _retained(String key) =>
      _pinned.contains(key) ||
      _pdfPreviews.entries.any(
        (entry) => entry.value == key && !_images.containsKey(entry.key),
      );

  int _commitBudget(String key) {
    var retainedBytes = 0;
    final replacedPreview = _pdfPreviews[key];
    for (final entry in _images.entries) {
      if (entry.key != key &&
          entry.key != replacedPreview &&
          _retained(entry.key)) {
        retainedBytes += _imageBytes(entry.value);
      }
    }
    return math.max(4, math.min(_byteBudget(key), pixelBudget - retainedBytes));
  }

  ({int width, int height}) _decodeSize(
    int width,
    int height,
    String key, {
    int maxDimension = 4096,
    bool allowUpscale = false,
    int? byteBudget,
  }) {
    final maxPixels = math.max(1, (byteBudget ?? _byteBudget(key)) ~/ 4);
    final desired = math.min(
      maxDimension / math.max(width, height),
      math.sqrt(maxPixels / (width * height)),
    );
    final ratio = allowUpscale ? desired : math.min(1.0, desired);
    var targetWidth = math.max(1, (width * ratio).floor());
    var targetHeight = math.max(1, (height * ratio).floor());
    // A one-pixel minimum can otherwise exceed the budget for extreme aspect
    // ratios, e.g. a 1 × 100000 image.
    if (targetWidth * targetHeight > maxPixels) {
      if (targetWidth >= targetHeight) {
        targetWidth = math.max(1, maxPixels ~/ targetHeight);
      } else {
        targetHeight = math.max(1, maxPixels ~/ targetWidth);
      }
    }
    return (width: targetWidth, height: targetHeight);
  }

  Future<Uint8List> bytes(String id) async {
    final data = await (readOriginal?.call(id) ?? repository.readAsset(id));
    if (data == null) throw const FormatException('原始资源缺失，请从完整备份恢复');
    return data;
  }

  Future<ui.Image> _resizeToCurrentBudget(String key, ui.Image image) async {
    if (_imageBytes(image) <= _commitBudget(key)) return image;
    final size = _decodeSize(
      image.width,
      image.height,
      key,
      maxDimension: math.max(image.width, image.height),
      byteBudget: _commitBudget(key),
    );
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, size.width.toDouble(), size.height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(size.width, size.height);
    } finally {
      picture.dispose();
      image.dispose();
    }
  }

  Future<ui.Image> _load(
    String key,
    Future<ui.Image> Function() loader, {
    bool refresh = false,
    bool Function()? isCurrent,
  }) {
    if (_disposed) return Future.error(StateError('资源管理器已关闭'));
    if (!refresh) {
      if (cached(key) case final image?) return Future.value(image);
    }
    if (_pending[key] case final pending?) return pending;
    // Even concurrent thumbnail requests decode sequentially to bound transient
    // decoded-image memory. The pending future includes insertion and trimming.
    return _pending[key] = _decodes.run(() async {
      try {
        if (_disposed) throw StateError('资源管理器已关闭');
        if (isCurrent != null && !isCurrent()) throw _ObsoleteImageRequest();
        var image = await loader();
        if (beforeCacheCommitForTesting != null) {
          try {
            await beforeCacheCommitForTesting!();
          } catch (_) {
            image.dispose();
            rethrow;
          }
        }
        if (isCurrent != null && !isCurrent()) {
          image.dispose();
          throw _ObsoleteImageRequest();
        }
        // Pinning can change while toImage is awaiting GPU work. Recheck after
        // every await and only commit a raster within the current share.
        if (preserveImagePixels && _imageBytes(image) > _byteBudget(key)) {
          image.dispose();
          throw const FormatException('原图展开超过图像内存预算，请分批导出或调整原图尺寸');
        }
        while (_imageBytes(image) > _commitBudget(key)) {
          image = await _resizeToCurrentBudget(key, image);
        }
        if (_disposed) {
          image.dispose();
          throw StateError('资源管理器已关闭');
        }
        if (isCurrent != null && !isCurrent()) {
          image.dispose();
          throw _ObsoleteImageRequest();
        }
        _remove(key);
        _images[key] = image;
        _pixelBytes += _imageBytes(image);
        _trim(protect: key);
        errors.remove(key);
        notifyListeners();
        return image;
      } catch (error) {
        if (error is! _ObsoleteImageRequest) {
          errors[key] = error.toString();
          if (!_disposed) notifyListeners();
        }
        rethrow;
      } finally {
        _pending.remove(key);
      }
    });
  }

  ({int width, int height}) _wantedImageSize(String id, int width, int height) {
    if (preserveImagePixels) {
      if (width * height * 4 > _byteBudget(imageKey(id))) {
        throw const FormatException('原图展开超过图像内存预算，请分批导出或调整原图尺寸');
      }
      return (width: width, height: height);
    }
    final demand = _imageDemands?[id];
    // A no-longer-visible asset must not rebound to the legacy 4096 default.
    final edge = demand == null
        ? (_imageDemands == null ? 4096 : 256)
        : imageDecodeLongEdge(
            demand: demand,
            sourceWidth: width,
            sourceHeight: height,
          );
    return _decodeSize(width, height, imageKey(id), maxDimension: edge);
  }

  bool _needsImageUpgrade(String id) {
    if (_imageDemands != null && !_imageDemands!.containsKey(id)) return false;
    final source = _imageSourceSizes[id];
    final current = _images[imageKey(id)];
    if (source == null || current == null) return false;
    final wanted = _wantedImageSize(id, source.width, source.height);
    return wanted.width > current.width + 1 ||
        wanted.height > current.height + 1;
  }

  Future<ui.Image> loadImage(String id, {bool displayRequest = false}) async {
    bool isCurrent() =>
        !displayRequest ||
        (_pinned.contains(imageKey(id)) &&
            (_imageDemands == null || _imageDemands!.containsKey(id)));
    void checkVisibility() {
      if (!isCurrent()) throw _ObsoleteImageRequest();
    }

    checkVisibility();
    final image = await _load(
      imageKey(id),
      () async {
        checkVisibility();
        final data = await imageDecodeBytes(await bytes(id));
        final source = await encodedImageSize(data);
        checkVisibility();
        _imageSourceSizes[id] = source;
        final size = _wantedImageSize(id, source.width, source.height);
        final codec = await ui.instantiateImageCodec(
          data,
          targetWidth: size.width,
          targetHeight: size.height,
          allowUpscaling: false,
        );
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      },
      refresh: _needsImageUpgrade(id),
      isCurrent: isCurrent,
    );
    // Demand can increase while an earlier decode is in flight. Recheck against
    // the latest budget/target, rather than dropping the upgrade with _pending.
    if (!_disposed && _needsImageUpgrade(id)) {
      return loadImage(id, displayRequest: displayRequest);
    }
    return image;
  }

  Future<ui.Image> loadBackground(
    NotePage page, {
    int pixels = 1600,
    bool displayImageRequest = false,
    PdfLightness? pdfLightness,
  }) async {
    final bg = page.background;
    if (bg.assetId == null) throw const FormatException('页面没有底稿资源');
    if (bg.kind != BackgroundKind.pdf) {
      return loadImage(bg.assetId!, displayRequest: displayImageRequest);
    }
    pixels = pixels.clamp(320, 8192);
    final tone = _pdfLightness(page, pdfLightness);
    final key = backgroundKey(page, pixels: pixels, pdfLightness: tone);
    bool current() => !displayImageRequest || _pinned.contains(key);
    void checkCurrent() {
      if (!current()) throw _ObsoleteImageRequest();
    }

    checkCurrent();
    final existing = _images[key];
    return _load(
      key,
      () async {
        if (existing != null && identical(_images[key], existing)) {
          // Rebalance an oversized preview without re-opening or rendering PDF.
          // The clone owns a separate handle; the displayed old image survives
          // every await until _load atomically replaces it.
          return _resizeToCurrentBudget(key, existing.clone());
        }
        checkCurrent();
        return _withPdfPage(
          bg,
          (source) async {
            checkCurrent();
            // Both axes matter when a source page has been stretched or cropped.
            final projectedWidth = page.width / bg.crop.width;
            final projectedHeight = page.sourceHeight / bg.crop.height;
            final adjustedPixels =
                (pixels *
                        math.max(
                          projectedWidth / source.width,
                          projectedHeight / source.height,
                        ) *
                        math.max(source.width, source.height) /
                        math.max(projectedWidth, projectedHeight))
                    .ceil()
                    .clamp(320, 8192);
            // Make room using the existing LRU, without evicting active resources.
            // Export caches instead report their cumulative original-pixel limit.
            if (tone != PdfLightness.original && !preserveImagePixels) {
              for (final candidate in _images.keys.toList()) {
                if (pixelBudget - _pixelBytes >= _byteBudget(key)) break;
                if (!_retained(candidate)) _remove(candidate);
              }
            }
            final workingCopies = tone == PdfLightness.original
                ? 1
                : pdfLightnessWorkingCopies;
            final availableBytes =
                tone == PdfLightness.original && !preserveImagePixels
                ? _byteBudget(key)
                : math.min(_byteBudget(key), pixelBudget - _pixelBytes);
            if (availableBytes < 4 * workingCopies) {
              throw const FormatException('PDF 明度处理超过图像内存预算，请分批导出');
            }
            final renderBudget = availableBytes ~/ workingCopies;
            if (preserveImagePixels) {
              final requestedScale =
                  adjustedPixels / math.max(source.width, source.height);
              final requestedBytes =
                  (source.width * requestedScale).ceil() *
                  (source.height * requestedScale).ceil() *
                  4;
              if (requestedBytes > renderBudget) {
                throw const FormatException('PDF 展开超过图像内存预算，请分批导出或调整输出尺寸');
              }
            }
            final size = _decodeSize(
              source.width.ceil(),
              source.height.ceil(),
              key,
              maxDimension: adjustedPixels,
              allowUpscale: true,
              byteBudget: renderBudget,
            );
            final scale = math.min(
              size.width / source.width,
              size.height / source.height,
            );
            _pdfRenderCount++;
            final image = await source.renderForDisplay(
              fullWidth: source.width * scale,
              fullHeight: source.height * scale,
            );
            if (image == null) throw StateError('PDF 页面无法渲染');
            try {
              checkCurrent();
              final result = await applyPdfLightness(
                image,
                tone,
                maxWorkingBytes: availableBytes,
              );
              if (!identical(result, image)) image.dispose();
              return result;
            } catch (_) {
              image.dispose();
              rethrow;
            }
          },
          reuse: reuseSourcePdf,
          checkCurrent: checkCurrent,
        );
      },
      refresh: existing != null && _imageBytes(existing) > _commitBudget(key),
      isCurrent: current,
    );
  }

  Future<MarkdownFrame> loadMarkdown(NotePage page) async {
    final existing = markdown.cached(page);
    if (existing != null) return existing;
    final key = markdown.key(page);
    try {
      final frame = await markdown.load(
        page,
        () => bytes(page.background.assetId!),
      );
      errors.remove(key);
      return frame;
    } catch (error) {
      errors[key] = error.toString();
      rethrow;
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> preparePage(
    NotePage page, {
    int pixels = 1600,
    bool pin = true,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
  }) async {
    await preparePages(
      [page],
      pixels: pixels,
      pin: pin,
      imageDemandsByAsset: imageDemandsByAsset,
    );
  }

  Future<void> preparePages(
    List<NotePage> pages, {
    int pixels = 1600,
    Map<String, int>? pdfPixelsByPage,
    bool pin = true,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
  }) async {
    final media = _pageMedia(
      pages,
      pixels,
      pdfPixelsByPage,
      imageDemandsByAsset,
    );
    if (pin) _pin(pages, media, imageDemandsByAsset);
    final generation = _pinGeneration;
    final display = imageDemandsByAsset != null;
    Object? firstError;
    Future<void> safely(Future<Object> Function() load) async {
      try {
        await load();
      } on _ObsoleteImageRequest {
        // A newer viewport now owns this request.
      } catch (error) {
        firstError ??= error;
      }
    }

    // Shrink cached previews first, then admit new pages in viewport order.
    final documents = media.documents.entries;
    final ordered = [
      for (final entry in documents)
        if (_images.containsKey(entry.key)) entry.value,
      for (final entry in documents)
        if (!_images.containsKey(entry.key)) entry.value,
    ];
    for (final (:page, :pixels) in ordered) {
      if (_disposed || generation != _pinGeneration) break;
      if (page.background.kind == BackgroundKind.markdown) {
        await safely(() => loadMarkdown(page));
      } else {
        await safely(
          () => loadBackground(
            page,
            pixels: pixels,
            displayImageRequest: display,
          ),
        );
      }
    }
    for (final id in media.images) {
      if (_disposed || generation != _pinGeneration) break;
      await safely(() => loadImage(id, displayRequest: display));
    }
    if (firstError != null) throw firstError!;
  }

  /// Password-protected PDFs must be unlocked by the user before import. A
  /// transient import-only password would make later offline reopen fail.
  Future<List<NotePage>> importPdf(Uint8List data, String filename) async =>
      (await _importPdf(data, filename, readOutline: false)).pages;

  Future<PaperImportResult> importDroppedPaper(
    Uint8List data,
    String filename,
  ) async {
    final suffix = RegExp(r'\.(md|markdown)$', caseSensitive: false);
    if (!suffix.hasMatch(filename)) return importPdfDocument(data, filename);
    var storing = false;
    final (:plan, :assetId) = await markdown
        .importSource(data, () async {
          storing = true;
          final asset = await repository.putAsset(
            data,
            filename: filename,
            mimeType: 'text/markdown',
          );
          return asset.id;
        })
        .onError<FormatException>((error, stack) {
          if (storing) Error.throwWithStackTrace(error, stack);
          throw MediaContentFormatException(error.message);
        });
    final pages = [
      for (var i = 0; i < plan.pages.length; i++)
        NotePage(
          id: newId('page'),
          width: markdownSize.width,
          height: markdownSize.height,
          background: PageBackground(
            kind: BackgroundKind.markdown,
            color: 0xffffffff,
            assetId: assetId,
            sourcePage: i,
            markdownRange: plan.pages[i],
            markdownContinuous: true,
          ),
        ),
    ];
    var cursor = 0;
    List<NoteChapter> children(int parentLevel) {
      final result = <NoteChapter>[];
      while (cursor < plan.headings.length &&
          plan.headings[cursor].level > parentLevel) {
        final h = plan.headings[cursor++];
        result.add(
          NoteChapter(
            id: newId('chapter'),
            title: h.title,
            pageId: pages[h.page].id,
            children: children(h.level),
          ),
        );
      }
      return result;
    }

    return PaperImportResult(pages: pages, chapters: children(0));
  }

  /// Read original PDFs in place. A notebook may have been reordered or had
  /// pages removed, so PDF destinations must not index into the current book.
  Future<List<NoteChapter>> recoverPdfChapters(
    Notebook note, {
    bool Function()? active,
  }) async {
    if (note.chapters.isNotEmpty || note.chaptersCleared) return [];
    final sources = <String, Map<int, String>>{};
    for (final page in note.pages) {
      final bg = page.background;
      if (bg.kind != BackgroundKind.pdf || bg.assetId == null) continue;
      sources
          .putIfAbsent(bg.assetId!, () => {})
          .putIfAbsent(bg.sourcePage + 1, () => page.id);
    }
    if (sources.isEmpty) return [];
    await initializePdf();
    final chapters = <NoteChapter>[];
    for (final source in sources.entries) {
      if (active?.call() == false) return [];
      final doc = await PdfDocument.openData(await bytes(source.key));
      try {
        final outline = await readPdfOutline(doc, active: active);
        chapters.addAll(
          mapPdfOutline(
            note.pages,
            outline,
            existingPageIds: source.value,
          ).chapters,
        );
      } finally {
        await doc.dispose();
      }
    }
    return chapters;
  }

  Future<PaperImportResult> importPdfDocument(
    Uint8List data,
    String filename,
  ) => _importPdf(data, filename, readOutline: true);

  Future<PaperImportResult> _importPdf(
    Uint8List data,
    String filename, {
    required bool readOutline,
  }) async {
    if (data.length > 128 * 1024 * 1024) {
      throw const MediaContentFormatException('PDF 超过 128 MB 导入上限');
    }
    await initializePdf();
    final document = await PdfDocument.openData(data)
        .onError<PdfException>((error, stack) {
          if (error is PdfPasswordException ||
              error.errorCode == 3 ||
              error.errorCode == 4) {
            throw const MediaContentFormatException('PDF 文件损坏或需要密码');
          }
          Error.throwWithStackTrace(error, stack);
        });
    try {
      if (document.pages.isEmpty || document.pages.length > 2000) {
        throw const MediaContentFormatException('PDF 需要包含 1–2000 页');
      }
      final asset = await repository.putAsset(
        data,
        filename: filename,
        mimeType: 'application/pdf',
      );
      final pages = [
        for (var i = 0; i < document.pages.length; i++)
          NotePage(
            id: newId('page'),
            width: document.pages[i].width,
            height: document.pages[i].height,
            background: PageBackground(
              kind: BackgroundKind.pdf,
              color: 0xffffffff,
              assetId: asset.id,
              sourcePage: i,
            ),
          ),
      ];
      if (!readOutline) return PaperImportResult(pages: pages);
      try {
        return mapPdfOutline(pages, await readPdfOutline(document));
      } catch (_) {
        return PaperImportResult(
          pages: pages,
          outlineWarning: 'PDF 目录无法读取，页面已导入。',
        );
      }
    } finally {
      await document.dispose();
    }
  }

  Future<NoteObject> importImage(
    Uint8List data,
    String filename, {
    ui.Rect crop = const ui.Rect.fromLTWH(0, 0, 1, 1),
    int? dropPixelLimit,
  }) async {
    return importPreparedImage(
      await prepareImageImport(data, filename),
      crop: crop,
      dropPixelLimit: dropPixelLimit,
    );
  }

  Future<NoteObject> importPreparedImage(
    PreparedImageImport prepared, {
    ui.Rect crop = const ui.Rect.fromLTWH(0, 0, 1, 1),
    int? dropPixelLimit,
  }) async {
    final data = prepared.bytes;
    final filename = prepared.filename;
    if (data.length > 64 * 1024 * 1024) {
      throw const FormatException('图片超过 64 MB 导入上限');
    }
    if (!crop.left.isFinite ||
        !crop.top.isFinite ||
        !crop.width.isFinite ||
        !crop.height.isFinite ||
        crop.left < 0 ||
        crop.top < 0 ||
        crop.right > 1 ||
        crop.bottom > 1 ||
        crop.isEmpty) {
      throw const FormatException('裁剪区域必须位于原图范围内');
    }
    late final EncodedImageSize source;
    try {
      source = await encodedImageSize(data);
      if (source.width * source.height > (dropPixelLimit ?? 160000000)) {
        throw FormatException(
          dropPixelLimit == null
              ? '图片分辨率超过安全上限'
              : '拖入图片上限为 ${dropPixelLimit ~/ 10000} 万像素',
        );
      }
      if (dropPixelLimit != null) {
        ui.Codec? codec;
        ui.Image? image;
        try {
          codec = await ui.instantiateImageCodec(
            data,
            targetWidth: 32,
            allowUpscaling: false,
          );
          image = (await codec.getNextFrame()).image;
        } finally {
          image?.dispose();
          codec?.dispose();
        }
      }
    } on Exception catch (error) {
      if (dropPixelLimit == null) rethrow;
      throw MediaContentFormatException(
        error is FormatException ? error.message : '图片格式不受支持或文件损坏',
      );
    }
    final width = source.width.toDouble(), height = source.height.toDouble();
    final lower = filename.toLowerCase();
    final asset = await repository.putAsset(
      data,
      filename: filename,
      mimeType: lower.endsWith('.jpg') || lower.endsWith('.jpeg')
          ? 'image/jpeg'
          : lower.endsWith('.webp')
          ? 'image/webp'
          : 'image/png',
    );
    final ratio = math.min(1.0, 420 / (width * crop.width));
    return NoteObject(
      id: newId('image'),
      type: ObjectType.image,
      assetId: asset.id,
      position: const ui.Offset(60, 80),
      width: width * crop.width * ratio,
      height: height * crop.height * ratio,
      crop: crop,
    );
  }

  /// Extracts source text without retaining an open PDF or display-cache entry.
  Future<PdfSearchText?> readPdfSearchText(NotePage page) async {
    final bg = page.background;
    if (bg.kind != BackgroundKind.pdf || bg.assetId == null) return null;
    return _withPdfPage(bg, (source) async {
      final text = await source.loadText();
      if (text == null) return null;
      return pdfSearchTextForPage(
        sourceText: text,
        sourcePage: source,
        crop: bg.crop,
        paperSize: page.sourceSize,
      );
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _tiles.dispose();
    markdown.dispose();
    _notes = null;
    if (reuseSourcePdf) {
      unawaited(
        _decodes.run(() async {
          await _source?.document.dispose();
          _source = null;
        }),
      );
    }
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _pdfPreviews.clear();
    _imageSourceSizes.clear();
    _imageDemands = null;
    _pinned.clear();
    _pixelBytes = 0;
    super.dispose();
  }
}

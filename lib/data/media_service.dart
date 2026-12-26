import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/models.dart';
import '../core/paper_appearance.dart';
import 'pdf_lightness.dart';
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

/// Invalid input content, distinguished from repository and runtime failures.
class MediaContentFormatException extends FormatException {
  const MediaContentFormatException(super.message);
}

class _ObsoleteImageRequest implements Exception {}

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
  Future<void> _decodeQueue = Future<void>.value();
  static const maxPixelBytes = 96 * 1024 * 1024;
  static const maxCacheEntries = 24;
  // PDFium shares its font mapper across editor, preview and export caches.
  static Future<void>? _pdfInit;
  final bool reuseSourcePdf;
  String? _sourcePdfId;
  PdfDocument? _sourcePdf;

  /// Each sequential export owns its pixel cache and at most one source PDF.
  /// Never share the editor's lower-resolution previews or its decode queue.
  Future<T> withExportCache<T>(Future<T> Function(MediaService) run) async {
    final cache = MediaService(
      repository,
      preserveImagePixels: true,
      reuseSourcePdf: true,
      readOriginal: readOriginal,
    );
    try {
      return await run(cache);
    } finally {
      cache.dispose();
      await cache._decodeQueue;
    }
  }

  /// Retained RGBA bytes, used by owners that bound several display caches.
  /// This excludes source PDF handles and temporary decoder memory.
  int get cachedPixelBytes => _pixelBytes;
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
      requested ??
      (page.background.pdfBrightnessInverted
          ? PdfLightness.inverted
          : PdfLightness.original);

  String _pdfPrefix(NotePage page, PdfLightness? pdfLightness) =>
      'pdf:${page.background.assetId}:${page.background.sourcePage}:'
      '${_pdfLightness(page, pdfLightness).name}:'
      '${page.width / page.background.crop.width}:'
      '${page.height / page.background.crop.height}:';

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
    final prefix = _pdfPrefix(page, pdfLightness);
    String? best;
    var bestPixels = 0;
    for (final entry in _images.entries) {
      if (entry.key.startsWith(prefix)) {
        final count = entry.value.width * entry.value.height;
        if (count > bestPixels) {
          bestPixels = count;
          best = entry.key;
        }
      }
    }
    return best == null ? null : cached(best);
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
    markdown.pinned = {
      for (final page in pages)
        if (page.background.kind == BackgroundKind.markdown) markdown.key(page),
    };
    final keys = <String>{
      for (final page in pages) ...[
        if (page.background.assetId != null &&
            page.background.kind != BackgroundKind.markdown &&
            (page.background.kind == BackgroundKind.pdf ||
                imageDemandsByAsset == null ||
                imageDemandsByAsset.containsKey(page.background.assetId)))
          backgroundKey(page, pixels: pdfPixelsByPage?[page.id] ?? pixels),
        for (final object in page.objects)
          if (object.type == ObjectType.image &&
              object.assetId != null &&
              (imageDemandsByAsset == null ||
                  imageDemandsByAsset.containsKey(object.assetId)))
            imageKey(object.assetId!),
      ],
    };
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
    for (final page in pages) {
      if (page.background.kind != BackgroundKind.pdf) continue;
      final key = backgroundKey(
        page,
        pixels: pdfPixelsByPage?[page.id] ?? pixels,
      );
      if (_images.containsKey(key)) continue;
      final prefix = _pdfPrefix(page, null);
      String? best;
      for (final candidate in _images.keys) {
        if (candidate.startsWith(prefix) &&
            (best == null ||
                _imageBytes(_images[candidate]!) >
                    _imageBytes(_images[best]!))) {
          best = candidate;
        }
      }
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
    while (_pixelBytes > pixelBudget || _images.length > entryLimit) {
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
    final completer = Completer<ui.Image>();
    _pending[key] = completer.future;
    // Even concurrent thumbnail requests decode sequentially to bound transient
    // decoded-image memory. The pending future includes insertion and trimming.
    _decodeQueue = _decodeQueue.then((_) async {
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
        completer.complete(image);
      } catch (error, stack) {
        if (error is! _ObsoleteImageRequest) {
          errors[key] = error.toString();
          if (!_disposed) notifyListeners();
        }
        completer.completeError(error, stack);
      } finally {
        _pending.remove(key);
      }
    });
    return completer.future;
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
        await initializePdf();
        checkCurrent();
        var document = _sourcePdfId == bg.assetId ? _sourcePdf : null;
        if (document == null) {
          if (_sourcePdf != null) {
            await _sourcePdf!.dispose();
            _sourcePdf = null;
            _sourcePdfId = null;
          }
          final data = await bytes(bg.assetId!);
          checkCurrent();
          document = await PdfDocument.openData(data);
          if (reuseSourcePdf) {
            _sourcePdf = document;
            _sourcePdfId = bg.assetId;
          }
        }
        try {
          checkCurrent();
          if (bg.sourcePage < 0 || bg.sourcePage >= document.pages.length) {
            throw const FormatException('PDF 原始页码无效');
          }
          final source = document.pages[bg.sourcePage];
          // Both axes matter when a source page has been stretched or cropped.
          final projectedWidth = page.width / bg.crop.width;
          final projectedHeight = page.height / bg.crop.height;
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
        } finally {
          if (!reuseSourcePdf) await document.dispose();
        }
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
    if (pin) {
      pinPages(
        [page],
        pixels: pixels,
        imageDemandsByAsset: imageDemandsByAsset,
      );
    }
    final generation = _pinGeneration;
    Object? firstError;
    Future<void> safely(Future<Object> Function() load) async {
      try {
        await load();
      } on _ObsoleteImageRequest {
        // The user moved away before this queued display decode began.
      } catch (error) {
        firstError ??= error;
      }
    }

    if (page.background.kind == BackgroundKind.markdown) {
      await safely(() => loadMarkdown(page));
    } else if (page.background.assetId != null &&
        (page.background.kind == BackgroundKind.pdf ||
            imageDemandsByAsset == null ||
            imageDemandsByAsset.containsKey(page.background.assetId))) {
      await safely(
        () => loadBackground(
          page,
          pixels: pixels,
          displayImageRequest: imageDemandsByAsset != null,
        ),
      );
    }
    for (final id
        in page.objects
            .where((o) => o.type == ObjectType.image)
            .map((o) => o.assetId)
            .whereType<String>()
            .toSet()) {
      if (pin && generation != _pinGeneration) break;
      if (imageDemandsByAsset != null && !imageDemandsByAsset.containsKey(id)) {
        continue;
      }
      await safely(
        () => loadImage(id, displayRequest: imageDemandsByAsset != null),
      );
    }
    if (firstError != null) throw firstError!;
  }

  Future<void> preparePages(
    List<NotePage> pages, {
    int pixels = 1600,
    Map<String, int>? pdfPixelsByPage,
    bool pin = true,
    Map<String, ImagePixelDemand>? imageDemandsByAsset,
  }) async {
    if (pin) {
      pinPages(
        pages,
        pixels: pixels,
        pdfPixelsByPage: pdfPixelsByPage,
        imageDemandsByAsset: imageDemandsByAsset,
      );
    }
    final generation = _pinGeneration;
    Object? firstError;
    // Rebalance cached pages before admitting new ones, without clearing the
    // images that the painter is currently using.
    final ordered = [...pages]
      ..sort((a, b) {
        bool ready(NotePage p) => _images.containsKey(
          backgroundKey(p, pixels: pdfPixelsByPage?[p.id] ?? pixels),
        );
        return (ready(b) ? 1 : 0) - (ready(a) ? 1 : 0);
      });
    for (final page in ordered) {
      if (_disposed || generation != _pinGeneration) break;
      try {
        await preparePage(
          page,
          pixels: pdfPixelsByPage?[page.id] ?? pixels,
          pin: false,
          imageDemandsByAsset: imageDemandsByAsset,
        );
      } catch (error) {
        firstError ??= error;
      }
    }
    if (firstError != null) throw firstError;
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
    final prepared = await prepareImageImport(data, filename);
    data = prepared.bytes;
    filename = prepared.filename;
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
    await initializePdf();
    final document = await PdfDocument.openData(await bytes(bg.assetId!));
    try {
      if (bg.sourcePage < 0 || bg.sourcePage >= document.pages.length) {
        throw const FormatException('PDF 页面映射损坏');
      }
      final source = document.pages[bg.sourcePage];
      final text = await source.loadText();
      if (text == null) return null;
      return pdfSearchTextForPage(
        sourceText: text,
        sourcePage: source,
        crop: bg.crop,
        paperSize: page.size,
      );
    } finally {
      await document.dispose();
    }
  }

  Future<List<({int page, String text})>> searchPdf(
    Notebook notebook,
    String query,
  ) async {
    if (query.trim().isEmpty) return [];
    await initializePdf();
    final results = <({int page, String text})>[];
    final documents = <String, PdfDocument>{};
    try {
      for (var i = 0; i < notebook.pages.length; i++) {
        final bg = notebook.pages[i].background;
        final assetId = bg.assetId;
        if (bg.kind != BackgroundKind.pdf || assetId == null) continue;
        final doc = documents[assetId] ??= await PdfDocument.openData(
          await bytes(assetId),
        );
        if (bg.sourcePage < 0 || bg.sourcePage >= doc.pages.length) {
          throw const FormatException('PDF 页面映射损坏');
        }
        final text =
            (await doc.pages[bg.sourcePage].loadText())?.fullText ?? '';
        final index = text.toLowerCase().indexOf(query.toLowerCase());
        if (index >= 0) {
          results.add((
            page: i,
            text: text.substring(
              math.max(0, index - 30),
              math.min(text.length, index + query.length + 80),
            ),
          ));
        }
      }
    } finally {
      for (final doc in documents.values) {
        await doc.dispose();
      }
    }
    return results;
  }

  @override
  void dispose() {
    _disposed = true;
    markdown.dispose();
    if (reuseSourcePdf) {
      _decodeQueue = _decodeQueue.then((_) async {
        await _sourcePdf?.dispose();
        _sourcePdf = null;
        _sourcePdfId = null;
      });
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

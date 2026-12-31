part of 'media_service.dart';

typedef _TileKey = ({
  String source,
  ui.Rect crop,
  int width,
  int height,
  int x,
  int y,
});
typedef _TileRequest = ({NotePage page, PdfTileRegion region});

/// Only the editor refines its on-screen preview. PDF reads share the existing
/// serial decoder and open document; a changed camera invalidates queued work.
class _PdfViewportCache extends ChangeNotifier {
  final images = <_TileKey, ({PdfTileRegion region, ui.Image image})>{};
  int bytes = 0;
  Map<_TileKey, _TileRequest>? _pending;
  Future<void>? _loading;

  void suspend() => _pending = null;

  void _remove(_TileKey key) {
    final tile = images.remove(key)!;
    bytes -= tile.region.bytes;
    tile.image.dispose();
  }

  void trim(int budget) {
    while (bytes > budget && images.isNotEmpty) {
      _remove(images.keys.last);
    }
  }

  void clear() {
    suspend();
    trim(0);
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }

  Future<void> prepare(
    MediaService media,
    Map<NotePage, ui.Rect> visible,
    double pixelScale,
  ) async {
    if (media._disposed || !media.reuseSourcePdf || media.preserveImagePixels) {
      return;
    }
    if (visible.isEmpty) {
      final repaint = images.isNotEmpty;
      clear();
      if (repaint) notifyListeners();
      return;
    }
    // These bytes are part of (not in addition to) the editor's pixel budget.
    // Prefer the paper taking up most of the display at page boundaries.
    final budget = math.min(40 * 1024 * 1024, media.pixelBudget ~/ 2);
    final area = visible.values.fold<double>(
      0,
      (sum, r) => sum + r.width * r.height,
    );
    final requests = <_TileKey, _TileRequest>{};
    for (final entry in visible.entries) {
      final page = entry.key;
      final rect = entry.value;
      if (rect.isEmpty ||
          page.background.kind != BackgroundKind.pdf ||
          page.background.assetId == null) {
        continue;
      }
      final crop = page.background.crop;
      final prefix = media._pdfPrefix(page, null);
      final regions = pdfViewportTiles(
        pageSize: page.sourceSize,
        crop: crop,
        visible: rect,
        pixelScale: pixelScale,
        byteBudget: (budget * rect.width * rect.height / area).floor(),
      );
      for (final r in regions) {
        requests[(
          source: prefix,
          crop: crop,
          width: r.fullWidth,
          height: r.fullHeight,
          x: r.x,
          y: r.y,
        )] = (
          page: page,
          region: r,
        );
      }
    }
    if (_pending != null &&
        setEquals(_pending!.keys.toSet(), requests.keys.toSet())) {
      return _loading;
    }
    _pending = requests;
    final obsolete = images.keys
        .where((key) => !requests.containsKey(key))
        .toList();
    for (final key in obsolete) {
      _remove(key);
    }
    try {
      await (_loading = _fill(media, requests, obsolete.isNotEmpty));
    } finally {
      if (identical(requests, _pending)) _pending = null;
    }
  }

  Future<void> _fill(
    MediaService media,
    Map<_TileKey, _TileRequest> requests,
    bool dirty,
  ) async {
    final batch = Stopwatch()..start();
    void checkCurrent() {
      if (!identical(requests, _pending)) throw _ObsoleteImageRequest();
    }

    for (final entry in requests.entries) {
      if (images.containsKey(entry.key)) continue;
      final (:page, :region) = entry.value;
      final tone = media._pdfLightness(page, null);
      try {
        await media._decodes.run(() async {
          checkCurrent();
          await media._withPdfPage(
            page.background,
            (source) async {
              checkCurrent();
              media._pdfRenderCount++;
              final raw = await source.renderForDisplay(
                fullWidth: region.fullWidth.toDouble(),
                fullHeight: region.fullHeight.toDouble(),
                x: region.x,
                y: region.y,
                width: region.width,
                height: region.height,
              );
              if (raw == null) return;
              ui.Image? image = raw;
              try {
                checkCurrent();
                image = await applyPdfLightness(raw, tone);
                if (!identical(image, raw)) raw.dispose();
                if (media.beforeCacheCommitForTesting case final hook?) {
                  await hook();
                }
                checkCurrent();
                images[entry.key] = (region: region, image: image);
                image = null;
                bytes += region.bytes;
                media._trim();
                dirty = true;
              } finally {
                image?.dispose();
              }
            },
            reuse: true,
            detail: true,
            checkCurrent: checkCurrent,
          );
        });
      } on _ObsoleteImageRequest {
        return;
      } catch (error) {
        // A preview is still usable. Retry the missing area on the next view.
        debugPrint('PDF 局部渲染失败：$error');
        break;
      }
      if (!identical(requests, _pending)) return;
      if (dirty && batch.elapsedMilliseconds >= 80) {
        notifyListeners();
        dirty = false;
        batch.reset();
      }
    }
    if (dirty && identical(requests, _pending)) notifyListeners();
  }

  void paint(ui.Canvas canvas, String prefix, ui.Rect crop) {
    final paint = ui.Paint()..filterQuality = ui.FilterQuality.low;
    for (final entry in images.entries) {
      if (entry.key.source != prefix || entry.key.crop != crop) continue;
      final (:region, :image) = entry.value;
      canvas.save();
      canvas.clipRect(region.clip, doAntiAlias: false);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        region.destination,
        paint,
      );
      canvas.restore();
    }
  }
}

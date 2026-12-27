import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

typedef InkRasterPreparation = Future<ui.Picture> Function(
  ui.Rect region,
  void Function(int microseconds) reportWorkSlice,
);

/// Transparent, ordered ink previews. Source models and exports stay vector.
class InkRasterCache extends ChangeNotifier {
  InkRasterCache({this.maxBytes = 32 * 1024 * 1024});

  final int maxBytes;
  final _entries = <Object, _InkRaster>{};
  // A cropped sharp image must not erase the broad preview that made a pinch
  // or pan responsive. At most one wider old image is retained per source.
  final _fallbacks = <Object, _InkRaster>{};
  final _changes = <Object, ChangeNotifier>{};
  final _owners = <Object, Object>{};
  final _peakPaperScale = <Object, double>{};
  final _queued = <Object, _RasterRequest>{};
  final _demands = <Object, _RasterRequest>{};
  final _visibility = <Object, Set<Object>>{};
  final _requestedByOwner = <Object, Set<Object>>{};
  final _visible = <Object>{};
  final _clock = Stopwatch()..start();
  Timer? _timer;
  final _active = <Object, _RasterRequest>{};
  int _lastStart = -8;
  int maxPrepareSliceMicros = 0, prepareSlices = 0;
  int maxRecordingSliceMicros = 0, recordingYields = 0;
  final vectorFallbackMicros = <Object, int>{};
  final vectorFallbackCalls = <Object, int>{};
  Map<Object, ({double scale, ui.Rect region, ui.Rect? fallback})>
  get rasterSnapshot => {
    for (final e in _entries.entries)
      e.key: (
        scale: e.value.scale,
        region: e.value.region,
        fallback: _fallbacks[e.key]?.region,
      ),
  };
  void recordVectorFallback(Object key, int microseconds) {
    vectorFallbackMicros[key] = (vectorFallbackMicros[key] ?? 0) + microseconds;
    vectorFallbackCalls[key] = (vectorFallbackCalls[key] ?? 0) + 1;
  }

  void _reportWorkSlice(int microseconds) {
    prepareSlices++;
    maxPrepareSliceMicros = math.max(maxPrepareSliceMicros, microseconds);
  }

  bool _disposed = false;
  int bytes = 0, builds = 0, hits = 0, failures = 0, reservedBytes = 0;
  int get entryCount => _entries.length;
  int get visibleDemandCount =>
      _demands.values.where((r) => !r.prefetch).length;
  int get unfinishedVisibleCount =>
      _demands.values.where((r) => !r.prefetch && !_satisfied(r)).length;
  int get pendingCount => _queued.length + _active.length;
  bool hasPendingFor(Object key) =>
      _queued.containsKey(key) || _active.containsKey(key);
  bool contains(Object key) => _entries.containsKey(key);
  double? pixelScaleFor(Object key) => _entries[key]?.scale;
  double? paperPixelScaleFor(Object key) => _peakPaperScale[key];
  int? generationFor(Object key) => _entries[key]?.generation;
  Listenable changesFor(Object key) =>
      _changes.putIfAbsent(key, ChangeNotifier.new);

  void retainVisible(Object owner, Set<Object> keys, {Set<Object>? requested}) {
    final wantedKeys = requested ?? keys;
    // Viewport density changes much more often than the set of visible strokes.
    // Demand updates below already handle those changes; rebuilding every
    // owner's union and retrying all old demands here just repeats that work.
    if (setEquals(_visibility[owner] ?? const <Object>{}, keys) &&
        setEquals(_requestedByOwner[owner] ?? const <Object>{}, wantedKeys)) {
      return;
    }
    if (keys.isEmpty) {
      _visibility.remove(owner);
    } else {
      _visibility[owner] = keys;
    }
    _visible
      ..clear()
      ..addAll(_visibility.values.expand((keys) => keys));
    if (wantedKeys.isEmpty) {
      _requestedByOwner.remove(owner);
    } else {
      _requestedByOwner[owner] = wantedKeys;
    }
    final wanted = _requestedByOwner.values.expand((keys) => keys).toSet();
    _queued.removeWhere((key, _) => !wanted.contains(key));
    _demands.removeWhere((key, _) => !wanted.contains(key));
    _retryDemands();
  }

  void _makeRoom(int cost, Object protected) {
    for (final key in _entries.keys.toList()) {
      if (cost <= maxBytes - bytes - reservedBytes) break;
      if (key != protected && !_visible.contains(key)) {
        final entry = _entries.remove(key)!;
        _drop(entry);
        final fallback = _fallbacks.remove(key);
        if (fallback != null) _drop(fallback);
      }
    }
    // Broad previews for visible sources stay alive through navigation. A
    // temporarily sharp crop must not make the following pan lose its base.
  }

  // Rotation is an outer transform: the transparent source pixels do not
  // change. Tiny singular-value rounding must not request another image.
  bool needsRaster(Object key, double pixelScale, double rotation) =>
      (_entries[key]?.scale ?? 0) * 1.01 < pixelScale;

  static double samplingDensity(double density, {required bool settled}) =>
      settled
      ? density
      : math.pow(2, (math.log(density) / math.ln2 * 2).floor() / 2).toDouble();

  bool needsVisibleRaster(
    Object key,
    double density, {
    required bool settled,
  }) =>
      (_entries[key]?.scale ?? 0) * (settled ? 1.01 : math.sqrt2 * 1.000001) <
          density ||
      (_entries[key]?.scale ?? 0) > density * 2;

  bool covers(Object key, ui.Rect visible) {
    final entry = _entries[key];
    return entry != null && _contains(entry.region, visible);
  }

  static bool _contains(ui.Rect outer, ui.Rect inner) =>
      inner.isEmpty ||
      (outer.left <= inner.left &&
          outer.top <= inner.top &&
          outer.right >= inner.right &&
          outer.bottom >= inner.bottom);

  bool paint(
    ui.Canvas canvas, {
    required Object key,
    required ui.Size size,
    ui.Offset origin = ui.Offset.zero,
    required double pixelScale,
    double? paperPixelScale,
    required double rotation,
    bool canRasterize = true,
    bool canCreateRaster = false,
    ui.Rect? viewport,
    bool refineDuringMotion = false,
    required void Function(ui.Canvas) draw,
    InkRasterPreparation? prepareVector,
  }) {
    final paperScale = paperPixelScale ?? pixelScale;
    if (_disposed ||
        !pixelScale.isFinite ||
        pixelScale <= 0 ||
        !paperScale.isFinite ||
        paperScale <= 0 ||
        size.isEmpty ||
        !size.width.isFinite ||
        !size.height.isFinite ||
        !origin.dx.isFinite ||
        !origin.dy.isFinite) {
      return false;
    }
    if (viewport != null) {
      return _paintVisible(
        canvas,
        key,
        size,
        origin,
        pixelScale,
        paperScale,
        viewport,
        canRasterize || canCreateRaster || refineDuringMotion,
        canRasterize,
        draw,
        prepareVector,
      );
    }
    var entry = _entries[key];
    if (entry == null ||
        (canRasterize && needsRaster(key, pixelScale, rotation))) {
      if (entry == null && !canRasterize && !canCreateRaster) return false;
      final region = _pixelRegion(ui.Offset.zero & size, origin, pixelScale);
      final width = (region.width * pixelScale).round();
      final height = (region.height * pixelScale).round();
      final cost = width * height * 8;
      if (width <= 4096 &&
          height <= 4096 &&
          cost <= maxBytes - bytes - reservedBytes + (entry?.bytes ?? 0)) {
        final recorder = ui.PictureRecorder();
        ui.Picture? picture;
        try {
          draw(
            ui.Canvas(recorder)
              ..scale(pixelScale)
              ..translate(-region.left, -region.top),
          );
          picture = recorder.endRecording();
          final image = picture.toImageSync(width, height);
          final next = _InkRaster(image, pixelScale, cost, region, paperScale);
          _replace(key, next);
          entry = next;
        } finally {
          if (recorder.isRecording) recorder.endRecording().dispose();
          picture?.dispose();
        }
      }
      // An oversized or unaffordable refinement never destroys a usable image.
      if (entry == null) return false;
    } else {
      hits++;
    }
    _drawImage(canvas, entry);
    return true;
  }

  static ui.Rect _pixelRegion(ui.Rect region, ui.Offset origin, double scale) =>
      ui.Rect.fromLTRB(
        ((region.left + origin.dx) * scale).floor() / scale - origin.dx,
        ((region.top + origin.dy) * scale).floor() / scale - origin.dy,
        ((region.right + origin.dx) * scale).ceil() / scale - origin.dx,
        ((region.bottom + origin.dy) * scale).ceil() / scale - origin.dy,
      );

  /// Refresh demand independently of repaint. A settled viewport must not lose
  /// its exact-density request just because an older first image is in flight.
  void requestVisible({
    required Object key,
    required ui.Size size,
    ui.Offset origin = ui.Offset.zero,
    required double pixelScale,
    required double paperPixelScale,
    required ui.Rect viewport,
    required bool settled,
    required void Function(ui.Canvas) draw,
    InkRasterPreparation? prepareVector,
    bool prefetch = false,
  }) {
    if (_disposed || size.isEmpty || pixelScale <= 0 || !pixelScale.isFinite) {
      return;
    }
    final bounds = ui.Offset.zero & size;
    final visible = viewport.intersect(bounds);
    if (visible.isEmpty || !visible.isFinite) return;
    final previous = _demands[key];
    final now = _clock.elapsedMilliseconds;
    var coverage = visible;
    var observedAt = now;
    if (!prefetch && !settled && previous != null && !previous.prefetch) {
      if (viewport == previous.view) {
        // Build and paint register the same input. Preserve the forecast instead
        // of erasing it on publication-driven repaints at a stationary pointer.
        coverage = previous.coverage.intersect(bounds);
        observedAt = previous.observedAt;
      } else if ((viewport.width - previous.view.width).abs() <
              viewport.width * .001 &&
          (viewport.height - previous.view.height).abs() <
              viewport.height * .001) {
        final elapsed = math.max(1, now - previous.observedAt);
        final velocity =
            (viewport.center - previous.view.center) / elapsed.toDouble();
        final limit = 256 / pixelScale;
        final ahead = ui.Offset(
          (velocity.dx * 80).clamp(-limit, limit),
          (velocity.dy * 80).clamp(-limit, limit),
        );
        final future = viewport.shift(ahead).intersect(bounds);
        if (!future.isEmpty) coverage = visible.expandToInclude(future);
      }
    }
    final scale = samplingDensity(pixelScale, settled: settled);
    // Demand ends at the ink bounds. Rounding it out to a new density's
    // pixel grid invents a missing edge even on a complete, sharper preview.
    // Fit and align the actual texture once in _fitRequest.
    final region = prefetch
        ? visible
        : coverage.inflate(96 / pixelScale).intersect(bounds);
    final owner = _owners.putIfAbsent(key, Object.new);
    final request = _RasterRequest(
      key,
      owner,
      region,
      scale,
      paperPixelScale * scale / pixelScale,
      draw,
      visible: visible,
      coverage: coverage,
      view: viewport,
      observedAt: observedAt,
      settled: settled,
      prefetch: prefetch,
      minimumScale: settled ? scale : pixelScale / math.sqrt2,
      origin: origin,
      prepareVector: prepareVector,
    );
    _demands[key] = request;
    if (_ready(request)) {
      _queued.remove(key);
      return;
    }
    final active = _active[key];
    if (active != null && _requestCovers(active, request)) return;
    // A blocked request waits for capacity changes instead of spinning timers.
    if (previous == null ||
        !previous.sameDemand(request) ||
        _queued.containsKey(key)) {
      _queued[key] = request;
      _schedule();
    }
  }

  static ui.Rect _refillThreshold(_RasterRequest request) {
    // Weighted sums can round a shared edge just outside the source.
    if (request.prefetch || request.coverage == request.region) {
      return request.coverage;
    }
    return ui.Rect.lerp(
      request.coverage,
      request.region,
      1 / 3,
    )!.intersect(request.region);
  }

  static bool _requestCovers(_RasterRequest a, _RasterRequest b) =>
      a.scale * 1.01 >= b.minimumScale &&
      _contains(a.region, _refillThreshold(b));

  bool _satisfied(_RasterRequest request) {
    final entry = _entries[request.key];
    return entry != null &&
        entry.scale * 1.01 >= request.minimumScale &&
        (request.prefetch || entry.scale <= request.scale * 2) &&
        _contains(entry.region, request.visible);
  }

  bool _ready(_RasterRequest request) =>
      _satisfied(request) &&
      _contains(_entries[request.key]!.region, _refillThreshold(request));

  void _retryDemands({Set<Object> excluded = const {}}) {
    if (_disposed) return;
    for (final request in _demands.values) {
      if (!request.prefetch &&
          !excluded.contains(request.key) &&
          !_ready(request) &&
          !_active.containsKey(request.key)) {
        _queued[request.key] = request;
      }
    }
    _schedule();
  }

  bool _paintVisible(
    ui.Canvas canvas,
    Object key,
    ui.Size size,
    ui.Offset origin,
    double density,
    double paperScale,
    ui.Rect viewport,
    bool mayRefine,
    bool settled,
    void Function(ui.Canvas) draw,
    InkRasterPreparation? prepareVector,
  ) {
    final bounds = ui.Offset.zero & size;
    final visible = viewport.intersect(bounds);
    if (visible.isEmpty || !visible.isFinite) return true;
    if (mayRefine) {
      requestVisible(
        key: key,
        size: size,
        origin: origin,
        pixelScale: density,
        paperPixelScale: paperScale,
        viewport: viewport,
        settled: settled,
        draw: draw,
        prepareVector: prepareVector,
      );
    }
    return _paintEntry(
      canvas,
      _entries[key],
      visible,
      bounds,
      draw,
      fallback: _fallbacks[key],
    );
  }

  double _urgency(_RasterRequest request) {
    if (request.prefetch) return -1000;
    final entry = _entries[request.key];
    if (entry == null) {
      final pixels =
          request.visible.width *
          request.visible.height *
          request.scale *
          request.scale;
      return 1000000 + math.min(900000, pixels);
    }
    if (!_contains(entry.region, request.visible)) return 100000;
    if (entry.scale > request.scale * 2) {
      return -1; // Reclaim oversampling last.
    }
    return request.scale / entry.scale + (request.settled ? 1 : 0);
  }

  _RasterRequest? _fitRequest(_RasterRequest request, int available) {
    if (available <= 0) return null;
    var region = request.region;
    var scale = request.scale;
    var width = (region.width * scale).round() + 4;
    var height = (region.height * scale).round() + 4;
    final limit = math.min(maxBytes ~/ 3, available);
    // Fit as much of the directional margin as capacity permits. Dropping the
    // whole margin at once makes each next pan frame expose an uncached strip
    // even when there is room for several frames of lookahead.
    bool fits(ui.Rect r) =>
        (r.width * scale).ceil() + 5 <= 4096 &&
        (r.height * scale).ceil() + 5 <= 4096 &&
        ((r.width * scale).ceil() + 5) * ((r.height * scale).ceil() + 5) * 8 <=
            limit;
    if (!fits(region)) {
      final visible = request.visible;
      if (fits(visible)) {
        var lo = 0.0, hi = 1.0;
        for (var i = 0; i < 14; i++) {
          final fraction = (lo + hi) / 2;
          if (fits(ui.Rect.lerp(visible, request.region, fraction)!)) {
            lo = fraction;
          } else {
            hi = fraction;
          }
        }
        region = ui.Rect.lerp(visible, request.region, lo)!;
      } else {
        region = visible;
      }
      width = (region.width * scale).ceil() + 4;
      height = (region.height * scale).ceil() + 4;
    }
    if (width * height * 8 > limit || width > 4096 || height > 4096) {
      scale *= math.min(
        .95 * math.sqrt(limit / (width * height * 8)),
        math.min(4095 / width, 4095 / height),
      );
    }
    if (scale <= 0 || !scale.isFinite) return null;
    region = _pixelRegion(region, request.origin, scale);
    final entry = _entries[request.key];
    final shrinking = entry != null && entry.scale > request.scale * 2;
    if (entry != null &&
        !shrinking &&
        entry.region.overlaps(request.visible) &&
        scale * math.sqrt2 * 1.01 < entry.scale) {
      return null;
    }
    if (entry != null &&
        !shrinking &&
        entry.scale * 1.01 >= scale &&
        _contains(entry.region, region)) {
      return null;
    }
    return _RasterRequest(
      request.key,
      request.owner,
      region,
      scale,
      request.paperScale * scale / request.scale,
      request.draw,
      visible: request.visible,
      coverage: request.coverage,
      view: request.view,
      observedAt: request.observedAt,
      settled: request.settled,
      prefetch: request.prefetch,
      minimumScale: request.minimumScale,
      origin: request.origin,
      prepareVector: request.prepareVector,
    );
  }

  static List<ui.Rect> _uncovered(ui.Rect region, ui.Rect cover) {
    final covered = region.intersect(cover);
    if (covered.isEmpty) return [region];
    return [
      ui.Rect.fromLTRB(region.left, region.top, region.right, covered.top),
      ui.Rect.fromLTRB(
        region.left,
        covered.bottom,
        region.right,
        region.bottom,
      ),
      ui.Rect.fromLTRB(region.left, covered.top, covered.left, covered.bottom),
      ui.Rect.fromLTRB(
        covered.right,
        covered.top,
        region.right,
        covered.bottom,
      ),
    ].where((r) => !r.isEmpty).toList();
  }

  void _paintGap(
    ui.Canvas canvas,
    ui.Rect region,
    _InkRaster? fallback,
    void Function(ui.Canvas) draw,
  ) {
    canvas.save();
    canvas.clipRect(region, doAntiAlias: false);
    if (fallback == null) {
      draw(canvas);
    } else {
      _drawImage(canvas, fallback);
      for (final gap in _uncovered(region, fallback.region)) {
        canvas.save();
        canvas.clipRect(gap, doAntiAlias: false);
        draw(canvas);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  bool _paintEntry(
    ui.Canvas canvas,
    _InkRaster? entry,
    ui.Rect visible,
    ui.Rect bounds,
    void Function(ui.Canvas) draw, {
    _InkRaster? fallback,
  }) {
    canvas.save();
    canvas.clipRect(bounds);
    if (entry == null) {
      _paintGap(canvas, visible, fallback, draw);
    } else {
      hits++;
      // Disjoint strips keep translucent ink single-painted and expose small
      // local clip bounds to material generation when neither bitmap covers it.
      for (final gap in _uncovered(visible, entry.region)) {
        _paintGap(canvas, gap, fallback, draw);
      }
      _drawImage(canvas, entry);
    }
    canvas.restore();
    return true;
  }

  static void _drawImage(ui.Canvas canvas, _InkRaster entry) {
    canvas.save();
    canvas.clipRect(entry.region, doAntiAlias: false);
    final core = ui.Rect.fromLTWH(
      (entry.region.left - entry.imageOrigin.dx) * entry.scale,
      (entry.region.top - entry.imageOrigin.dy) * entry.scale,
      entry.region.width * entry.scale,
      entry.region.height * entry.scale,
    );
    // Submit just this slot's quad, not a transformed full-atlas image for every
    // stroke. The gutter supplies filtering pixels without adjacent-slot bleed.
    canvas.drawImageRect(
      entry.image,
      core.inflate(entry.gutter.toDouble()),
      entry.region.inflate(entry.gutter / entry.scale),
      ui.Paint()
        ..isAntiAlias = false
        ..filterQuality = ui.FilterQuality.low,
    );
    canvas.restore();
  }

  void _schedule() {
    if (_disposed || _active.isNotEmpty || _timer != null || _queued.isEmpty) {
      return;
    }
    final delay = math.max(0, 8 - (_clock.elapsedMilliseconds - _lastStart));
    _timer = Timer(Duration(milliseconds: delay), () {
      _timer = null;
      unawaited(_buildNext());
    });
  }

  Future<void> _buildNext() async {
    if (_disposed || _queued.isEmpty) return;
    final requests = _queued.values.toList()
      ..sort((a, b) => _urgency(b).compareTo(_urgency(a)));
    final first = requests.first;
    final desiredCost =
        ((first.region.width * first.scale).round() + 4) *
        ((first.region.height * first.scale).round() + 4) *
        8;
    final reserve = maxBytes ~/ 10;
    _makeRoom(reserve + math.min(maxBytes ~/ 3, desiredCost), first.key);
    final slots = <(_RasterRequest, int, int, int)>[];
    var width = 0, height = 0;
    final available = maxBytes - reserve - bytes;
    for (final desired in requests) {
      if (_ready(desired)) {
        _queued.remove(desired.key);
        continue;
      }
      final request = _fitRequest(desired, available);
      if (request == null) {
        _queued.remove(desired.key);
        continue;
      }
      final w = (request.region.width * request.scale).round() + 4;
      final h = (request.region.height * request.scale).round() + 4;
      final nextWidth = math.max(width, w), nextHeight = height + h;
      final cost = nextWidth * nextHeight * 8;
      final batchLimit = math.max(1024 * 1024, w * h * 8);
      if (nextHeight > 4096 || cost > available || cost > batchLimit) {
        if (slots.isNotEmpty) break;
        _queued.remove(desired.key);
        continue;
      }
      slots.add((request, height, w, h));
      width = nextWidth;
      height = nextHeight;
      // Cached vectors are cheap to record but pencil tessellation still costs
      // raster time. Keep interactive GPU jobs small as well as yielding Dart.
      if (!first.settled &&
          request.prepareVector != null &&
          slots.length == 2) {
        break;
      }
      if (slots.length == 32) break;
    }
    if (slots.isEmpty) {
      _schedule();
      return;
    }
    for (final slot in slots) {
      _queued.remove(slot.$1.key);
      _active[slot.$1.key] = slot.$1;
    }
    _lastStart = _clock.elapsedMilliseconds;
    reservedBytes = width * height * 8;
    final recorder = ui.PictureRecorder();
    ui.Picture? picture;
    final recorded = <Object>{};
    final failed = <Object>{};
    bool currentOverlap(_RasterRequest request, _RasterRequest latest) =>
        request.region.overlaps(latest.visible);
    bool stillRelevant(_RasterRequest request) {
      final latest = _demands[request.key];
      if (_disposed ||
          !identical(_owners[request.key], request.owner) ||
          latest == null) {
        return false;
      }
      final preview = request.prefetch && !_entries.containsKey(request.key);
      return currentOverlap(request, latest) &&
          // Capacity fitting may lower the raster density well below the
          // original demand. Compare demand with demand when rejecting stale
          // jobs; otherwise a valid budget-fitted first image is discarded
          // before recording and the same unfulfillable job retries forever.
          (preview || request.minimumScale * 2 >= latest.minimumScale) &&
          (request.prefetch || request.scale <= latest.scale * 2) &&
          !_ready(latest);
    }

    bool preservesVisiblePixels(_RasterRequest request, _RasterRequest latest) {
      final old = _entries[request.key];
      if (old == null) return true;
      final needed = old.region.intersect(latest.visible);
      if (needed.isEmpty) return true;
      if (request.region.overlaps(needed) &&
          request.scale * math.sqrt2 * 1.01 < old.scale &&
          old.scale <= latest.scale * 2) {
        return false;
      }
      final fallback = _fallbacks[request.key];
      final retained =
          fallback != null && _contains(request.region, fallback.region)
          ? null
          : fallback;
      return _contains(request.region, needed) ||
          _keepOldPreview(old, request.region, retained);
    }

    try {
      final canvas = ui.Canvas(recorder);
      final slice = Stopwatch()..start();
      final batchLatency = Stopwatch()..start();
      for (final (request, top, w, h) in slots) {
        if (!stillRelevant(request)) continue;
        final padded = request.region.inflate(2 / request.scale);
        canvas.save();
        try {
          canvas.clipRect(
            ui.Rect.fromLTWH(0, top.toDouble(), w.toDouble(), h.toDouble()),
            doAntiAlias: false,
          );
          canvas.translate(0, top.toDouble());
          canvas.scale(request.scale);
          canvas.translate(-padded.left, -padded.top);
          canvas.clipRect(padded);
          final prepare = request.prepareVector;
          if (prepare == null) {
            request.draw(canvas);
          } else {
            final prepared = await prepare(padded, (microseconds) {
              _reportWorkSlice(microseconds);
              if (!stillRelevant(request)) throw const _RasterObsolete();
            });
            final stitch = Stopwatch()..start();
            try {
              if (!stillRelevant(request)) throw const _RasterObsolete();
              canvas.drawPicture(prepared);
            } finally {
              prepared.dispose();
              maxRecordingSliceMicros = math.max(
                maxRecordingSliceMicros,
                stitch.elapsedMicroseconds,
              );
            }
            // Preparation reports synchronous slices, not asynchronous waits.
            slice.reset();
          }
          recorded.add(request.key);
        } on _RasterObsolete {
          // The newest demand is already retained; do not waste the rest of
          // this batch on a crop that just moved offscreen or became obsolete.
        } catch (_) {
          failures++;
          failed.add(request.key);
        } finally {
          canvas.restore();
          // A cancelled preparation also awaited other event-loop work. Never
          // report that waiting time as synchronous Canvas recording time.
          if (request.prepareVector != null) slice.reset();
        }
        maxRecordingSliceMicros = math.max(
          maxRecordingSliceMicros,
          slice.elapsedMicroseconds,
        );
        if (slice.elapsedMicroseconds >= 2000) {
          recordingYields++;
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
        // Do not hold already prepared detail behind another long material job.
        if (request.prepareVector != null &&
            batchLatency.elapsedMicroseconds >= 6000) {
          break;
        }
      }
      if (recorded.isEmpty) return;
      picture = recorder.endRecording();
      var actualWidth = 0, actualHeight = 0;
      for (final (request, top, w, h) in slots) {
        if (recorded.contains(request.key)) {
          actualWidth = math.max(actualWidth, w);
          actualHeight = math.max(actualHeight, top + h);
        }
      }
      final image = await picture.toImage(actualWidth, actualHeight);
      reservedBytes = 0;
      final surface = _RasterSurface(image, actualWidth * actualHeight * 8);
      final published = <Object>[];
      for (final (request, top, _, _) in slots) {
        final latest = _demands[request.key];
        if (recorded.contains(request.key) &&
            !_disposed &&
            identical(_owners[request.key], request.owner) &&
            latest != null &&
            currentOverlap(request, latest) &&
            preservesVisiblePixels(request, latest) &&
            !_ready(latest)) {
          _replace(
            request.key,
            _InkRaster.onSurface(
              surface,
              request.scale,
              request.region,
              request.paperScale,
              request.region.topLeft -
                  ui.Offset(2 / request.scale, (top + 2) / request.scale),
            ),
          );
          if (!latest.prefetch) published.add(request.key);
        }
      }
      if (surface.references == 0) image.dispose();
      // All members own the surface before any callback can release an entry.
      for (final key in published) {
        _changes[key]?.notifyListeners();
      }
      if (!_disposed) notifyListeners();
    } catch (_) {
      failures++;
      failed.addAll(recorded);
      // Keep the last valid preview; vectors still cover any newly exposed ink.
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
      picture?.dispose();
      reservedBytes = 0;
      // A latency cutoff may leave admitted slots unrecorded. Nearby previews
      // are intentionally not globally retried, so return these original tasks
      // explicitly rather than silently losing them with the active batch.
      for (final (request, _, _, _) in slots) {
        if (!recorded.contains(request.key) &&
            !failed.contains(request.key) &&
            stillRelevant(request)) {
          _queued[request.key] = _demands[request.key]!;
        }
      }
      _active.clear();
      // Publication may have freed a large old surface. Retry demands at their
      // original target density, not a previously budget-degraded density.
      _retryDemands(excluded: failed);
      _schedule();
    }
  }

  void _drop(_InkRaster entry) {
    final surface = entry.surface;
    if (--surface.references == 0) {
      bytes -= surface.bytes;
      surface.image.dispose();
    }
  }

  static bool _keepOldPreview(
    _InkRaster old,
    ui.Rect next,
    _InkRaster? retained,
  ) =>
      old.region.width * old.region.height > next.width * next.height * 1.25 &&
      (retained == null || _contains(old.region, retained.region));

  void _replace(Object key, _InkRaster next) {
    final old = _entries[key];
    _entries[key] = next;
    if (next.surface.references++ == 0) bytes += next.surface.bytes;
    final fallback = _fallbacks[key];
    if (fallback != null && _contains(next.region, fallback.region)) {
      _fallbacks.remove(key);
      _drop(fallback);
    }
    final retained = _fallbacks[key];
    if (old != null && _keepOldPreview(old, next.region, retained)) {
      if (retained != null) _drop(retained);
      _fallbacks[key] = old;
    } else if (old != null) {
      _drop(old);
    }
    builds++;
    next.generation = builds;
    _peakPaperScale[key] = math.max(_peakPaperScale[key] ?? 0, next.paperScale);
  }

  void release(Object key) {
    final changes = _changes.remove(key);
    // A publication listener may release its own source. Finish that dispatch
    // before disposing its notifier; new owners receive a different notifier.
    if (changes != null) scheduleMicrotask(changes.dispose);
    _owners.remove(key);
    _peakPaperScale.remove(key);
    _queued.remove(key);
    _demands.remove(key);
    vectorFallbackMicros.remove(key);
    vectorFallbackCalls.remove(key);
    final previousBytes = bytes;
    final entry = _entries.remove(key);
    if (entry != null) _drop(entry);
    final fallback = _fallbacks.remove(key);
    if (fallback != null) _drop(fallback);
    // Native retained groups are composed of per-stroke raster leaves. Dropping
    // a group without pixels, or one member of a shared atlas, frees no capacity.
    // Retry blocked demands only when the last surface reference is released.
    if (bytes < previousBytes) _retryDemands();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _owners.clear();
    _peakPaperScale.clear();
    _queued.clear();
    _demands.clear();
    vectorFallbackMicros.clear();
    vectorFallbackCalls.clear();
    _visibility.clear();
    _requestedByOwner.clear();
    _visible.clear();
    for (final changes in _changes.values) {
      changes.dispose();
    }
    _changes.clear();
    for (final entry in _entries.values) {
      _drop(entry);
    }
    _entries.clear();
    for (final fallback in _fallbacks.values) {
      _drop(fallback);
    }
    _fallbacks.clear();
    bytes = 0;
    super.dispose();
  }
}

class _RasterSurface {
  _RasterSurface(this.image, this.bytes);
  final ui.Image image;
  final int bytes;
  int references = 0;
}

class _InkRaster {
  _InkRaster(
    ui.Image image,
    this.scale,
    int bytes,
    this.region,
    this.paperScale, {
    ui.Offset? imageOrigin,
  }) : surface = _RasterSurface(image, bytes),
       gutter = 0,
       imageOrigin = imageOrigin ?? region.topLeft;
  _InkRaster.onSurface(
    this.surface,
    this.scale,
    this.region,
    this.paperScale,
    this.imageOrigin,
  ) : gutter = 2;
  final _RasterSurface surface;
  final int gutter;
  ui.Image get image => surface.image;
  // Replacing one atlas member cannot reclaim a surface still used by others.
  int get bytes => surface.references == 1 ? surface.bytes : 0;
  final double scale, paperScale;
  final ui.Rect region;
  final ui.Offset imageOrigin;
  late final int generation;
}

class _RasterRequest {
  _RasterRequest(
    this.key,
    this.owner,
    this.region,
    this.scale,
    this.paperScale,
    this.draw, {
    required this.visible,
    required this.coverage,
    required this.view,
    required this.observedAt,
    required this.settled,
    required this.prefetch,
    required this.minimumScale,
    required this.origin,
    this.prepareVector,
  });
  final Object key, owner;
  final ui.Rect region;
  final double scale, paperScale;
  final void Function(ui.Canvas) draw;
  final ui.Rect visible, coverage, view;
  final int observedAt;
  final ui.Offset origin;
  final bool settled, prefetch;
  final double minimumScale;
  final InkRasterPreparation? prepareVector;
  bool sameDemand(_RasterRequest other) =>
      region == other.region &&
      visible == other.visible &&
      coverage == other.coverage &&
      scale == other.scale &&
      minimumScale == other.minimumScale &&
      settled == other.settled &&
      prefetch == other.prefetch;
}

class _RasterObsolete implements Exception {
  const _RasterObsolete();
}

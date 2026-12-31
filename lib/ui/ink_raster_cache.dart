import 'dart:async';
import 'dart:collection';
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
  // A slot is the lifetime of one immutable source. A late image still
  // points to the retired slot, never to a new use of the same object key.
  final _slots = <Object, _RasterSlot>{};
  int _sequence = 0;
  _RasterSlot _slot(Object key) =>
      _slots.putIfAbsent(key, () => _RasterSlot(key, ++_sequence));

  final _views = <Object, ({Set<Object> visible, Set<Object> wanted})>{};
  final _queue = SplayTreeSet<_RasterSlot>((a, b) {
    final byPriority = b.priority.compareTo(a.priority);
    return byPriority != 0 ? byPriority : a.order.compareTo(b.order);
  });
  final _blocked = <_RasterSlot>{};
  int _activeCount = 0;
  final _clock = Stopwatch()..start();
  Timer? _timer;
  int _lastStart = -8;
  int maxPrepareSliceMicros = 0, prepareSlices = 0;
  int maxRecordingSliceMicros = 0, recordingYields = 0;
  Map<Object, int> get vectorFallbackMicros => {
    for (final slot in _slots.values)
      if (slot.fallbackCalls > 0) slot.key: slot.fallbackMicros,
  };
  Map<Object, int> get vectorFallbackCalls => {
    for (final slot in _slots.values)
      if (slot.fallbackCalls > 0) slot.key: slot.fallbackCalls,
  };
  Map<Object, ({double scale, ui.Rect region, ui.Rect? fallback})>
  get rasterSnapshot => {
    for (final slot in _slots.values)
      if (slot.image case final image?)
        slot.key: (
          scale: image.scale,
          region: image.region,
          fallback: slot.preview?.region,
        ),
  };
  void recordVectorFallback(Object key, int microseconds) {
    if (_disposed) return;
    final slot = _slots[key];
    if (slot == null) return;
    slot.fallbackMicros += microseconds;
    slot.fallbackCalls++;
  }

  void _reportWorkSlice(int microseconds) {
    prepareSlices++;
    maxPrepareSliceMicros = math.max(maxPrepareSliceMicros, microseconds);
  }

  bool _disposed = false;
  int bytes = 0, builds = 0, hits = 0, failures = 0, reservedBytes = 0;
  int get entryCount =>
      _slots.values.where((slot) => slot.image != null).length;
  Iterable<_RasterRequest> get _visibleDemands => _slots.values
      .map((slot) => slot.demand)
      .whereType<_RasterRequest>()
      .where((request) => !request.prefetch);
  int get visibleDemandCount => _visibleDemands.length;
  int get unfinishedVisibleCount =>
      _visibleDemands.where((request) => !_satisfied(request)).length;
  int get pendingCount => _queue.length + _activeCount;
  bool hasPendingFor(Object key) {
    final slot = _slots[key];
    return slot != null && (slot.active != null || _queue.contains(slot));
  }

  bool contains(Object key) => _slots[key]?.image != null;
  double? pixelScaleFor(Object key) => _slots[key]?.image?.scale;
  double? paperPixelScaleFor(Object key) => _slots[key]?.peakPaperScale;
  int? generationFor(Object key) => _slots[key]?.image?.generation;
  Listenable changesFor(Object key) => _slot(key).changes ??= ChangeNotifier();

  // The page hands off its sets. While it only appends to an unchanged
  // viewport, already admitted strokes cannot leave or become prefetches.
  void retainVisible(
    Object owner,
    Set<Object> keys, {
    Set<Object>? requested,
    bool append = false,
  }) {
    final wanted = requested ?? keys;
    final previous = _views[owner];
    if (append && previous != null) {
      previous.visible.addAll(keys);
      previous.wanted.addAll(wanted);
      return;
    }
    if (setEquals(previous?.visible, keys) &&
        setEquals(previous?.wanted, wanted)) {
      return;
    }
    if (wanted.isEmpty && keys.isEmpty) {
      _views.remove(owner);
    } else {
      _views[owner] = (visible: keys, wanted: wanted);
    }
    for (final key in previous?.wanted ?? const <Object>{}) {
      if (!wanted.contains(key) &&
          !_views.values.any((v) => v.wanted.contains(key))) {
        final slot = _slots[key];
        if (slot != null) _withdraw(slot);
      }
    }
    _resumeBlocked();
  }

  void _withdraw(_RasterSlot slot) {
    _queue.remove(slot);
    _blocked.remove(slot);
    slot.demand = null;
  }

  void _makeRoom(int cost, Object protected) {
    if (cost <= maxBytes - bytes - reservedBytes) return;
    for (final slot in _slots.values) {
      if (slot.key != protected &&
          slot.image != null &&
          !_views.values.any((view) => view.visible.contains(slot.key))) {
        _discardPixels(slot);
        if (cost <= maxBytes - bytes - reservedBytes) return;
      }
    }
  }

  static double samplingDensity(double density, {required bool settled}) =>
      settled
      ? density
      : math.pow(2, (math.log(density) / math.ln2 * 2).floor() / 2).toDouble();

  bool needsVisibleRaster(
    Object key,
    double density, {
    required bool settled,
  }) =>
      (_slots[key]?.image?.scale ?? 0) *
              (settled ? 1.01 : math.sqrt2 * 1.000001) <
          density ||
      (_slots[key]?.image?.scale ?? 0) > density * 2;

  // For a complete, stationary source the next camera position has nothing
  // to predict. Don't replace a fulfilled request with two new paint closures.
  bool hasCompleteRaster(
    Object key,
    ui.Size size,
    double scale, {
    required bool settled,
  }) {
    final slot = _slots[key];
    final image = slot?.image;
    if (slot == null ||
        image == null ||
        slot.active != null ||
        slot.demand?.prefetch != false ||
        _queue.contains(slot)) {
      return false;
    }
    final minimum = settled ? scale : scale / math.sqrt2;
    return image.scale * 1.01 >= minimum &&
        image.scale <= samplingDensity(scale, settled: settled) * 2 &&
        _contains(image.region, ui.Offset.zero & size);
  }

  bool covers(Object key, ui.Rect visible) {
    final entry = _slots[key]?.image;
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
    final bounds = ui.Offset.zero & size;
    final visible = viewport?.intersect(bounds) ?? bounds;
    if (visible.isEmpty || !visible.isFinite) return true;
    if (canRasterize || refineDuringMotion) {
      requestVisible(
        key: key,
        size: size,
        origin: origin,
        pixelScale: pixelScale,
        paperPixelScale: paperScale,
        viewport: viewport ?? bounds,
        settled: canRasterize,
        draw: draw,
        prepareVector: prepareVector,
      );
    }
    return _paintEntry(
      canvas,
      _slots[key]?.image,
      visible,
      bounds,
      draw,
      fallback: _slots[key]?.preview,
    );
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
    final slot = _slot(key);
    final previous = slot.demand;
    final now = _clock.elapsedMilliseconds;
    var coverage = visible;
    var observedAt = now;
    if (!prefetch && !settled && previous != null && !previous.prefetch) {
      if (viewport == previous.view) {
        // Repeated requests at a stationary pointer keep the last forecast.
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
    final request = _RasterRequest(
      slot,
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
    if (previous != null &&
        previous.sameDemand(request) &&
        (slot.image != null ||
            slot.active != null ||
            _blocked.contains(slot) ||
            _queue.contains(slot))) {
      return;
    }
    slot.demand = request;
    _blocked.remove(slot);
    _enqueue(slot);
    _schedule();
  }

  // Prioritize a demand only when it changes. Publishing an atlas should
  // never sort every remaining stroke or scan a page of completed requests.
  void _enqueue(_RasterSlot slot) {
    _queue.remove(slot);
    final request = slot.demand;
    if (request == null) return;
    if (_ready(request)) {
      // The demand can outlive hundreds of later edits. Its callbacks capture
      // the painter and the entire page revision that requested the image.
      request.draw = null;
      request.prepareVector = null;
      return;
    }
    if (slot.active case final active? when _requestCovers(active, request)) {
      return;
    }
    slot.priority = _urgency(request);
    _queue.add(slot);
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
    final entry = request.slot.image;
    return entry != null &&
        entry.scale * 1.01 >= request.minimumScale &&
        (request.prefetch || entry.scale <= request.scale * 2) &&
        _contains(entry.region, request.visible);
  }

  bool _ready(_RasterRequest request) =>
      _satisfied(request) &&
      _contains(request.slot.image!.region, _refillThreshold(request));

  void _resumeBlocked() {
    if (_disposed || _blocked.isEmpty) return;
    for (final slot in _blocked) {
      _enqueue(slot);
    }
    _blocked.clear();
    _schedule();
  }

  double _urgency(_RasterRequest request) {
    if (request.prefetch) return -1000;
    final entry = request.slot.image;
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
    final entry = request.slot.image;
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
      request.slot,
      region,
      scale,
      request.paperScale * scale / request.scale,
      request.draw!,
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
    if (_disposed || _activeCount != 0 || _timer != null || _queue.isEmpty) {
      return;
    }
    final delay = math.max(0, 8 - (_clock.elapsedMilliseconds - _lastStart));
    _timer = Timer(Duration(milliseconds: delay), () {
      _timer = null;
      unawaited(_buildNext());
    });
  }

  Future<void> _buildNext() async {
    if (_disposed || _queue.isEmpty) return;
    final first = _queue.first.demand!;
    final desiredCost =
        ((first.region.width * first.scale).round() + 4) *
        ((first.region.height * first.scale).round() + 4) *
        8;
    final reserve = maxBytes ~/ 10;
    _makeRoom(reserve + math.min(maxBytes ~/ 3, desiredCost), first.key);
    final slots = <(_RasterRequest, int, int, int)>[];
    var width = 0, height = 0;
    final bytesBeforeBatch = bytes;
    final available = maxBytes - reserve - bytesBeforeBatch;
    while (_queue.isNotEmpty) {
      final slot = _queue.first;
      final desired = slot.demand!;
      final request = _fitRequest(desired, available);
      if (request == null) {
        _queue.remove(slot);
        if (!desired.prefetch) _blocked.add(slot);
        continue;
      }
      final w = (request.region.width * request.scale).round() + 4;
      final h = (request.region.height * request.scale).round() + 4;
      final nextWidth = math.max(width, w), nextHeight = height + h;
      final cost = nextWidth * nextHeight * 8;
      final batchLimit = math.max(1024 * 1024, w * h * 8);
      if (nextHeight > 4096 || cost > available || cost > batchLimit) {
        if (slots.isNotEmpty) break;
        _queue.remove(slot);
        if (!desired.prefetch) _blocked.add(slot);
        continue;
      }
      _queue.remove(slot);
      slot.active = request;
      slots.add((request, height, w, h));
      width = nextWidth;
      height = nextHeight;
      // Cap interactive work by surface area. Two tiny handwriting strokes
      // should not consume the same 8 ms dispatch interval as two large crops.
      if (!first.settled &&
          request.prepareVector != null &&
          slots.length >= 2 &&
          cost >= 64 * 1024) {
        break;
      }
      if (slots.length == 32) break;
    }
    if (slots.isEmpty) {
      _schedule();
      return;
    }
    _activeCount = slots.length;
    _lastStart = _clock.elapsedMilliseconds;
    reservedBytes = width * height * 8;
    final recorder = ui.PictureRecorder();
    ui.Picture? picture;
    final recorded = <_RasterSlot>{};
    final failed = <_RasterSlot>{};
    bool stillRelevant(_RasterRequest request) {
      final latest = request.slot.demand;
      if (_disposed || latest == null) return false;
      final preview = request.prefetch && request.slot.image == null;
      return request.region.overlaps(latest.visible) &&
          // Capacity fitting may lower the raster density well below the
          // original demand. Compare demand with demand when rejecting stale
          // jobs; otherwise a valid budget-fitted first image is discarded
          // before recording and the same unfulfillable job retries forever.
          (preview || request.minimumScale * 2 >= latest.minimumScale) &&
          (request.prefetch || request.scale <= latest.scale * 2) &&
          !_ready(latest);
    }

    bool preservesVisiblePixels(_RasterRequest request, _RasterRequest latest) {
      final old = request.slot.image;
      if (old == null) return true;
      final needed = old.region.intersect(latest.visible);
      if (needed.isEmpty) return true;
      if (request.region.overlaps(needed) &&
          request.scale * math.sqrt2 * 1.01 < old.scale &&
          old.scale <= latest.scale * 2) {
        return false;
      }
      final fallback = request.slot.preview;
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
            request.draw!(canvas);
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
          recorded.add(request.slot);
        } on _RasterObsolete {
          // The newest demand is already retained; do not waste the rest of
          // this batch on a crop that just moved offscreen or became obsolete.
        } catch (_) {
          failures++;
          failed.add(request.slot);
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
        if (recorded.contains(request.slot)) {
          actualWidth = math.max(actualWidth, w);
          actualHeight = math.max(actualHeight, top + h);
        }
      }
      final image = await picture.toImage(actualWidth, actualHeight);
      reservedBytes = 0;
      final surface = _RasterSurface(image, actualWidth * actualHeight * 8);
      final published = <_RasterSlot>[];
      for (final (request, top, _, _) in slots) {
        final latest = request.slot.demand;
        if (recorded.contains(request.slot) &&
            !_disposed &&
            latest != null &&
            request.region.overlaps(latest.visible) &&
            preservesVisiblePixels(request, latest) &&
            !_ready(latest)) {
          _replace(
            request.slot,
            _InkRaster.onSurface(
              surface,
              request.scale,
              request.region,
              request.paperScale,
              request.region.topLeft -
                  ui.Offset(2 / request.scale, (top + 2) / request.scale),
            ),
          );
          if (!latest.prefetch) published.add(request.slot);
        }
      }
      if (surface.references == 0) image.dispose();
      // All members own the surface before any callback can release an entry.
      for (final slot in published) {
        slot.changes?.notifyListeners();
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
      _activeCount = 0;
      for (final (request, _, _, _) in slots) {
        final slot = request.slot;
        slot.active = null;
        final latest = slot.demand;
        if (latest == null || failed.contains(request.slot)) continue;
        // Refresh only this batch: a newer viewport can supersede an active
        // request, and a cooperative yield can leave atlas members undrawn.
        if (!latest.prefetch || !recorded.contains(request.slot)) {
          _enqueue(slot);
        }
      }
      if (bytes < bytesBeforeBatch) _resumeBlocked();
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

  void _replace(_RasterSlot slot, _InkRaster next) {
    final old = slot.image;
    slot.image = next;
    if (next.surface.references++ == 0) bytes += next.surface.bytes;
    if (slot.preview case final fallback?
        when _contains(next.region, fallback.region)) {
      _drop(fallback);
      slot.preview = null;
    }
    if (old != null && _keepOldPreview(old, next.region, slot.preview)) {
      if (slot.preview case final preview?) _drop(preview);
      slot.preview = old;
    } else if (old != null) {
      _drop(old);
    }
    next.generation = ++builds;
    slot.peakPaperScale = math.max(slot.peakPaperScale ?? 0, next.paperScale);
  }

  void _discardPixels(_RasterSlot slot) {
    if (slot.image case final image?) _drop(image);
    if (slot.preview case final preview?) _drop(preview);
    slot.image = slot.preview = null;
  }

  void release(Object key) {
    final slot = _slots.remove(key);
    if (slot == null) return;
    _withdraw(slot);
    if (slot.changes case final changes?) {
      // A listener may release its own source during publication.
      slot.changes = null;
      scheduleMicrotask(changes.dispose);
    }
    final previousBytes = bytes;
    _discardPixels(slot);
    if (bytes < previousBytes) _resumeBlocked();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _queue.clear();
    _blocked.clear();
    _views.clear();
    for (final slot in _slots.values) {
      slot.demand = null;
      slot.changes?.dispose();
      _discardPixels(slot);
    }
    _slots.clear();
    super.dispose();
  }
}

class _RasterSlot {
  _RasterSlot(this.key, this.order);
  final Object key;
  final int order;
  double priority = 0;
  double? peakPaperScale;
  ChangeNotifier? changes;
  _RasterRequest? demand, active;
  _InkRaster? image, preview;
  int fallbackCalls = 0, fallbackMicros = 0;
}

class _RasterSurface {
  _RasterSurface(this.image, this.bytes);
  final ui.Image image;
  final int bytes;
  int references = 0;
}

class _InkRaster {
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
  final double scale, paperScale;
  final ui.Rect region;
  final ui.Offset imageOrigin;
  late final int generation;
}

class _RasterRequest {
  _RasterRequest(
    this.slot,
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
  final _RasterSlot slot;
  Object get key => slot.key;
  final ui.Rect region;
  final double scale, paperScale;
  void Function(ui.Canvas)? draw;
  final ui.Rect visible, coverage, view;
  final int observedAt;
  final ui.Offset origin;
  final bool settled, prefetch;
  final double minimumScale;
  InkRasterPreparation? prepareVector;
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

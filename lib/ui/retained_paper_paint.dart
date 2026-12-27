import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/geometry.dart';
import '../core/ink_batch_cache.dart';
import '../core/ink.dart' show inkSelectionBounds;
import '../core/models.dart';
import 'note_painter.dart';
import 'ink_raster_cache.dart';

/// Editing-paper composition. Export and thumbnail callers keep NotePainter.
/// Runs retain vector commands and, on native editing canvases, raster images.
class RetainedPaperPaint extends StatefulWidget {
  const RetainedPaperPaint({
    super.key,
    required this.painter,
    this.maxRuns = 128,
    this.chunkSize = 32,
    this.rasterCache,
    this.pixelScale = 1,
    this.rotation = 0,
    this.canRasterize = true,
    this.allowReplacementRaster = false,
    this.rasterViewport,
    this.refineDuringMotion = false,
  }) : assert(maxRuns > 0),
       assert(chunkSize > 0);

  final NotePainter painter;
  final int maxRuns, chunkSize;
  final InkRasterCache? rasterCache;
  final double pixelScale, rotation;
  final bool canRasterize;

  /// Content is committed, even if viewport refinement is still deferred.
  final bool allowReplacementRaster;
  final Rect? rasterViewport;
  final bool refineDuringMotion;

  @override
  RetainedPaperPaintState createState() => RetainedPaperPaintState();
}

class RetainedPaperPaintState extends State<RetainedPaperPaint> {
  final _sources = <String, NoteObject>{};
  Map<(String, String, int), _PaperRun> _runs = {};
  // Native pixels belong to immutable strokes, not transient selection groups.
  // Grouping still bounds render objects; splitting a selection reuses pixels.
  final _leaves = Map<NoteObject, _PaperRun>.identity();
  Set<String> _visibleInk = {};
  NotePainter? _background;
  NotePainter? _previous;
  List<(_RunPaint, _RunTransform)> _paintedRuns = const [];
  RetainedPaperPaint? _groupingInputs;
  List<_RunDraft> _packedFrames = const [];

  /// Retain the displayed source commands, including their current raster
  /// handles, before an edit replaces the live runs. No new pixel surface is
  /// needed for the short damage-region crossfade.
  ui.Picture? captureBeforeEdit(NotePage expected, Rect region) {
    if (!identical(_previous?.page, expected)) return null;
    final recorder = ui.PictureRecorder();
    try {
      final canvas = Canvas(recorder)..clipRect(region);
      if (widget.painter.backgroundEnabled) {
        _background?.paintBackground(canvas);
      }
      for (final (paint, transform) in _paintedRuns) {
        final bounds = paint.bounds;
        final visibleBounds = transform.boundsInPage(bounds);
        if (!visibleBounds.overlaps(region)) continue;
        canvas.save();
        canvas.translate(
          bounds.left + (transform.isTranslation ? transform.tx : 0),
          bounds.top + (transform.isTranslation ? transform.ty : 0),
        );
        if (!transform.isTranslation) {
          canvas.transform(transform.relativeTo(bounds.topLeft).storage);
        }
        paint.paint(canvas, bounds.size);
        canvas.restore();
      }
      return recorder.endRecording();
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
    }
  }

  @override
  void didUpdateWidget(RetainedPaperPaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rasterCache != widget.rasterCache) {
      oldWidget.rasterCache?.retainVisible(this, {});
      for (final run in [..._runs.values, ..._leaves.values]) {
        oldWidget.rasterCache?.release(run);
      }
    }
  }

  @override
  void dispose() {
    widget.rasterCache?.retainVisible(this, {});
    for (final run in [..._runs.values, ..._leaves.values]) {
      widget.rasterCache?.release(run);
    }
    super.dispose();
  }

  bool _sameLocalContent(NoteObject before, NoteObject after) {
    if (before.id != after.id ||
        before.type != after.type ||
        before.width != after.width ||
        before.height != after.height ||
        before.scaleX == 0 ||
        before.scaleY == 0) {
      return false;
    }
    if (before.type == ObjectType.ink) {
      return before.hasSameInkAppearance(after);
    }
    return before.opacity == after.opacity &&
        before.color == after.color &&
        before.strokeWidth == after.strokeWidth &&
        switch (before.type) {
          ObjectType.image =>
            before.assetId == after.assetId &&
                before.crop == after.crop &&
                before.imageBorder == after.imageBorder,
          ObjectType.text =>
            before.text == after.text &&
                before.fontSize == after.fontSize &&
                before.fontFamily == after.fontFamily &&
                before.bold == after.bold &&
                before.textAlign == after.textAlign,
          ObjectType.shape =>
            before.shape == after.shape && before.fillColor == after.fillColor,
          ObjectType.ink => false,
        };
  }

  bool _samePaper(NotePainter a, NotePainter b) =>
      a.page.id == b.page.id &&
      a.page.size == b.page.size &&
      a.page.background == b.page.background &&
      a.media == b.media &&
      a.inkCache == b.inkCache &&
      a.allowBackgroundPreview == b.allowBackgroundPreview &&
      a.backgroundEnabled == b.backgroundEnabled &&
      a.showMissing == b.showMissing &&
      a.appearance.theme == b.appearance.theme &&
      a.appearance.adaptInkLightness == b.appearance.adaptInkLightness &&
      a.appearance.adjustPdfBackground == b.appearance.adjustPdfBackground;

  void _warmPage(NotePainter painter, List<_RunDraft> frames) {
    // Native viewport jobs prepare their own clipped material cooperatively.
    // A scroll/zoom must not synchronously warm whole-page pencil Pictures.
    if (widget.rasterCache != null && widget.rasterViewport != null) return;
    // Admission and pruning see the whole page, never a run subset. Do not
    // redraw unchanged overflow into a discarded whole-page display list.
    if (frames.every((frame) => frame.transform.isIdentity)) {
      painter.prepareInkCache();
      return;
    }
    // Retained runs paint immutable source frames, not the objects' moving
    // document frames. Preparing the latter re-records every rotated stroke
    // whenever visibility changes during a large selection transform.
    NotePainter(
      page: painter.page.copyWith(
        objects: [for (final frame in frames) ...frame.sources],
      ),
      media: painter.media,
      inkCache: painter.inkCache,
      appearance: painter.appearance,
    ).prepareInkCache();
  }

  @override
  Widget build(BuildContext context) {
    final painter = widget.painter, page = painter.page;
    final previous = _previous;
    final paperChanged = previous == null || !_samePaper(previous, painter);
    if (paperChanged) {
      _sources.clear();
      for (final run in [..._runs.values, ..._leaves.values]) {
        widget.rasterCache?.release(run);
      }
      _runs.clear();
      _leaves.clear();
    }
    // Source decode demand belongs to the paper background, not ink identity.
    // Procedural paper never reads it; retain its commands across zoom buckets.
    if (paperChanged ||
        (page.background.kind.hasSource &&
            previous.pdfPixels != painter.pdfPixels)) {
      _background = NotePainter(
        page: page.copyWith(objects: const []),
        media: painter.media,
        appearance: painter.appearance,
        backgroundEnabled: painter.backgroundEnabled,
        pdfPixels: painter.pdfPixels,
        allowBackgroundPreview: painter.allowBackgroundPreview,
        showMissing: painter.showMissing,
      );
    }

    final grouped = _groupingInputs;
    // NotePage freezes its object list and NoteObject freezes its samples.
    // Identity of each ordered object therefore includes edits, transforms and
    // temporary removal from the painting page. Viewport culling and grouping
    // limits remain independent inputs; raster density is refreshed below.
    final reuseGrouping =
        !paperChanged &&
        grouped != null &&
        grouped.rasterCache == widget.rasterCache &&
        grouped.maxRuns == widget.maxRuns &&
        grouped.chunkSize == widget.chunkSize &&
        grouped.painter.inkViewport == painter.inkViewport &&
        listEquals(grouped.painter.page.objects, page.objects);
    var sourceChanged = false, visibilityChanged = false;
    final replacedInk = <String>{};
    var packed = _packedFrames;
    if (!reuseGrouping) {
      sourceChanged = paperChanged;
      final visibleInk = <String>{}, live = <String>{};
      final frames = <_RunDraft>[];
      for (final object in page.objects) {
        final ink = object.type == ObjectType.ink;
        live.add(object.id);
        var source = _sources[object.id];
        if (source == null || !_sameLocalContent(source, object)) {
          if (ink && source != null) replacedInk.add(object.id);
          source = object;
          _sources[object.id] = source;
          sourceChanged = true;
        }
        if (ink && painter.inkCache != null && painter.inkViewport != null) {
          final viewport = painter.inkViewport!,
              bounds = inkPaintBounds(object);
          if (object.points.isEmpty ||
              viewport.isEmpty ||
              (bounds.isFinite && !bounds.overlaps(viewport))) {
            continue;
          }
        }
        if (ink) visibleInk.add(object.id);
        final transform = _RunTransform.between(source, object);
        final tail = frames.lastOrNull;
        if (tail != null &&
            tail.ink == ink &&
            tail.transform.matches(source, object, transform) &&
            tail.sources.length < widget.chunkSize) {
          tail.sources.add(source);
          tail.current.add(object);
        } else {
          frames.add(_RunDraft(ink, transform, [source], [object]));
        }
      }
      // Deletion can leave every surviving source unchanged. It must still
      // prune page-local Pictures and reject late geometry for removed ink.
      if (_sources.length != live.length) {
        sourceChanged = true;
        _sources.removeWhere((id, _) => !live.contains(id));
      }
      if (sourceChanged) {
        painter.inkCache?.retainPage(page.id, _sources.values);
      }
      visibilityChanged = !setEquals(visibleInk, _visibleInk);
      if (sourceChanged ||
          visibilityChanged ||
          previous?.inkViewport != painter.inkViewport) {
        _warmPage(painter, frames);
      }
      _visibleInk = visibleInk;

      // Bound render-object count without throwing away immutable source frames.
      // Interleaved selection transforms stay ordered inside a composite group.
      packed = <_RunDraft>[];
      final stride = math.max(1, (frames.length / widget.maxRuns).ceil());
      for (var i = 0; i < frames.length; i += stride) {
        if (stride == 1) {
          packed.add(frames[i]);
        } else {
          final group = frames.skip(i).take(stride).toList();
          final first = group.first;
          final compatible = group.every(
            (frame) =>
                frame.ink == first.ink &&
                frame.matchesTransform(first.transform),
          );
          final current = [for (final frame in group) ...frame.current];
          packed.add(
            compatible
                ? _RunDraft(first.ink, first.transform, [
                    for (final frame in group) ...frame.sources,
                  ], current)
                : _RunDraft(
                    false,
                    _RunTransform.identity,
                    [for (final frame in group) ...frame.sources],
                    current,
                    subframes: group,
                  ),
          );
        }
      }

      _packedFrames = packed;
      _groupingInputs = widget;
    }
    _previous = painter;

    final nextRuns = <(String, String, int), _PaperRun>{};
    // A changed run keeps at least its sources' displayed resolution. In
    // particular, splitting a run after a zoom-out must not silently replace
    // its retained image with a lower-resolution vector or raster frame.
    final previousScales = <_PaperRun, ({double source, double paper})>{};
    final replacementRegions = <(Rect, double)>[];
    if (!reuseGrouping) {
      for (final run in [..._runs.values, ..._leaves.values]) {
        final paperScale = widget.rasterCache?.paperPixelScaleFor(run);
        final scale = widget.rasterCache?.pixelScaleFor(run) ?? paperScale;
        if (scale != null && paperScale != null) {
          previousScales[run] = (source: scale, paper: paperScale);
        }
      }
      // Partial cuts replace the source objects and rebase their local points.
      // Keep their displayed paper resolution even when no object identity
      // survives. The cache records this separately from the source's affine
      // resolution, so a previously enlarged or shrunk selection cannot inflate
      // the replacement groups' paper resolution.
      if (widget.allowReplacementRaster && replacedInk.isNotEmpty) {
        for (final (paint, transform) in _paintedRuns) {
          for (final (part, affine) in paint.parts ?? [(paint, transform)]) {
            final scale = previousScales[part.run];
            if (scale != null &&
                part.run.sources.any((s) => replacedInk.contains(s.id))) {
              replacementRegions.add((
                affine.boundsInPage(part.bounds),
                scale.paper,
              ));
            }
          }
        }
      }
      final liveSources = _sources.values.toSet();
      for (final source
          in _leaves.keys.where((s) => !liveSources.contains(s)).toList()) {
        widget.rasterCache?.release(_leaves.remove(source)!);
      }
    }
    Map<NoteObject, ({double source, double paper})>? sourceScales;
    ({double source, double paper}) retainedScale(List<NoteObject> sources) {
      var scales = sourceScales;
      if (scales == null) {
        scales = sourceScales =
            Map<NoteObject, ({double source, double paper})>.identity();
        for (final entry in previousScales.entries) {
          for (final source in entry.key.sources) {
            scales[source] = entry.value;
          }
        }
      }
      var sourceScale = 0.0, paperScale = 0.0;
      for (final source in sources) {
        final scale = scales[source];
        if (scale != null) {
          sourceScale = math.max(sourceScale, scale.source);
          paperScale = math.max(paperScale, scale.paper);
        }
      }
      return (source: sourceScale, paper: paperScale);
    }

    // Release changed runs before admitting replacement images. A changed tail
    // must not fail its budget solely because its own old image is still held.
    if (!reuseGrouping) {
      final reusableRuns = <_PaperRun>{};
      for (final frame in packed) {
        final old =
            _runs[(
              frame.sources.first.id,
              frame.sources.last.id,
              frame.sources.length,
            )];
        if (old != null &&
            old.composite == (frame.subframes != null) &&
            listEquals(old.sources, frame.sources)) {
          reusableRuns.add(old);
        }
      }
      for (final old in _runs.values) {
        if (!reusableRuns.contains(old)) widget.rasterCache?.release(old);
      }
    }
    final children = <Widget>[
      if (painter.backgroundEnabled)
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(painter: _BackgroundPaint(_background!)),
          ),
        ),
    ];
    final canCreateRaster =
        !sourceChanged &&
        (visibilityChanged ||
            packed.any((frame) => !frame.transform.isIdentity));
    final paintedRuns = <(_RunPaint, _RunTransform)>[];
    for (final frame in packed) {
      final key = (
        frame.sources.first.id,
        frame.sources.last.id,
        frame.sources.length,
      );
      var run = _runs[key];
      var pixelScale = widget.pixelScale * frame.transform.maxScale;
      var paperPixelScale = widget.pixelScale;
      var replacementPaperScale = 0.0;
      if (run == null ||
          (!reuseGrouping &&
              (run.composite != (frame.subframes != null) ||
                  !listEquals(run.sources, frame.sources)))) {
        final retained = retainedScale(frame.sources);
        Rect? bounds;
        for (final source in frame.sources) {
          var region =
              (source.type == ObjectType.ink
                      ? (widget.rasterCache == null
                            ? inkPaintBounds(source)
                            : inkSelectionBounds(source))
                      : objectBounds(source))
                  .inflate(2);
          // Match NotePainter's conservative treatment of imported nonfinite
          // bounds without passing an infinite size to the layout protocol.
          if (!region.isFinite) region = Offset.zero & page.size;
          bounds = bounds?.expandToInclude(region) ?? region;
        }
        run = _PaperRun(
          List.unmodifiable(frame.sources),
          bounds!,
          composite: frame.subframes != null,
        );
        final visibleBounds = frame.transform.boundsInPage(run.bounds);
        for (final (region, scale) in replacementRegions) {
          if (region.overlaps(visibleBounds)) {
            replacementPaperScale = math.max(replacementPaperScale, scale);
          }
        }
        paperPixelScale = math.max(
          paperPixelScale,
          math.max(retained.paper, replacementPaperScale),
        );
        pixelScale = math.max(
          paperPixelScale * frame.transform.maxScale,
          retained.source,
        );
      }
      nextRuns[key] = run;
      final transform = frame.transform;
      var paintBounds = reuseGrouping
          ? frame.paintBounds ?? run.bounds
          : run.bounds;
      if (frame.subframes != null && !reuseGrouping) {
        Rect? current;
        for (final object in frame.current) {
          var region =
              (object.type == ObjectType.ink
                      ? inkPaintBounds(object)
                      : objectBounds(object))
                  .inflate(2);
          if (!region.isFinite) region = Offset.zero & page.size;
          current = current?.expandToInclude(region) ?? region;
        }
        paintBounds = frame.paintBounds = current!;
      }
      List<(_RunPaint, _RunTransform)>? parts;
      if (widget.rasterViewport != null && widget.rasterCache != null) {
        parts = [];
        for (final part in frame.subframes ?? [frame]) {
          final partView = part.transform.inverseBounds(widget.rasterViewport!);
          final partMaxScale = part.transform.maxScale;
          final partMinScale = part.transform.minScale;
          for (final source in part.sources) {
            var leaf = _leaves[source];
            var leafReplacementScale = 0.0;
            if (leaf == null) {
              var region =
                  (source.type == ObjectType.ink
                          ? inkSelectionBounds(source)
                          : objectBounds(source))
                      .inflate(2);
              if (!region.isFinite) region = Offset.zero & page.size;
              if (widget.allowReplacementRaster) {
                final placed = part.transform.boundsInPage(region);
                for (final (oldRegion, scale) in replacementRegions) {
                  if (oldRegion.overlaps(placed)) {
                    leafReplacementScale = math.max(
                      leafReplacementScale,
                      scale,
                    );
                  }
                }
              }
              leaf = _PaperRun(List.unmodifiable([source]), region);
              _leaves[source] = leaf;
            }
            // A high-DPI member must not inflate every other member's request
            // when a transient group splits or becomes interleaved.
            final leafPaperScale = math.max(
              widget.pixelScale,
              leafReplacementScale,
            );
            final localView = partView.shift(-leaf.bounds.topLeft);
            parts.add((
              _RunPaint(
                painter,
                leaf,
                rasterCache: widget.rasterCache,
                pixelScale: leafPaperScale * partMaxScale,
                minimumPixelScale: widget.pixelScale * partMinScale,
                paperPixelScale: leafPaperScale,
                rotation: widget.rotation,
                canRasterize: widget.canRasterize || leafReplacementScale > 0,
                canCreateRaster: canCreateRaster || leafReplacementScale > 0,
                viewport: localView,
                refineDuringMotion: widget.refineDuringMotion,
                listen: false,
              ),
              part.transform,
            ));
          }
        }
      }
      final runPaint = _RunPaint(
        painter,
        run,
        rasterCache: widget.rasterCache,
        pixelScale: pixelScale,
        minimumPixelScale: widget.pixelScale * transform.minScale,
        paperPixelScale: paperPixelScale,
        rotation: widget.rotation,
        canRasterize: widget.canRasterize,
        canCreateRaster: canCreateRaster || replacementPaperScale > 0,
        viewport: widget.rasterViewport == null
            ? null
            : transform
                  .inverseBounds(widget.rasterViewport!)
                  .shift(-run.bounds.topLeft),
        refineDuringMotion: widget.refineDuringMotion,
        paintBounds: paintBounds,
        subframes: frame.subframes,
        parts: parts,
      );
      paintedRuns.add((runPaint, transform));
      Widget content = RepaintBoundary(
        child: CustomPaint(isComplex: true, painter: runPaint),
      );
      // Keep the boundary under the same widget parent even on the first
      // non-translation frame; inserting Transform later remounts the layer.
      content = Transform(
        transform: transform.isTranslation
            ? Matrix4.identity()
            : transform.relativeTo(paintBounds.topLeft),
        child: content,
      );
      children.add(
        Positioned(
          key: ValueKey(('paper-run', key)),
          left: paintBounds.left + (transform.isTranslation ? transform.tx : 0),
          top: paintBounds.top + (transform.isTranslation ? transform.ty : 0),
          // Do not derive width from a translated right minus left: rounding
          // can change the layout size and repaint an otherwise retained run.
          width: paintBounds.width,
          height: paintBounds.height,
          child: content,
        ),
      );
    }
    if (widget.rasterCache case final cache?) {
      final visible = <_PaperRun>{}, nearby = <_PaperRun>{};
      for (final (paint, _) in paintedRuns) {
        for (final (part, _)
            in paint.parts ?? [(paint, _RunTransform.identity)]) {
          if (!part.run.inkOnly) continue;
          if (part.isVisible) visible.add(part.run);
          if (part.isNearby) nearby.add(part.run);
        }
      }
      cache.retainVisible(this, visible, requested: nearby);
    }
    for (final (paint, _) in paintedRuns) {
      for (final (part, _)
          in paint.parts ?? [(paint, _RunTransform.identity)]) {
        part.updateRasterDemand();
      }
    }
    _runs = nextRuns;
    _paintedRuns = paintedRuns;
    return SizedBox(
      width: page.width,
      height: page.height,
      child: ClipRect(
        clipBehavior: Clip.antiAlias,
        child: Stack(clipBehavior: Clip.none, children: children),
      ),
    );
  }
}

class _RunDraft {
  _RunDraft(
    this.ink,
    this.transform,
    this.sources,
    this.current, {
    this.subframes,
  });
  final bool ink;
  final _RunTransform transform;
  final List<NoteObject> sources, current;
  final List<_RunDraft>? subframes;
  // Valid for this immutable grouping and its page size only.
  Rect? paintBounds;

  bool matchesTransform(_RunTransform other) {
    for (var i = 0; i < sources.length; i++) {
      if (!other.matches(sources[i], current[i], transform)) {
        return false;
      }
    }
    return true;
  }
}

/// Affine map between immutable source content and its current document frame.
class _RunTransform {
  const _RunTransform(this.a, this.b, this.c, this.d, this.tx, this.ty);
  static const identity = _RunTransform(1, 0, 0, 1, 0, 0);
  final double a, b, c, d, tx, ty;
  bool get isTranslation => a == 1 && b == 0 && c == 0 && d == 1;
  bool get isIdentity => isTranslation && tx == 0 && ty == 0;

  Rect inverseBounds(Rect bounds) {
    if (isIdentity) return bounds;
    if (isTranslation) return bounds.shift(Offset(-tx, -ty));
    return MatrixUtils.transformRect(
      Matrix4.inverted(relativeTo(Offset.zero)),
      bounds,
    );
  }

  void apply(Canvas canvas) {
    if (isIdentity) return;
    if (isTranslation) {
      canvas.translate(tx, ty);
    } else {
      canvas.transform(relativeTo(Offset.zero).storage);
    }
  }

  Rect boundsInPage(Rect bounds) => isTranslation
      ? bounds.shift(Offset(tx, ty))
      : MatrixUtils.transformRect(relativeTo(Offset.zero), bounds);

  static _RunTransform between(NoteObject source, NoteObject current) {
    if (source.scaleX == current.scaleX &&
        source.scaleY == current.scaleY &&
        source.rotation == current.rotation) {
      final delta = current.position - source.position;
      return _RunTransform(1, 0, 0, 1, delta.dx, delta.dy);
    }
    final x = current.scaleX / source.scaleX,
        y = current.scaleY / source.scaleY,
        cs = math.cos(source.rotation),
        ss = math.sin(source.rotation),
        ct = math.cos(current.rotation),
        st = math.sin(current.rotation);
    final a = ct * x * cs + st * y * ss,
        b = st * x * cs - ct * y * ss,
        c = ct * x * ss - st * y * cs,
        d = st * x * ss + ct * y * cs;
    final from = source.center, to = current.center;
    return _RunTransform(
      a,
      b,
      c,
      d,
      to.dx - a * from.dx - c * from.dy,
      to.dy - b * from.dx - d * from.dy,
    );
  }

  bool matches(
    NoteObject source,
    NoteObject current, [
    _RunTransform? candidate,
  ]) {
    if (isTranslation &&
        source.scaleX == current.scaleX &&
        source.scaleY == current.scaleY &&
        source.rotation == current.rotation) {
      return InkBatchCache.sameTranslatedPosition(
        current.position,
        source.position + Offset(tx, ty),
      );
    }
    final other = candidate ?? between(source, current);
    bool close(double x, double y) =>
        x == y ||
        (x - y).abs() <=
            8.881784197001252e-16 * math.max(1, math.max(x.abs(), y.abs()));
    final p = source.center;
    // Bound double-rounding by the operands, not just the result: a pivot
    // transformation can nearly cancel large coordinates at a page edge.
    bool coordinate(double actual, double expected, double magnitude) =>
        actual == expected ||
        (actual - expected).abs() <=
            8.881784197001252e-16 * math.max(1, magnitude);
    final x = a * p.dx + c * p.dy + tx, y = b * p.dx + d * p.dy + ty;
    return close(a, other.a) &&
        close(b, other.b) &&
        close(c, other.c) &&
        close(d, other.d) &&
        coordinate(
          current.center.dx,
          x,
          (a * p.dx).abs() +
              (c * p.dy).abs() +
              tx.abs() +
              current.center.dx.abs(),
        ) &&
        coordinate(
          current.center.dy,
          y,
          (b * p.dx).abs() +
              (d * p.dy).abs() +
              ty.abs() +
              current.center.dy.abs(),
        );
  }

  double get maxScale {
    if (isTranslation) return 1;
    final u = a * a + b * b, v = c * c + d * d, w = a * c + b * d;
    return math.sqrt((u + v + math.sqrt((u - v) * (u - v) + 4 * w * w)) / 2);
  }

  double get minScale {
    if (isTranslation) return 1;
    final maximum = maxScale;
    return maximum == 0 ? 0 : (a * d - b * c).abs() / maximum;
  }

  Matrix4 relativeTo(Offset origin) => Matrix4.identity()
    ..setEntry(0, 0, a)
    ..setEntry(1, 0, b)
    ..setEntry(0, 1, c)
    ..setEntry(1, 1, d)
    ..setEntry(0, 3, a * origin.dx + c * origin.dy + tx - origin.dx)
    ..setEntry(1, 3, b * origin.dx + d * origin.dy + ty - origin.dy);
}

class _PaperRun {
  _PaperRun(this.sources, this.bounds, {this.composite = false})
    : inkOnly = !composite && sources.every((o) => o.type == ObjectType.ink);
  final List<NoteObject> sources;
  final Rect bounds;
  final bool inkOnly;
  final bool composite;
  // Generation recorded into this retained layer, not merely ready in cache.
  int? lastRasterGeneration;
}

class _BackgroundPaint extends CustomPainter {
  _BackgroundPaint(this.painter) : super(repaint: painter.media);
  final NotePainter painter;
  @override
  void paint(Canvas canvas, Size size) => painter.paintBackground(canvas);
  @override
  bool shouldRepaint(_BackgroundPaint oldDelegate) =>
      painter != oldDelegate.painter;
}

class _RunPaint extends CustomPainter {
  _RunPaint(
    this.painter,
    this.run, {
    this.rasterCache,
    this.pixelScale = 1,
    this.minimumPixelScale,
    this.paperPixelScale = 1,
    this.rotation = 0,
    this.canRasterize = true,
    this.canCreateRaster = false,
    this.viewport,
    this.refineDuringMotion = false,
    this.paintBounds,
    this.subframes,
    this.parts,
    bool listen = true,
  }) : super(
         repaint: listen
             ? Listenable.merge([
                 if (!run.inkOnly) painter.media,
                 if (parts != null)
                   for (final part in parts)
                     if (part.$1.run.inkOnly)
                       rasterCache?.changesFor(part.$1.run),
                 if (parts == null && run.inkOnly) rasterCache?.changesFor(run),
               ])
             : null,
       );
  final NotePainter painter;
  final _PaperRun run;
  final InkRasterCache? rasterCache;
  final double pixelScale, paperPixelScale, rotation;
  final double? minimumPixelScale;
  final bool canRasterize;
  final bool canCreateRaster;
  final Rect? viewport;
  final bool refineDuringMotion;
  final Rect? paintBounds;
  Rect get bounds => paintBounds ?? run.bounds;

  // Both visibility bookkeeping and demand registration use this same
  // immutable delegate. Most visible leaves need no inflated rectangle.
  late final bool isVisible =
      viewport == null || viewport!.overlaps(Offset.zero & run.bounds.size);

  late final bool isNearby =
      isVisible ||
      viewport!
          .inflate(96 / pixelScale)
          .overlaps(Offset.zero & run.bounds.size);

  bool _rasterDemandRegistered = false;

  void updateRasterDemand() {
    if (!run.inkOnly ||
        viewport == null ||
        !(canRasterize || canCreateRaster || refineDuringMotion)) {
      return;
    }
    if (!isNearby) return;
    final preview = !isVisible;
    final density = preview ? math.min(1.0, pixelScale) : pixelScale;
    final cache = rasterCache;
    if (cache == null) return;
    cache.requestVisible(
      key: run,
      size: run.bounds.size,
      origin: run.bounds.topLeft,
      pixelScale: density,
      paperPixelScale: paperPixelScale * density / pixelScale,
      viewport: preview ? viewport!.inflate(96 / pixelScale) : viewport!,
      settled: !preview && canRasterize,
      prefetch: preview,
      draw: _paintVector,
      prepareVector: _prepareVector,
    );
    _rasterDemandRegistered = true;
  }

  Future<ui.Picture> _prepareVector(
    Rect region,
    void Function(int) reportWorkSlice,
  ) async {
    final recorder = ui.PictureRecorder();
    try {
      final canvas = Canvas(recorder)..clipRect(region);
      canvas.translate(-bounds.left, -bounds.top);
      final clip = canvas.getLocalClipBounds();
      for (final source in run.sources) {
        if (inkPaintBounds(source).overlaps(clip)) {
          await painter.prepareInkObject(
            canvas,
            source,
            reportWorkSlice: reportWorkSlice,
          );
        }
      }
      return recorder.endRecording();
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
    }
  }

  final List<_RunDraft>? subframes;
  final List<(_RunPaint, _RunTransform)>? parts;
  double get recordedPixelScale => parts == null
      ? rasterCache?.pixelScaleFor(run) ?? 0
      : parts!.fold(
          0.0,
          (value, part) => math.max(value, part.$1.recordedPixelScale),
        );

  @override
  void paint(Canvas canvas, Size size) {
    if (parts case final children?) {
      canvas.save();
      canvas.translate(-bounds.left, -bounds.top);
      for (final (paint, transform) in children) {
        canvas.save();
        // Composite groups have identity outside; ordinary groups keep their
        // common affine on the retained render layer rather than baking it in.
        if (run.composite) {
          transform.apply(canvas);
        }
        canvas.translate(paint.bounds.left, paint.bounds.top);
        paint.paint(canvas, paint.bounds.size);
        canvas.restore();
      }
      canvas.restore();
      run.lastRasterGeneration = Object.hashAll([
        for (final part in children) part.$1.run.lastRasterGeneration,
      ]);
      return;
    }
    if (run.inkOnly &&
        rasterCache?.paint(
              canvas,
              key: run,
              size: size,
              origin: run.bounds.topLeft,
              pixelScale: pixelScale,
              paperPixelScale: paperPixelScale,
              rotation: rotation,
              // Build registers this immutable delegate's viewport demand even
              // when its retained layer does not repaint. Painting only samples
              // the current pixels; publication and budget changes retry the
              // existing demand in InkRasterCache, without registering it again.
              canRasterize: canRasterize && !_rasterDemandRegistered,
              canCreateRaster: canCreateRaster && !_rasterDemandRegistered,
              viewport: viewport,
              refineDuringMotion:
                  refineDuringMotion && !_rasterDemandRegistered,
              draw: _paintVector,
              prepareVector: _prepareVector,
            ) ==
            true) {
      run.lastRasterGeneration = isVisible
          ? rasterCache?.generationFor(run)
          : null;
      return;
    }
    run.lastRasterGeneration = null;
    _paintVector(canvas);
  }

  void _paintVector(Canvas canvas) {
    final watch = Stopwatch()..start();
    canvas.save();
    canvas.translate(-bounds.left, -bounds.top);
    if (subframes case final frames?) {
      for (final frame in frames) {
        canvas.save();
        frame.transform.apply(canvas);
        _paintSources(canvas, frame.sources);
        canvas.restore();
      }
    } else {
      _paintSources(canvas, run.sources);
    }
    canvas.restore();
    rasterCache?.recordVectorFallback(run, watch.elapsedMicroseconds);
  }

  void _paintSources(Canvas canvas, List<NoteObject> sources) {
    // A recorded parent may span much more than the requested high-DPI crop.
    // Cull before replay so offscreen grain geometry never enters the job.
    final clip = canvas.getLocalClipBounds();
    final visible = clip.isFinite
        ? sources.where((object) {
            final region = object.type == ObjectType.ink
                ? inkPaintBounds(object)
                : objectBounds(object);
            return !region.isFinite || region.overlaps(clip);
          }).toList()
        : sources;
    final recorded = painter.inkCache?.batches.paintRecordedRun(
      canvas,
      painter.page.id,
      visible,
    );
    if (recorded != true) {
      for (final object in visible) {
        if (object.type == ObjectType.ink &&
            painter.inkCache?.batches.paintRecordedStroke(
                  canvas,
                  painter.page.id,
                  object,
                ) ==
                true) {
          continue;
        }
        painter.paintObject(
          canvas,
          object,
          clipInkToCanvas: viewport != null,
          inkPixelScale: minimumPixelScale ?? pixelScale,
        );
      }
    }
  }

  bool _sameComposition(_RunPaint other) {
    final a = subframes, b = other.subframes;
    if (a == null || b == null) return a == b;
    if (a.length != b.length || bounds != other.bounds) return false;
    for (var i = 0; i < a.length; i++) {
      if (!listEquals(a[i].sources, b[i].sources) ||
          !a[i].matchesTransform(b[i].transform)) {
        return false;
      }
    }
    return true;
  }

  bool _rasterDemandChanged(_RunPaint previous) {
    final cache = rasterCache;
    if (parts case final children?) {
      final old = previous.parts;
      if (old == null || old.length != children.length) return true;
      for (var i = 0; i < children.length; i++) {
        if (children[i].$1._rasterDemandChanged(old[i].$1)) return true;
      }
      return false;
    }
    if (cache == null || !run.inkOnly) return false;
    if (isVisible != previous.isVisible) return true;
    if (!isVisible) return false;

    // The transform and requests for sharper pixels have already changed.
    // Replaying the very same bitmap before its replacement arrives costs
    // a whole parent repaint. A newly exposed strip still needs its vector
    // fallback, and a fresh generation invalidates the layer as usual.
    final view = viewport;
    if (view != null &&
        run.lastRasterGeneration != null &&
        run.lastRasterGeneration == cache.generationFor(run) &&
        cache.covers(run, view.intersect(Offset.zero & run.bounds.size))) {
      return false;
    }
    // A local first fallback contains material only for its recorded viewport.
    // Keep it during zoom-in, but repaint newly exposed regions during a pan
    // rather than leaving them empty until the first async image is ready.
    if (!cache.contains(run) && cache.hasPendingFor(run)) {
      final before = previous.viewport, now = viewport;
      if (before == null ||
          (now != null &&
              _containsViewport(
                before,
                now.intersect(Offset.zero & run.bounds.size),
              ))) {
        return false;
      }
      return true;
    }
    final mayRefine = canRasterize || canCreateRaster || refineDuringMotion;
    if (!mayRefine) return false;
    if (viewport != null &&
        viewport != previous.viewport &&
        !cache.covers(
          run,
          viewport!.intersect(Offset.zero & run.bounds.size),
        )) {
      return true;
    }
    if (canCreateRaster && !previous.canCreateRaster && !cache.contains(run)) {
      return true;
    }
    final densityAllowed =
        canRasterize ||
        (viewport != null && (canCreateRaster || refineDuringMotion));
    final densityChanged = pixelScale != previous.pixelScale;
    final becameReady =
        (canRasterize && !previous.canRasterize) ||
        (refineDuringMotion && !previous.refineDuringMotion);
    return densityAllowed &&
        (densityChanged || becameReady) &&
        (viewport == null
            ? cache.needsRaster(run, pixelScale, rotation)
            : cache.needsVisibleRaster(run, pixelScale, settled: canRasterize));
  }

  static bool _containsViewport(Rect outer, Rect inner) =>
      inner.isEmpty ||
      (outer.left <= inner.left &&
          outer.top <= inner.top &&
          outer.right >= inner.right &&
          outer.bottom >= inner.bottom);

  @override
  bool shouldRepaint(_RunPaint oldDelegate) =>
      run != oldDelegate.run ||
      rasterCache != oldDelegate.rasterCache ||
      !_sameComposition(oldDelegate) ||
      _rasterDemandChanged(oldDelegate) ||
      painter.media != oldDelegate.painter.media ||
      painter.page.background != oldDelegate.painter.page.background ||
      painter.appearance.theme != oldDelegate.painter.appearance.theme ||
      painter.appearance.adaptInkLightness !=
          oldDelegate.painter.appearance.adaptInkLightness ||
      painter.appearance.adjustPdfBackground !=
          oldDelegate.painter.appearance.adjustPdfBackground ||
      painter.showMissing != oldDelegate.painter.showMissing;
}

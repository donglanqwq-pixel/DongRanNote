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
    this.tracing,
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
  final PaperFace? tracing;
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
  // A page owns its source content and one ordered layer plan. Viewport
  // updates change the requested pixels, not that plan or its membership.
  final _sources = <String, _Source>{};
  Map<_RunKey, _RunDraft> _layers = {};
  Set<String> _visibleInk = {};
  NotePainter? _background;
  NotePainter? _trace;
  RetainedPaperPaint? _previous;

  /// Retain the displayed source commands, including their current raster
  /// handles, before an edit replaces the live runs. No new pixel surface is
  /// needed for the short damage-region crossfade.
  ui.Picture? captureBeforeEdit(NotePage expected, Rect region) {
    if (!identical(_previous?.painter.page, expected)) return null;
    final recorder = ui.PictureRecorder();
    try {
      final canvas = Canvas(recorder)..clipRect(region);
      if (widget.painter.backgroundEnabled) {
        _background?.paintBackground(canvas);
      }
      for (final layer in _layers.values) {
        final paint = layer.paint;
        final transform = layer.transform;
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

  void _release(InkRasterCache? cache) {
    if (cache == null) return;
    cache.retainVisible(this, {});
    for (final layer in _layers.values) {
      cache.release(layer.run);
    }
    for (final source in _sources.values) {
      if (source.leaf case final leaf?) cache.release(leaf);
    }
  }

  @override
  void dispose() {
    _release(widget.rasterCache);
    super.dispose();
  }

  bool _sameLocalContent(NoteObject before, NoteObject after) {
    if (identical(before, after)) return true;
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

  bool _sameInkSurface(NotePainter a, NotePainter b) =>
      a.page.id == b.page.id &&
      a.page.width == b.page.width &&
      a.page.sourceHeight == b.page.sourceHeight &&
      a.page.background == b.page.background &&
      a.media == b.media &&
      a.inkCache == b.inkCache &&
      a.allowBackgroundPreview == b.allowBackgroundPreview &&
      a.backgroundEnabled == b.backgroundEnabled &&
      a.joinedPaper == b.joinedPaper &&
      a.showMissing == b.showMissing &&
      a.appearance.theme == b.appearance.theme &&
      a.appearance.adaptInkLightness == b.appearance.adaptInkLightness &&
      a.appearance.adjustPdfBackground == b.appearance.adjustPdfBackground;

  void _warmPage(NotePainter painter, List<_RunDraft> frames) {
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

  Rect _bounds(Iterable<NoteObject> objects, {bool current = false}) {
    Rect? bounds;
    for (final object in objects) {
      var region =
          (object.type != ObjectType.ink
                  ? objectBounds(object)
                  : current || widget.rasterCache == null
                  ? inkPaintBounds(object)
                  : inkSelectionBounds(object))
              .inflate(2);
      if (!region.isFinite) region = Offset.zero & widget.painter.page.size;
      bounds = bounds?.expandToInclude(region) ?? region;
    }
    return bounds!;
  }

  bool get _tiled => widget.rasterCache != null;

  List<_RunDraft> _pack(List<_RunDraft> frames) {
    if (frames.length <= widget.maxRuns) return frames;
    // Bound render-object count without throwing away immutable source frames.
    // Interleaved selection transforms stay ordered inside a composite group.
    final packed = <_RunDraft>[];
    final stride = math.max(1, (frames.length / widget.maxRuns).ceil());
    for (var i = 0; i < frames.length; i += stride) {
      if (stride == 1) {
        packed.add(frames[i]);
      } else {
        final group = frames.skip(i).take(stride).toList();
        final first = group.first;
        final compatible = group.every(
          (frame) =>
              frame.ink == first.ink && frame.matchesTransform(first.transform),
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

    return packed;
  }

  // A pen append only extends the last run. Old source objects are immutable;
  // checking their identities is cheaper than rebuilding their admission,
  // transforms, paint bounds and tile membership. Packed layers need regrouping.
  int _appendStart(NotePainter next) {
    final old = _previous!;
    final before = old.painter.page.objects, after = next.page.objects;
    if (after.length <= before.length ||
        old.painter.inkViewport != next.inkViewport ||
        old.chunkSize != widget.chunkSize ||
        old.maxRuns != widget.maxRuns ||
        _layers.values.any(
          (f) => f.subframes != null || f.sources.length > widget.chunkSize,
        )) {
      return 0;
    }
    for (var i = 0; i < before.length; i++) {
      if (!identical(before[i], after[i])) return 0;
    }
    return before.length;
  }

  // Runs have a stable identity even when every frame moves. Only a content
  // edit or the admission of a different band can change their membership.
  bool _compose(NotePainter painter, bool reset, int start) {
    final page = painter.page;
    final cache = widget.rasterCache;
    final view = painter.inkCache == null ? null : painter.inkViewport;
    final visible = start == 0 ? <String>{} : _visibleInk;
    final live = <String>{}, replaced = <String>{};
    final retired = <_PaperRun>[];
    final frames = start == 0
        ? <_RunDraft>[]
        : _layers.values.toList(growable: true);
    if (frames.isNotEmpty && frames.last.sources.length < widget.chunkSize) {
      final tail = frames.removeLast();
      frames.add(
        _RunDraft(
          tail.ink,
          tail.transform,
          List.of(tail.sources),
          List.of(tail.current),
        ),
      );
    }
    var changed = reset;
    for (final object in page.objects.skip(start)) {
      if (start == 0) live.add(object.id);
      final ink = object.type == ObjectType.ink;
      var source = _sources[object.id];
      if (source == null || !_sameLocalContent(source.object, object)) {
        if (source != null) {
          if (ink) replaced.add(object.id);
          if (source.leaf case final leaf?) retired.add(leaf);
        }
        source = _sources[object.id] = _Source(object);
        changed = true;
      }
      if (ink && view != null) {
        final bounds = inkPaintBounds(object);
        if (object.points.isEmpty ||
            view.isEmpty ||
            (bounds.isFinite && !bounds.overlaps(view))) {
          continue;
        }
      }
      if (ink) visible.add(object.id);
      final original = source.object;
      final tail = frames.lastOrNull;
      if (tail != null &&
          tail.ink == ink &&
          tail.sources.length < widget.chunkSize &&
          tail.transform.matches(original, object)) {
        tail.sources.add(original);
        tail.current.add(object);
      } else {
        frames.add(
          _RunDraft(
            ink,
            _RunTransform.between(original, object),
            [original],
            [object],
          ),
        );
      }
    }
    if (start == 0 && live.length != _sources.length) {
      changed = true;
      _sources.removeWhere((id, source) {
        if (live.contains(id)) return false;
        if (source.leaf case final leaf?) retired.add(leaf);
        return true;
      });
    }
    final visibilityChanged = !setEquals(visible, _visibleInk);
    _visibleInk = visible;
    if (_tiled) {
      if (changed && start == 0) {
        painter.inkCache?.retainPage(
          page.id,
          _sources.values.map((s) => s.object),
        );
      }
    } else if (changed ||
        visibilityChanged ||
        _previous?.painter.inkViewport != painter.inkViewport) {
      _warmPage(painter, frames);
    }

    final old = _layers;
    final next = <_RunKey, _RunDraft>{};
    for (final frame in _pack(frames)) {
      final prior = old[frame.key];
      if (identical(prior, frame)) {
        old.remove(frame.key);
        next[frame.key] = frame;
        continue;
      }
      final composite = frame.subframes != null;
      if (prior != null &&
          prior.run.composite == composite &&
          listEquals(prior.sources, frame.sources)) {
        frame.run = prior.run;
        old.remove(frame.key);
      } else {
        frame.run = _PaperRun(
          frame.sources,
          _bounds(frame.sources),
          composite: composite,
        );
      }
      frame.bounds = composite
          ? _bounds(frame.current, current: true)
          : frame.run.bounds;
      next[frame.key] = frame;
    }
    _layers = next;
    if (cache != null) {
      _replaceLayers(cache, old.values, replaced);
      for (final run in retired) {
        cache.release(run);
      }
    }
    return !changed &&
        (visibilityChanged ||
            next.values.any((layer) => !layer.transform.isIdentity));
  }

  void _replaceLayers(
    InkRasterCache cache,
    Iterable<_RunDraft> retired,
    Set<String> replaced,
  ) {
    // Viewport rasterization belongs to each immutable source, even across a
    // selection split. Only committed cuts transfer their prior paper density.
    final cuts = <(Rect, double)>[];
    for (final old in retired) {
      if (widget.allowReplacementRaster && replaced.isNotEmpty) {
        for (final (run, transform) in old.pieces) {
          if (!run.sources.any((s) => replaced.contains(s.id))) continue;
          if (cache.paperPixelScaleFor(run) case final scale?) {
            cuts.add((transform.boundsInPage(run.bounds), scale));
          }
        }
      }
    }

    for (final layer in _layers.values) {
      layer.tiles ??= [
        for (final part in layer.subframes ?? [layer])
          for (final object in part.sources)
            (
              _sources[object.id]!.leaf ??= _PaperRun([
                object,
              ], _bounds([object])),
              part.transform,
            ),
      ];
      if (cuts.isNotEmpty) {
        for (final (run, transform) in layer.pieces) {
          if (!run.inkOnly || cache.paperPixelScaleFor(run) != null) continue;
          final placed = transform.boundsInPage(run.bounds);
          for (final (region, scale) in cuts) {
            if (region.overlaps(placed)) {
              run.replacementScale = math.max(run.replacementScale, scale);
            }
          }
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final painter = widget.painter, page = painter.page;
    final previous = _previous;
    final reset =
        previous == null ||
        !_sameInkSurface(previous.painter, painter) ||
        previous.rasterCache != widget.rasterCache;
    if (reset) {
      _release(previous?.rasterCache);
      _sources.clear();
      _layers.clear();
    }
    // Opening or growing a fold slices the source differently. Background
    // and trace need the new layout, but immutable ink keeps its textures.
    // _compose also handles any translated or hidden objects below the cut.
    final paperChanged =
        reset ||
        !identical(previous.painter.page.folds, page.folds) ||
        previous.painter.page.size != page.size;
    if (paperChanged ||
        (page.background.kind.hasSource &&
            previous.painter.pdfPixels != painter.pdfPixels)) {
      _background = NotePainter(
        page: page.copyWith(objects: const []),
        media: painter.media,
        appearance: painter.appearance,
        backgroundEnabled: painter.backgroundEnabled,
        joinedPaper: painter.joinedPaper,
        pdfPixels: painter.pdfPixels,
        allowBackgroundPreview: painter.allowBackgroundPreview,
        showMissing: painter.showMissing,
      );
    }
    if (paperChanged || previous.tracing != widget.tracing) {
      final face = widget.tracing;
      _trace = face == null
          ? null
          : NotePainter(
              page: page.copyWith(objects: face.objects),
              media: painter.media,
              appearance: painter.appearance,
              backgroundEnabled: false,
              showMissing: false,
            );
    }
    final regroup =
        reset ||
        previous.maxRuns != widget.maxRuns ||
        previous.chunkSize != widget.chunkSize ||
        previous.painter.inkViewport != painter.inkViewport ||
        !listEquals(previous.painter.page.objects, page.objects);
    final start = regroup && !reset && _tiled ? _appendStart(painter) : 0;
    final canCreate = regroup && _compose(painter, reset, start);
    final sameView =
        previous != null &&
        previous.rasterViewport == widget.rasterViewport &&
        (widget.rasterViewport != null ||
            previous.painter.page.size == page.size) &&
        previous.pixelScale == widget.pixelScale &&
        previous.rotation == widget.rotation;
    final keepVisible = sameView && (!regroup || start > 0);
    _previous = widget;
    final children = <Widget>[
      if (painter.backgroundEnabled)
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(painter: _BackgroundPaint(_background!)),
          ),
        ),
      // A trace is view-only. It neither participates in editing/selection nor
      // enters the active paper's raster demand, document assets or exports.
      if (_trace case final trace?)
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: .23,
              child: RepaintBoundary(
                child: CustomPaint(
                  key: const ValueKey('paper-trace'),
                  painter: trace,
                ),
              ),
            ),
          ),
        ),
    ];
    final visible = <Object>{}, nearby = <Object>{};
    for (final frame in _layers.values) {
      // An append only creates a new tail. A pan or small zoom only changes
      // cropped groups or those that actually need a new texture density.
      final layer = frame.layer;
      if (layer != null && frame.paint.canRetain(widget)) {
        children.add(layer);
        if (keepVisible) continue;
        for (final (tile, _) in frame.paint.parts) {
          if (tile.isVisible) visible.add(tile.run);
          if (tile.isNearby) nearby.add(tile.run);
        }
        continue;
      }
      final key = frame.key;
      final transform = frame.transform;
      final paintBounds = frame.bounds;
      final runPaint = frame.paint = _RunPaint(widget, frame, canCreate);
      for (final (tile, _) in runPaint.parts) {
        if (!tile.run.inkOnly) continue;
        if (tile.isVisible) visible.add(tile.run);
        if (tile.isNearby) nearby.add(tile.run);
      }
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
        frame.layer = Positioned(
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
      cache.retainVisible(
        this,
        visible,
        requested: nearby,
        append: keepVisible,
      );
      for (final layer in _layers.values) {
        if (!identical(layer.paint.paper, widget)) continue;
        for (final (part, _) in layer.paint.parts) {
          part.updateRasterDemand();
        }
      }
    }
    return SizedBox(
      width: page.width,
      height: page.height,
      child: ClipRect(
        // Adjacent paper layers must partition the shared physical pixel.
        // Independent AA masks expose the shadow through both page edges.
        clipBehavior: painter.joinedPaper ? Clip.hardEdge : Clip.antiAlias,
        child: Stack(clipBehavior: Clip.none, children: children),
      ),
    );
  }
}

class _Source {
  _Source(this.object);
  final NoteObject object;
  _PaperRun? leaf;
}

typedef _RunKey = (String, String, int);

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
  _RunKey get key => (sources.first.id, sources.last.id, sources.length);
  late final _PaperRun run;
  late final Rect bounds;
  late _RunPaint paint;
  Widget? layer;
  List<(_PaperRun, _RunTransform)>? tiles;
  List<(_PaperRun, _RunTransform)> get pieces => tiles ?? [(run, transform)];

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
  double replacementScale = 0;
}

class _BackgroundPaint extends CustomPainter {
  _BackgroundPaint(this.painter)
    : super(
        repaint: painter.page.background.kind == BackgroundKind.pdf
            ? Listenable.merge([painter.media, painter.media.pdfTileChanges])
            : painter.media,
      );
  final NotePainter painter;
  @override
  void paint(Canvas canvas, Size size) => painter.paintBackground(canvas);
  @override
  bool shouldRepaint(_BackgroundPaint oldDelegate) =>
      painter != oldDelegate.painter;
}

// CustomPaint is only a composition boundary. Raster demand, source
// geometry and publication belong to individual immutable pieces.
class _RunPaint extends CustomPainter {
  _RunPaint._(this.paper, this.frame, this.parts)
    : super(
        repaint: Listenable.merge([
          if (!frame.run.inkOnly) paper.painter.media,
          if (paper.rasterCache case final cache?)
            for (final (part, _) in parts)
              if (part.run.inkOnly) cache.changesFor(part.run),
        ]),
      );

  factory _RunPaint(RetainedPaperPaint paper, _RunDraft frame, bool canCreate) {
    return _RunPaint._(paper, frame, [
      for (final (piece, transform) in frame.pieces)
        (
          _Tile(
            paper,
            piece,
            transform,
            canCreate,
            parent: frame.tiles == null ? frame : null,
          ),
          transform,
        ),
    ]);
  }

  final RetainedPaperPaint paper;
  final _RunDraft frame;
  final List<(_Tile, _RunTransform)> parts;
  _PaperRun get run => frame.run;
  Rect get bounds => frame.bounds;
  List<_RunDraft>? get subframes => frame.subframes;
  double get pixelScale => parts.first.$1.pixelScale;
  double get rotation => paper.rotation;
  bool get canRasterize => paper.canRasterize;
  Rect? get viewport => parts.first.$1.viewport;
  double get recordedPixelScale => parts.fold(
    0.0,
    (value, part) => math.max(value, part.$1.recordedPixelScale),
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (frame.tiles == null) {
      parts.single.$1.paint(canvas);
      return;
    }
    canvas.save();
    canvas.translate(-bounds.left, -bounds.top);
    for (final (part, transform) in parts) {
      if (part.run.inkOnly && !part.isVisible) continue;
      canvas.save();
      if (run.composite) transform.apply(canvas);
      canvas.translate(part.bounds.left, part.bounds.top);
      part.paint(canvas);
      canvas.restore();
    }
    canvas.restore();
    run.lastRasterGeneration = Object.hashAll(
      parts.map((p) => p.$1.run.lastRasterGeneration),
    );
  }

  bool canRetain(RetainedPaperPaint next) {
    final cache = next.rasterCache;
    if (cache == null || !run.inkOnly || !frame.transform.isTranslation) {
      return false;
    }
    final oldView = paper.rasterViewport, newView = next.rasterViewport;
    if (newView == null && paper.painter.page.size != next.painter.page.size) {
      return false;
    }
    if (oldView == newView &&
        cache.failures == 0 &&
        next.pixelScale == paper.pixelScale &&
        next.canRasterize == paper.canRasterize &&
        next.refineDuringMotion == paper.refineDuringMotion) {
      return true;
    }
    if (oldView == null || newView == null) return false;
    final placed = frame.transform.boundsInPage(bounds);
    return _Tile._containsViewport(oldView, placed) &&
        _Tile._containsViewport(newView, placed) &&
        parts.every(
          (part) => cache.hasCompleteRaster(
            part.$1.run,
            part.$1.bounds.size,
            next.pixelScale,
            settled: next.canRasterize,
          ),
        );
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

  @override
  bool shouldRepaint(_RunPaint old) {
    if (run != old.run || !_sameComposition(old)) return true;
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].$1.changedFrom(old.parts[i].$1)) return true;
    }
    return false;
  }
}

class _Tile {
  _Tile(
    this.paper,
    this.run,
    _RunTransform transform,
    bool canCreate, {
    _RunDraft? parent,
  }) : bounds = parent?.bounds ?? run.bounds,
       subframes = parent?.subframes,
       minimumPixelScale = paper.pixelScale * transform.minScale,
       viewport = paper.rasterCache == null && paper.rasterViewport == null
           ? null
           : transform
                 .inverseBounds(
                   paper.rasterViewport ??
                       Offset.zero & paper.painter.page.size,
                 )
                 .shift(-run.bounds.topLeft),
       canRasterize =
           paper.canRasterize || (parent == null && run.replacementScale > 0),
       canCreateRaster = canCreate || run.replacementScale > 0 {
    paperPixelScale = math.max(paper.pixelScale, run.replacementScale);
    pixelScale = paperPixelScale * transform.maxScale;
    run.replacementScale = 0;
  }
  final RetainedPaperPaint paper;
  final _PaperRun run;
  final Rect bounds;
  final Rect? viewport;
  final List<_RunDraft>? subframes;
  final bool canRasterize, canCreateRaster;
  final double minimumPixelScale;
  late final double pixelScale, paperPixelScale;
  NotePainter get painter => paper.painter;
  InkRasterCache? get rasterCache => paper.rasterCache;
  bool get refineDuringMotion => paper.refineDuringMotion;
  double get rotation => paper.rotation;
  double get recordedPixelScale => rasterCache?.pixelScaleFor(run) ?? 0;

  // Both visibility bookkeeping and demand registration use this same
  // immutable delegate. Most visible leaves need no inflated rectangle.
  late final bool isVisible =
      viewport == null || viewport!.overlaps(Offset.zero & run.bounds.size);

  late final bool isNearby =
      isVisible ||
      viewport!
          .inflate(96 / pixelScale)
          .overlaps(Offset.zero & run.bounds.size);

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
    if (!preview &&
        cache.hasCompleteRaster(
          run,
          bounds.size,
          density,
          settled: canRasterize,
        )) {
      return;
    }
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

  void paint(Canvas canvas) {
    final cache = rasterCache;
    if (run.inkOnly &&
        cache != null &&
        !cache.contains(run) &&
        _containsViewport(viewport!, Offset.zero & bounds.size)) {
      // A fully visible source needs no crop or texture stitching. Preserve
      // its vector commands while the first image is absent or deferred.
      run.lastRasterGeneration = null;
      _paintVector(canvas);
      return;
    }
    if (run.inkOnly &&
        rasterCache?.paint(
              canvas,
              key: run,
              size: bounds.size,
              origin: run.bounds.topLeft,
              pixelScale: pixelScale,
              paperPixelScale: paperPixelScale,
              rotation: rotation,
              // Viewport demand is registered once during layout. A repaint
              // can only sample the current image or draw its missing strips.
              canRasterize: false,
              viewport: viewport,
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
    final watch = rasterCache == null ? null : (Stopwatch()..start());
    canvas.save();
    canvas.translate(-bounds.left, -bounds.top);
    if (rasterCache != null) {
      final source = run.sources.single;
      if (!run.inkOnly ||
          inkPaintBounds(source).overlaps(canvas.getLocalClipBounds())) {
        painter.paintObject(
          canvas,
          source,
          clipInkToCanvas: true,
          inkPixelScale: minimumPixelScale,
        );
      }
    } else if (subframes case final frames?) {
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
    if (watch != null) {
      rasterCache!.recordVectorFallback(run, watch.elapsedMicroseconds);
    }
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
        painter.paintObject(canvas, object);
      }
    }
  }

  bool changedFrom(_Tile previous) {
    final cache = rasterCache;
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
    final densityChanged = pixelScale != previous.pixelScale;
    final becameReady =
        (canRasterize && !previous.canRasterize) ||
        (refineDuringMotion && !previous.refineDuringMotion);
    return (densityChanged || becameReady) &&
        cache.needsVisibleRaster(run, pixelScale, settled: canRasterize);
  }

  static bool _containsViewport(Rect outer, Rect inner) =>
      inner.isEmpty ||
      (outer.left <= inner.left &&
          outer.top <= inner.top &&
          outer.right >= inner.right &&
          outer.bottom >= inner.bottom);
}

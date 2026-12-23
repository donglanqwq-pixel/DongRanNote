import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/models.dart';
import 'note_painter.dart';

class PaperRasterBudget {
  PaperRasterBudget({this.maxBytes = 32 * 1024 * 1024});
  final int maxBytes;
  int bytes = 0;
  bool reserve(int amount) {
    if (amount > maxBytes - bytes) return false;
    bytes += amount;
    return true;
  }

  void release(int amount) {
    bytes -= amount;
  }
}

class PaperDeviceKey {
  const PaperDeviceKey(this.scale, this.phase, [this.origin = Offset.zero]);
  final double scale;
  final Offset phase;
  final Offset origin;
  @override
  bool operator ==(Object other) =>
      other is PaperDeviceKey && scale == other.scale && phase == other.phase;
  @override
  int get hashCode => Object.hash(scale, phase);
}

/// Integer bounds in phase-shifted, page-relative physical pixels.
/// The full-page plan is unchanged; large pages use only the visible part.
class PaperRasterRegion {
  const PaperRasterRegion(this.bounds, {required this.partial});
  final Rect bounds;
  final bool partial;
  int get width => bounds.width.toInt();
  int get height => bounds.height.toInt();
  int get bytes => width * height * 4;
  static const maxEdge = 4096;

  static Rect visiblePage(PaperDeviceKey key, Size page, Size physicalView) =>
      Rect.fromLTWH(
        -key.origin.dx.floorToDouble(),
        -key.origin.dy.floorToDouble(),
        physicalView.width,
        physicalView.height,
      ).intersect(
        Rect.fromLTWH(
          key.phase.dx,
          key.phase.dy,
          page.width * key.scale,
          page.height * key.scale,
        ),
      );

  static bool contains(Rect outer, Rect inner) =>
      inner.isEmpty ||
      (outer.left <= inner.left &&
          outer.top <= inner.top &&
          outer.right >= inner.right &&
          outer.bottom >= inner.bottom);

  bool usableAt(
    PaperDeviceKey recorded,
    PaperDeviceKey current,
    Size physicalView,
  ) =>
      recorded == current &&
      (!partial ||
          (recorded.origin == current.origin &&
              width == physicalView.width.ceil() &&
              height == physicalView.height.ceil()));

  static PaperRasterRegion? plan(
    PaperDeviceKey key,
    Size page,
    Size physicalView,
    int availableBytes,
  ) {
    const padding = StaticPaperPaintState.padding;
    final full = Rect.fromLTWH(
      -padding,
      -padding,
      (page.width * key.scale + key.phase.dx + 2 * padding).ceilToDouble(),
      (page.height * key.scale + key.phase.dy + 2 * padding).ceilToDouble(),
    );
    bool fits(Rect r) =>
        r.width <= maxEdge &&
        r.height <= maxEdge &&
        r.width * r.height * 4 <= availableBytes;
    if (fits(full)) return PaperRasterRegion(full, partial: false);
    final visible = visiblePage(key, page, physicalView);
    if (visible.isEmpty) return null;
    // Match the physical View surface exactly: a larger offscreen surface can
    // quantize clipped ink differently at its visible edge. The image quad
    // has no independent AA; original ink/page-edge AA remains in its pixels.
    // Keep the entire page outside this rectangle as vector commands.
    if (physicalView.isEmpty) return null;
    final region = Rect.fromLTWH(
      -key.origin.dx.floorToDouble(),
      -key.origin.dy.floorToDouble(),
      physicalView.width.ceilToDouble(),
      physicalView.height.ceilToDouble(),
    );
    if (!fits(region)) return null;
    return PaperRasterRegion(region, partial: true);
  }
}

class StaticPaperPaint extends StatefulWidget {
  const StaticPaperPaint({
    super.key,
    required this.painter,
    required this.pixelScale,
    required this.rotation,
    required this.budget,
    this.canBuild,
  });
  final NotePainter painter;
  final double pixelScale, rotation;
  final PaperRasterBudget budget;
  final bool Function()? canBuild;
  @override
  State<StaticPaperPaint> createState() => StaticPaperPaintState();
}

class StaticPaperPaintState extends State<StaticPaperPaint> {
  static const settleTime = Duration(milliseconds: 180);
  static const padding = 2.0;
  Timer? _timer;
  ui.Image? _image;
  PaperDeviceKey? _imageKey;
  PaperRasterRegion? _imageRegion;
  @visibleForTesting
  PaperRasterRegion? get imageRegion => _imageRegion;
  int _generation = 0, _imageBytes = 0;
  bool _building = false, _recalibrateScheduled = false;
  int builds = 0, imagePaints = 0;
  @override
  void initState() {
    super.initState();
    widget.painter.media.addListener(_invalidate);
    _schedule();
  }

  @override
  void didUpdateWidget(StaticPaperPaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.painter.media != widget.painter.media) {
      oldWidget.painter.media.removeListener(_invalidate);
      widget.painter.media.addListener(_invalidate);
    }
    if (widget.painter.shouldRepaint(oldWidget.painter) ||
        oldWidget.painter.media != widget.painter.media ||
        oldWidget.painter.pdfPixels != widget.painter.pdfPixels ||
        oldWidget.pixelScale != widget.pixelScale ||
        oldWidget.rotation != widget.rotation ||
        oldWidget.budget != widget.budget) {
      _clear(oldWidget.budget);
      _schedule();
    }
    _checkAfterLayout();
  }

  // This is the actual render object's complete local-to-root transform, not
  // an assumed viewport origin. Root logical pixels are calibrated by View DPR.
  PaperDeviceKey? _deviceKey() {
    final render = context.findRenderObject();
    if (render == null || !render.attached) return null;
    final m = render.getTransformTo(null).storage,
        dpr = View.of(context).devicePixelRatio;
    if (m.any((v) => !v.isFinite) ||
        m[1] != 0 ||
        m[4] != 0 ||
        m[2] != 0 ||
        m[6] != 0 ||
        m[3] != 0 ||
        m[7] != 0 ||
        m[11] != 0 ||
        m[15] != 1 ||
        m[0] <= 0 ||
        m[0] != m[5]) {
      return null;
    }
    final scale = m[0] * dpr, x = m[12] * dpr, y = m[13] * dpr;
    return PaperDeviceKey(
      scale,
      Offset(x - x.floor(), y - y.floor()),
      Offset(x, y),
    );
  }

  bool _imageUsable(PaperDeviceKey? key) {
    if (_image == null || key == null || key != _imageKey) return false;
    final region = _imageRegion!;
    return region.usableAt(_imageKey!, key, View.of(context).physicalSize);
  }

  void _checkAfterLayout() {
    if (_image == null || _recalibrateScheduled) return;
    _recalibrateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recalibrateScheduled = false;
      if (mounted && _image != null && !_imageUsable(_deviceKey())) {
        _invalidate();
      }
    });
  }

  void _clear(PaperRasterBudget budget) {
    _generation++;
    _timer?.cancel();
    _image?.dispose();
    _image = null;
    _imageKey = null;
    _imageRegion = null;
    budget.release(_imageBytes);
    _imageBytes = 0;
  }

  void _invalidate() {
    _clear(widget.budget);
    if (mounted) setState(() {});
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (widget.rotation != 0 ||
        !widget.painter.backgroundEnabled ||
        widget.painter.page.background.color >>> 24 != 255 ||
        widget.painter.page.objects
                .where((o) => o.type == ObjectType.ink)
                .take(128)
                .length <
            128) {
      return;
    }
    _timer = Timer(settleTime, _buildImage);
  }

  Future<void> _buildImage() async {
    if (!mounted) return;
    if (_building || !(widget.canBuild?.call() ?? true)) {
      _timer = Timer(settleTime, _buildImage);
      return;
    }
    final key = _deviceKey();
    if (key == null) return;
    final painter = widget.painter, scale = key.scale;
    final budget = widget.budget;
    final region = PaperRasterRegion.plan(
      key,
      painter.page.size,
      View.of(context).physicalSize,
      budget.maxBytes - budget.bytes,
    );
    if (region == null || !budget.reserve(region.bytes)) return;
    final width = region.width, height = region.height, bytes = region.bytes;
    final generation = _generation;
    _building = true;
    ui.Picture? picture;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..translate(
          key.phase.dx - region.bounds.left,
          key.phase.dy - region.bounds.top,
        )
        ..scale(scale);
      painter.paint(canvas, painter.page.size);
      picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      final currentKey = mounted ? _deviceKey() : null;
      final coversCurrent =
          mounted &&
          currentKey != null &&
          region.usableAt(key, currentKey, View.of(context).physicalSize);
      if (!mounted || generation != _generation || !coversCurrent) {
        image.dispose();
        budget.release(bytes);
        if (mounted) _schedule();
      } else {
        _image = image;
        _imageKey = key;
        _imageRegion = region;
        _imageBytes = bytes;
        builds++;
        setState(() {});
      }
    } catch (error) {
      budget.release(bytes);
      debugPrint('Paper raster unavailable: $error');
    } finally {
      picture?.dispose();
      _building = false;
    }
  }

  @override
  void dispose() {
    widget.painter.media.removeListener(_invalidate);
    _clear(widget.budget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: widget.painter.page.size,
    painter: _image == null
        ? widget.painter
        : _GuardPainter(this, widget.painter),
  );
}

class _GuardPainter extends CustomPainter {
  _GuardPainter(this.state, this.vector) : super(repaint: vector.media);
  final StaticPaperPaintState state;
  final NotePainter vector;
  @override
  void paint(Canvas canvas, Size size) {
    final key = state._deviceKey();
    if (state._imageUsable(key)) {
      final region = state._imageRegion!;
      PaperImagePainter(
        image: state._image!,
        pixelScale: key!.scale,
        shift: key.phase - region.bounds.topLeft,
        vectorOutside: region.partial ? vector : null,
        imageBounds: region.bounds,
        phase: key.phase,
      ).paint(canvas, size);
      state.imagePaints++;
    } else {
      vector.paint(canvas, size);
      if (state._image != null) state._checkAfterLayout();
    }
  }

  @override
  bool shouldRepaint(_GuardPainter oldDelegate) => true;
}

class PaperImagePainter extends CustomPainter {
  PaperImagePainter({
    required this.image,
    required this.pixelScale,
    this.shift = Offset.zero,
    this.onPaint,
    this.vectorOutside,
    this.imageBounds,
    this.phase = Offset.zero,
  });
  final ui.Image image;
  final double pixelScale;
  final Offset shift;
  final VoidCallback? onPaint;
  final NotePainter? vectorOutside;
  final Rect? imageBounds;
  final Offset phase;
  @override
  void paint(Canvas canvas, Size size) {
    onPaint?.call();
    if (vectorOutside != null) {
      // Preserve the full vector page outside the cached View. This retained
      // display list cannot expose holes when a RepaintBoundary is moved.
      final r = imageBounds!;
      final local = Rect.fromLTRB(
        (r.left - phase.dx) / pixelScale,
        (r.top - phase.dy) / pixelScale,
        (r.right - phase.dx) / pixelScale,
        (r.bottom - phase.dy) / pixelScale,
      );
      canvas.save();
      canvas.clipRect(local, clipOp: ui.ClipOp.difference, doAntiAlias: false);
      vectorOutside!.paint(canvas, size);
      canvas.restore();
    }
    canvas.save();
    canvas.scale(1 / pixelScale);
    canvas.drawImage(
      image,
      -shift,
      Paint()
        // The partial quad is an integer-device-pixel crop, not an ink edge.
        // AA here would apply edge coverage a second time to recorded pixels.
        ..isAntiAlias = vectorOutside == null
        ..filterQuality = FilterQuality.none,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(PaperImagePainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.pixelScale != pixelScale ||
      oldDelegate.shift != shift ||
      oldDelegate.vectorOutside != vectorOutside ||
      oldDelegate.imageBounds != imageBounds ||
      oldDelegate.phase != phase;
}

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix4;

/// Screen = translation + rotation * scale * document. No content is mutated.
@immutable
class ViewportSnapshot {
  const ViewportSnapshot(this.translation, this.scale, this.rotation);
  final Offset translation;
  final double scale;
  final double rotation;

  Offset documentToScreen(Offset point) =>
      translation + rotateOffset(point * scale, rotation);

  Offset screenToDocument(Offset point) =>
      rotateOffset(point - translation, -rotation) / scale;
}

Offset rotateOffset(Offset p, double radians) => Offset(
  p.dx * math.cos(radians) - p.dy * math.sin(radians),
  p.dx * math.sin(radians) + p.dy * math.cos(radians),
);

/// Angle hysteresis. The first sample after release remains at the held angle;
/// the offset then decays with further rotation, avoiding an 8-degree jump.
class AngleSnap {
  AngleSnap({
    this.enabled = true,
    this.step = math.pi / 12,
    this.enterThreshold = math.pi / 45,
    this.releaseThreshold = math.pi * 2 / 45,
  });

  bool enabled;
  double step;
  double enterThreshold;
  double releaseThreshold;
  double? _locked;
  double? _releasedAngle;
  double _releaseRaw = 0;
  double _offset = 0;

  bool get isSnapped => _locked != null;
  double? get snappedAngle => _locked;

  void reset() {
    _locked = null;
    _releasedAngle = null;
    _offset = 0;
  }

  double update(double raw) {
    if (!enabled || !raw.isFinite || step <= 0 || !step.isFinite) {
      reset();
      return raw.isFinite ? raw : 0;
    }
    if (_locked case final locked?) {
      if ((raw - locked).abs() <= releaseThreshold) return locked;
      _locked = null;
      _releasedAngle = locked;
      _offset = locked - raw;
      _releaseRaw = raw;
      return locked;
    }
    var effective = raw;
    if (_offset != 0) {
      final travel = (raw - _releaseRaw).abs();
      final fraction = (travel / math.max(step, releaseThreshold)).clamp(
        0.0,
        1.0,
      );
      effective += _offset * (1 - fraction);
      if (fraction == 1) _offset = 0;
    }
    final candidate = (effective / step).round() * step;
    final released = _releasedAngle;
    if (released != null && (effective - released).abs() > releaseThreshold) {
      _releasedAngle = null;
    }
    if ((effective - candidate).abs() <= enterThreshold &&
        (_releasedAngle == null ||
            (candidate - _releasedAngle!).abs() > 1e-8)) {
      _locked = candidate;
      _offset = 0;
      return candidate;
    }
    return effective;
  }
}

class ViewportController extends ChangeNotifier {
  static const defaultMinScale = 0.1;
  static const defaultMaxScale = 12.0;

  ViewportController({
    Offset translation = Offset.zero,
    double scale = 1,
    double rotation = 0,
    this.minScale = defaultMinScale,
    this.maxScale = defaultMaxScale,
    AngleSnap? angleSnap,
  }) : snap = angleSnap ?? AngleSnap() {
    if (minScale <= 0 || maxScale < minScale) {
      throw ArgumentError('Invalid viewport scale limits');
    }
    _translation = translation;
    _scale = scale.clamp(minScale, maxScale);
    _rotation = rotation;
  }

  late Offset _translation;
  late double _scale;
  late double _rotation;
  final double minScale;
  final double maxScale;
  final AngleSnap snap;

  Offset get translation => _translation;
  double get scale => _scale;
  double get rotation => _rotation;
  double get rotationDegrees => ((_rotation * 180 / math.pi) % 360);
  ViewportSnapshot get snapshot =>
      ViewportSnapshot(translation, scale, rotation);
  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(translation.dx, translation.dy, 0, 1)
    ..rotateZ(rotation)
    ..scaleByDouble(scale, scale, 1, 1);

  Offset documentToScreen(Offset point) => snapshot.documentToScreen(point);
  Offset screenToDocument(Offset point) => snapshot.screenToDocument(point);

  void setTransform({Offset? translation, double? scale, double? rotation}) {
    final nextTranslation = translation ?? _translation;
    final nextScale = (scale ?? _scale).clamp(minScale, maxScale);
    final nextRotation = rotation ?? _rotation;
    if (!nextTranslation.dx.isFinite ||
        !nextTranslation.dy.isFinite ||
        !nextScale.isFinite ||
        !nextRotation.isFinite) {
      return;
    }
    if (nextTranslation == _translation &&
        nextScale == _scale &&
        nextRotation == _rotation) {
      return;
    }
    _translation = nextTranslation;
    _scale = nextScale;
    _rotation = nextRotation;
    notifyListeners();
  }

  void pan(Offset delta) => setTransform(translation: translation + delta);

  void zoomAt(Offset screenAnchor, double newScale) {
    final anchor = screenToDocument(screenAnchor);
    final clamped = newScale.clamp(minScale, maxScale);
    setTransform(
      scale: clamped,
      translation: screenAnchor - rotateOffset(anchor * clamped, rotation),
    );
  }

  void rotateAt(
    Offset screenAnchor,
    double newRotation, {
    bool snapping = false,
  }) {
    final anchor = screenToDocument(screenAnchor);
    final angle = snapping ? snap.update(newRotation) : newRotation;
    setTransform(
      rotation: angle,
      translation: screenAnchor - rotateOffset(anchor * scale, angle),
    );
  }

  void beginGesture() => snap.reset();

  /// Absolute update from the gesture's start avoids incremental drift.
  void transformFrom(
    ViewportSnapshot start, {
    required Offset startFocalPoint,
    required Offset focalPoint,
    required double scaleFactor,
    required double rotationDelta,
  }) {
    final anchor = start.screenToDocument(startFocalPoint);
    final newScale = (start.scale * scaleFactor).clamp(minScale, maxScale);
    final angle = snap.update(start.rotation + rotationDelta);
    setTransform(
      scale: newScale,
      rotation: angle,
      translation: focalPoint - rotateOffset(anchor * newScale, angle),
    );
  }

  void magnifyFrom(ViewportSnapshot start, Offset anchor, double verticalDrag) {
    final newScale = (start.scale * math.exp(-verticalDrag / 180)).clamp(
      minScale,
      maxScale,
    );
    final documentAnchor = start.screenToDocument(anchor);
    setTransform(
      scale: newScale,
      rotation: start.rotation,
      translation:
          anchor - rotateOffset(documentAnchor * newScale, start.rotation),
    );
  }

  void resetRotation(Offset screenAnchor) {
    snap.reset();
    rotateAt(screenAnchor, 0);
  }

  void actualSize(Offset screenAnchor) => zoomAt(screenAnchor, 1);

  void fitPage(Size page, Size viewport, {double padding = 32}) {
    if (page.isEmpty || viewport.isEmpty) return;
    final availableWidth = math.max(1.0, viewport.width - padding * 2);
    final availableHeight = math.max(1.0, viewport.height - padding * 2);
    final newScale = math
        .min(availableWidth / page.width, availableHeight / page.height)
        .clamp(minScale, maxScale);
    snap.reset();
    setTransform(
      rotation: 0,
      scale: newScale,
      translation: Offset(
        (viewport.width - page.width * newScale) / 2,
        (viewport.height - page.height * newScale) / 2,
      ),
    );
  }
}

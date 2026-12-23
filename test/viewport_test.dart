import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/viewport.dart';

void closeOffset(Offset actual, Offset expected) {
  expect(actual.dx, closeTo(expected.dx, 1e-8));
  expect(actual.dy, closeTo(expected.dy, 1e-8));
}

void main() {
  test('round trip coordinates at every quadrant and multiple scales', () {
    for (final angle in [-7.0, -math.pi, -.4, 0.0, .8, math.pi, 9.0]) {
      for (final scale in [.1, .33, 1.0, 4.0, 12.0]) {
        final v = ViewportController(
          translation: const Offset(183, -21),
          scale: scale,
          rotation: angle,
        );
        for (final p in [
          Offset.zero,
          const Offset(-50, 900),
          const Offset(143.23, 12.5),
        ]) {
          closeOffset(v.screenToDocument(v.documentToScreen(p)), p);
        }
        v.dispose();
      }
    }
  });
  test('combined pan pinch rotation preserves focal content', () {
    final v = ViewportController(
      translation: const Offset(20, 50),
      rotation: .3,
    );
    v.snap.enabled = false;
    final before = v.snapshot;
    const first = Offset(200, 300);
    const current = Offset(280, 170);
    final content = before.screenToDocument(first);
    v.transformFrom(
      before,
      startFocalPoint: first,
      focalPoint: current,
      scaleFactor: 2.4,
      rotationDelta: .7,
    );
    expect(v.scale, 2.4);
    expect(v.rotation, closeTo(1, 1e-9));
    closeOffset(v.documentToScreen(content), current);
  });
  test('zoom limits preserve focal point', () {
    final v = ViewportController(rotation: .8);
    const anchor = Offset(80, 160);
    final doc = v.screenToDocument(anchor);
    v.zoomAt(anchor, 10000);
    expect(v.scale, v.maxScale);
    closeOffset(v.documentToScreen(doc), anchor);
    v.zoomAt(anchor, .00001);
    expect(v.scale, v.minScale);
    closeOffset(v.documentToScreen(doc), anchor);
  });
  test('magnifier up zooms in and initial anchor stays stable', () {
    final v = ViewportController(
      translation: const Offset(60, 40),
      rotation: -.5,
    );
    final start = v.snapshot;
    const anchor = Offset(200, 100);
    final doc = v.screenToDocument(anchor);
    v.magnifyFrom(start, anchor, -100);
    expect(v.scale, greaterThan(start.scale));
    closeOffset(v.documentToScreen(doc), anchor);
    v.magnifyFrom(start, anchor, 100);
    expect(v.scale, lessThan(start.scale));
    closeOffset(v.documentToScreen(doc), anchor);
  });
  test('angle snap hysteresis holds boundary and release is continuous', () {
    final snap = AngleSnap();
    double deg(double x) => x * math.pi / 180;
    expect(snap.update(deg(2)), 0);
    expect(snap.update(deg(5)), 0);
    expect(snap.update(deg(7.9)), 0);
    expect(snap.isSnapped, true);
    expect(snap.update(deg(8.1)), 0);
    expect(snap.isSnapped, false);
    final next = snap.update(deg(8.2));
    expect(next, greaterThan(0));
    expect(next, lessThan(deg(1)));
    snap.enabled = false;
    expect(snap.update(deg(14)), closeTo(deg(14), 1e-9));
  });
  test('fit and reset are viewport-only and finite input enforced', () {
    final v = ViewportController();
    v.fitPage(const Size(600, 800), const Size(1200, 1000), padding: 40);
    expect(v.scale, closeTo(1.15, 1e-9));
    closeOffset(
      v.documentToScreen(const Offset(300, 400)),
      const Offset(600, 500),
    );
    final s = v.snapshot;
    v.setTransform(scale: double.nan, rotation: double.infinity);
    expect(v.scale, s.scale);
    v.rotateAt(const Offset(600, 500), 1.4);
    v.resetRotation(const Offset(600, 500));
    expect(v.rotation, 0);
    closeOffset(
      v.documentToScreen(const Offset(300, 400)),
      const Offset(600, 500),
    );
  });
}

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:lightweight_notes/ui/selection_frame.dart';

void main() {
  test('small shape uses nearest resize handle, corners win exact ties', () {
    const frame = SelectionFrame(Rect.fromLTWH(100, 100, 30, 30));
    expect(
      frame.edgeHit(const Offset(130, 115), 1, competingCorners: frame.corners),
      'scaleX',
    );
    expect(
      frame.edgeHit(const Offset(130, 100), 1, competingCorners: frame.corners),
      isNull,
    );
    expect(frame.hit(const Offset(130, 100), 1), 'scale');
    expect(
      frame.edgeHit(
        const Offset(130, 107.5),
        1,
        competingCorners: frame.corners,
      ),
      isNull,
    );
  });

  test('shape edge targets use local axes and screen-constant radius', () {
    final frame = const SelectionFrame(Rect.fromLTWH(100, 100, 200, 100))
        .transformed(rotation: math.pi / 2);
    expect(frame.edgeHit(frame.edgeCenters[1], 1), 'scaleX');
    expect(frame.edgeHit(frame.edgeCenters[0], 1), 'scaleY');
    expect(frame.localVector(const Offset(0, 10)).dx, closeTo(10, 1e-9));
    for (final zoom in [0.5, 1.0, 4.0]) {
      expect(
        frame.edgeHit(frame.edgeCenters[1] + Offset(20 / zoom, 0), zoom),
        'scaleX',
      );
    }
  });

  test(
    'rotation moves corners and a fresh selection resets its orientation',
    () {
      const frame = SelectionFrame(Rect.fromLTWH(100, 100, 200, 100));
      final rotated = frame.transformed(rotation: math.pi / 2);
      expect(
        (rotated.corners.first - const Offset(250, 50)).distance,
        lessThan(1e-8),
      );
      expect(SelectionFrame(rotated.rect).angle, 0);
      expect(rotated.transformed(scale: 2).angle, rotated.angle);
      expect(
        rotated.transformed(delta: const Offset(3, 4)).rect.center,
        rotated.rect.center + const Offset(3, 4),
      );
    },
  );
  test('resize and outer rotation targets stay constant in screen pixels', () {
    const frame = SelectionFrame(Rect.fromLTWH(100, 100, 200, 100));
    for (final zoom in [0.25, 1.0, 4.0]) {
      expect(
        frame.hit(frame.corners.first - Offset(20 / zoom, 0), zoom),
        'scale',
      );
      expect(
        frame.hit(frame.corners.first - Offset(35 / zoom, 0), zoom),
        'rotate',
      );
      expect(
        frame.hit(frame.corners.first - Offset(45 / zoom, 0), zoom),
        isNull,
      );
    }
    expect(frame.hit(const Offset(130, 120), 1), isNull);
  });
  test(
    'rotation targets follow rotated corners and resize wins on overlaps',
    () {
      final frame = const SelectionFrame(Rect.fromLTWH(100, 100, 200, 100))
          .transformed(rotation: math.pi / 2);
      expect(
        frame.hit(frame.corners.first + const Offset(0, -35), 1),
        'rotate',
      );
      const tiny = SelectionFrame(Rect.fromLTWH(0, 0, 10, 10));
      expect(tiny.hit(const Offset(20, 0), 1), 'scale');
    },
  );
}

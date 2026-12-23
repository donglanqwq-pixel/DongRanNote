import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart' show ViewportController;

void main() {
  for (final degrees in [-1080.0, -450.0, -90.0, 0.0, 90.0, 360.0, 810.0]) {
    test(
      'object/import/copy normalize $degrees degrees without moving points',
      () {
        final angle = degrees * math.pi / 180;
        final object = NoteObject(
          id: 'a',
          type: ObjectType.shape,
          rotation: angle,
          scaleX: 1.2,
          scaleY: .8,
        );
        expect(object.rotation, inInclusiveRange(0, 2 * math.pi));
        expect(rotationDegrees(object.rotation), closeTo(degrees % 360, 1e-9));
        expect(NoteObject.fromJson(object.toJson()).rotation, object.rotation);
        expect(
          object.copyWith(rotation: angle + 4 * math.pi).rotation,
          closeTo(object.rotation, 1e-12),
        );
        final expected =
            object.center + rotateOffset(const Offset(12, 18), angle);
        final actual =
            object.center + rotateOffset(const Offset(12, 18), object.rotation);
        expect((expected - actual).distance, lessThan(1e-10));
      },
    );
  }
  test(
    'viewport displays positive degrees but keeps continuous gesture angle',
    () {
      final viewport = ViewportController(rotation: -math.pi / 2);
      expect(viewport.rotationDegrees, 270);
      viewport.setTransform(rotation: 4 * math.pi + .1);
      expect(viewport.rotation, 4 * math.pi + .1);
      expect(viewport.rotationDegrees, closeTo(.1 * 180 / math.pi, 1e-10));
      viewport.dispose();
    },
  );
}

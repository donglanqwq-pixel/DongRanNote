import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test(
    'lasso follows primitive contours rather than empty bounding corners',
    () {
      final circle = NoteObject(
        id: 'circle',
        type: ObjectType.shape,
        shape: ShapeKind.circle,
        width: 100,
        height: 100,
      );
      const corner = [
        Offset(-2, -2),
        Offset(8, -2),
        Offset(8, 8),
        Offset(-2, 8),
      ];
      const center = [
        Offset(45, 45),
        Offset(55, 45),
        Offset(55, 55),
        Offset(45, 55),
      ];
      expect(objectIntersectsLasso(circle, corner), isFalse);
      expect(objectIntersectsLasso(circle, center), isFalse);
      expect(
        objectIntersectsLasso(circle.copyWith(fillColor: 0xff000000), center),
        isTrue,
      );
      final arrow = circle.copyWith(
        shape: ShapeKind.arrow,
        width: 180,
        height: 0.01,
      );
      final tip = arrowHeadPoints(arrow).first;
      expect(
        objectIntersectsLasso(arrow, [
          tip - const Offset(1, 1),
          tip + const Offset(1, -1),
          tip + const Offset(1, 1),
          tip + const Offset(-1, 1),
        ]),
        isTrue,
      );
    },
  );
  test(
    'arrowhead extents participate in spatial bounds and precise selection',
    () {
      final arrow = NoteObject(
        id: 'arrow',
        type: ObjectType.shape,
        shape: ShapeKind.arrow,
        position: const Offset(100, 100),
        width: 180,
        height: 0.01,
        rotation: 0.7,
        scaleX: 1.3,
        scaleY: 0.8,
      );
      final index = SpatialIndex()..insert(arrow);
      for (final local in arrowHeadPoints(arrow)) {
        final point = objectToPage(arrow, local);
        expect(objectBounds(arrow).contains(point), isTrue);
        expect(hitTestObject(arrow, point, tolerance: 0.1), isTrue);
        expect(index.query(Rect.fromCircle(center: point, radius: 1)), {
          'arrow',
        });
      }
    },
  );
  test(
    'object coordinate transforms invert at rotations and unequal scales',
    () {
      final random = math.Random(20261112);
      for (var i = 0; i < 500; i++) {
        final object = NoteObject(
          id: 'o',
          type: ObjectType.image,
          position: Offset(
            random.nextDouble() * 500,
            random.nextDouble() * 500,
          ),
          width: 40,
          height: 80,
          rotation: random.nextDouble() * math.pi * 2,
          scaleX: 0.1 + random.nextDouble() * 8,
          scaleY: 0.1 + random.nextDouble() * 8,
        );
        final mirrored = object.copyWith(
          scaleX: i.isEven ? -object.scaleX : object.scaleX,
          scaleY: i % 3 == 0 ? -object.scaleY : object.scaleY,
        );
        final corners = const [
          Offset.zero,
          Offset(40, 0),
          Offset(40, 80),
          Offset(0, 80),
        ].map((p) => objectToPage(mirrored, p));
        expect(
          objectBounds(mirrored),
          rectMoreOrLessEquals(boundsOfPoints(corners)),
        );
        final point = Offset(
          random.nextDouble() * 40,
          random.nextDouble() * 80,
        );
        expect(
          (pageToObject(object, objectToPage(object, point)) - point).distance,
          lessThan(1e-9),
        );
      }
    },
  );

  test('lasso intersects a sparse stroke whose endpoints are both outside', () {
    final stroke = NoteObject(
      id: 'ink',
      type: ObjectType.ink,
      width: 100,
      height: 1,
      points: const [InkPoint(0, 0), InkPoint(100, 0)],
    );
    expect(
      objectIntersectsLasso(stroke, [
        const Offset(40, -5),
        const Offset(60, -5),
        const Offset(60, 5),
        const Offset(40, 5),
      ]),
      isTrue,
    );
    expect(
      objectIntersectsLasso(stroke, [
        const Offset(40, 10),
        const Offset(60, 10),
        const Offset(60, 15),
      ]),
      isFalse,
    );
  });

  test('rotated hollow shapes use their contour rather than bounding box', () {
    final object = NoteObject(
      id: 'shape',
      type: ObjectType.shape,
      width: 80,
      height: 60,
      rotation: math.pi / 4,
      shape: ShapeKind.rectangle,
    );
    expect(hitTestObject(object, object.center, tolerance: 0), isFalse);
    expect(
      hitTestObject(
        object,
        objectToPage(object, const Offset(0, 30)),
        tolerance: 0,
      ),
      isTrue,
    );
    expect(
      hitTestObject(object.copyWith(fillColor: 0xff000000), object.center),
      isTrue,
    );
  });

  test(
    'uniform grid agrees with exhaustive bounds test and removes stale cells',
    () {
      final random = math.Random(54);
      final objects = List.generate(
        700,
        (i) => NoteObject(
          id: '$i',
          type: ObjectType.image,
          position: Offset(
            random.nextDouble() * 2000 - 500,
            random.nextDouble() * 2000 - 500,
          ),
          width: 20 + random.nextDouble() * 300,
          height: 20 + random.nextDouble() * 200,
          rotation: random.nextDouble() * 6,
        ),
      );
      final index = SpatialIndex()..rebuild(objects);
      for (var i = 0; i < 150; i++) {
        final region = Rect.fromLTWH(
          random.nextDouble() * 1500,
          random.nextDouble() * 1500,
          40,
          60,
        );
        final expected = objects
            .where(
              (o) =>
                  objectBounds(o).overlaps(region) ||
                  region.contains(objectBounds(o).center),
            )
            .map((o) => o.id)
            .toSet();
        expect(index.query(region), expected);
      }
      index.remove('0');
      expect(index.query(objectBounds(objects[0])).contains('0'), isFalse);
      final moved = objects[1].copyWith(position: const Offset(10000, 10000));
      index.insert(moved);
      expect(index.query(objectBounds(objects[1])).contains('1'), isFalse);
      expect(index.query(objectBounds(moved)).contains('1'), isTrue);
    },
  );

  test('huge objects and queries have bounded index allocation', () {
    final huge = NoteObject(
      id: 'huge',
      type: ObjectType.image,
      width: 100000,
      height: 100000,
    );
    final index = SpatialIndex()..insert(huge);
    expect(index.query(const Rect.fromLTWH(5, 5, 1, 1)), {'huge'});
    expect(
      index.query(const Rect.fromLTWH(-500000, -500000, 1000000, 1000000)),
      {'huge'},
    );
    index.remove('huge');
    expect(index.length, 0);
  });
}

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

NoteObject line({String id = 'ink', bool locked = false}) => createInkStroke(
  const [InkPoint(0, 50, time: 0), InkPoint(100, 50, time: 100)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 2),
  id: id,
).copyWith(locked: locked);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local eraser splits a sparse two-point line at analytic boundaries',
    () {
      final object = line();
      final result = eraseInkObjects(
        [object],
        [const Offset(50, 50)],
        radius: 9,
      );
      expect(result.changed, isTrue);
      expect(result.objects, hasLength(2));
      final left = result.objects.first, right = result.objects.last;
      expect(objectToPage(left, left.points.last.offset).dx, closeTo(40, 1e-8));
      expect(
        objectToPage(right, right.points.first.offset).dx,
        closeTo(60, 1e-8),
      );
      expect(left.points.last.time, closeTo(40, 1e-8));
      expect(right.points.first.time, closeTo(60, 1e-8));
    },
  );

  test('a swept eraser capsule deletes between sampled eraser positions', () {
    final object = createInkStroke(const [
      InkPoint(50, 0),
      InkPoint(50, 100),
    ], const BrushPreset(kind: BrushKind.ballpoint, width: 2));
    final result = eraseInkObjects(
      [object],
      [const Offset(0, 50), const Offset(100, 50)],
      radius: 4,
    );
    expect(result.objects, hasLength(2));
    expect(
      objectToPage(
        result.objects.first,
        result.objects.first.points.last.offset,
      ).dy,
      closeTo(45, 1e-8),
    );
  });

  test(
    'erasing rotated nonuniformly scaled ink preserves surviving page points',
    () {
      final object = line().copyWith(
        rotation: math.pi / 3,
        scaleX: 2,
        scaleY: 0.5,
      );
      final center = objectToPage(object, const Offset(50, 0));
      final result = eraseInkObjects([object], [center], radius: 8);
      expect(result.objects, hasLength(2));
      expect(
        (objectToPage(
                  result.objects.first,
                  result.objects.first.points.first.offset,
                ) -
                objectToPage(object, object.points.first.offset))
            .distance,
        lessThan(1e-8),
      );
      expect(
        (objectToPage(
                  result.objects.last,
                  result.objects.last.points.last.offset,
                ) -
                objectToPage(object, object.points.last.offset))
            .distance,
        lessThan(1e-8),
      );
    },
  );

  test(
    'all eraser modes preserve non-ink objects, locked strokes and source crop',
    () {
      final image = NoteObject(
        id: 'image',
        type: ObjectType.image,
        assetId: 'source',
        crop: const Rect.fromLTWH(0.2, 0.2, 0.6, 0.6),
      );
      final text = NoteObject(id: 'text', type: ObjectType.text, text: '保留');
      final shape = NoteObject(id: 'shape', type: ObjectType.shape);
      final locked = line(id: 'locked', locked: true);
      for (final whole in [false, true]) {
        final result = eraseInkObjects(
          [image, text, shape, locked, line()],
          [const Offset(50, 50)],
          radius: 200,
          wholeStroke: whole,
        );
        expect(result.objects, [image, text, shape, locked]);
        expect(result.affectedStrokes, 1);
        expect(identical(result.objects.first, image), isTrue);
      }
    },
  );

  test('unaffected ink retains identity, pressure and orientation', () {
    final object = line();
    final result = eraseInkObjects(
      [object],
      [const Offset(800, 800)],
      radius: 9,
    );
    expect(result.changed, isFalse);
    expect(identical(result.objects.first, object), isTrue);
  });

  test('single-point marks erase correctly and survive misses', () {
    final point = createInkStroke(const [
      InkPoint(10, 10),
    ], const BrushPreset(width: 4));
    expect(eraseInkObjects([point], [const Offset(10, 10)]).objects, isEmpty);
    expect(eraseInkObjects([point], [const Offset(100, 10)]).objects, [point]);
  });

  test(
    'indexed and exhaustive erasing produce the same surviving geometry',
    () {
      final objects = List.generate(
        100,
        (i) => line(id: 'i$i').copyWith(position: Offset(0, i * 10.0)),
      );
      final index = SpatialIndex()..rebuild(objects);
      final path = [const Offset(40, 200), const Offset(80, 280)];
      final a = eraseInkObjects(objects, path, radius: 5);
      final b = eraseInkObjects(objects, path, radius: 5, index: index);
      expect(a.objects.length, b.objects.length);
      expect(a.affectedStrokes, b.affectedStrokes);
      for (var i = 0; i < a.objects.length; i++) {
        expect(objectBounds(a.objects[i]), objectBounds(b.objects[i]));
      }
    },
  );

  test('five brushes react to supported pressure and tilt without NaN', () {
    for (final kind in BrushKind.values) {
      final preset = BrushPreset(kind: kind, width: 4);
      final low = inkPointWidth(
        const InkPoint(0, 0, pressure: 0.1),
        null,
        preset,
      );
      final high = inkPointWidth(
        const InkPoint(0, 0, pressure: 0.9, tilt: 1),
        null,
        preset,
      );
      expect(low.isFinite && high.isFinite, isTrue);
      if (kind != BrushKind.highlighter) expect(high, greaterThan(low));
    }
  });

  test('transform copies share immutable samples and do not mutate source', () {
    final samples = [const InkPoint(10, 20), const InkPoint(30, 40)];
    final object = createInkStroke(samples, const BrushPreset());
    final moved = object.copyWith(position: const Offset(200, 200));
    expect(identical(object.points, moved.points), isTrue);
    samples.clear();
    expect(object.points.length, 2);
    expect(
      () => object.points.add(const InkPoint(0, 0)),
      throwsUnsupportedError,
    );
  });

  test(
    'highlighter joins and self-crossings have one opacity composite',
    () async {
      final object = NoteObject(
        id: 'marker',
        type: ObjectType.ink,
        brush: BrushKind.highlighter,
        strokeWidth: 12,
        width: 100,
        height: 100,
        color: 0xffffcc00,
        points: const [
          InkPoint(10, 50),
          InkPoint(90, 50),
          InkPoint(50, 50),
          InkPoint(50, 10),
          InkPoint(50, 90),
        ],
      );
      final recorder = PictureRecorder();
      paintInk(Canvas(recorder), object);
      final picture = recorder.endRecording();
      final image = await picture.toImage(100, 100);
      final data = await image.toByteData(format: ImageByteFormat.rawRgba);
      final bytes = data!.buffer.asUint8List();
      final centerAlpha = bytes[(50 * 100 + 50) * 4 + 3];
      final straightAlpha = bytes[(50 * 100 + 25) * 4 + 3];
      expect(centerAlpha, closeTo(255 * 0.38, 2));
      expect(centerAlpha, straightAlpha);
      image.dispose();
      picture.dispose();
    },
  );

  test(
    'tilted nib changes its section with azimuth rather than only width',
    () {
      final horizontal = NoteObject(
        id: 'nib',
        type: ObjectType.ink,
        brush: BrushKind.brush,
        strokeWidth: 12,
        points: const [InkPoint(30, 30, pressure: 0.8, tilt: 1.3)],
      );
      final vertical = horizontal.copyWith(
        points: const [
          InkPoint(30, 30, pressure: 0.8, tilt: 1.3, orientation: math.pi / 2),
        ],
      );
      final a = buildInkOutline(horizontal).getBounds(),
          b = buildInkOutline(vertical).getBounds();
      expect(a.width, greaterThan(a.height * 2));
      expect(b.height, greaterThan(b.width * 2));
      expect(a.width, closeTo(b.height, 0.01));
      expect(a.height, closeTo(b.width, 0.01));
    },
  );
}

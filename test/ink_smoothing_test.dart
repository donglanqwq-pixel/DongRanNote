import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

const _brush = BrushPreset(
  kind: BrushKind.ballpoint,
  width: 2,
  pressureEnabled: false,
  speedEnabled: false,
  tiltEnabled: false,
);
const _corner = [
  InkPoint(20, 20, time: 0),
  InkPoint(80, 20, time: 10),
  InkPoint(80, 80, time: 20),
];

NoteObject _object(List<InkPoint> points, {BrushPreset brush = _brush}) =>
    NoteObject(
      id: 'curve',
      type: ObjectType.ink,
      width: 140,
      height: 120,
      points: points,
      brush: brush.kind,
      strokeWidth: brush.width,
      color: brush.color,
      opacity: brush.opacity,
      pressureEnabled: brush.pressureEnabled,
      speedEnabled: brush.speedEnabled,
      tiltEnabled: brush.tiltEnabled,
      inkVersion: brush.inkVersion,
    );

Future<Uint8List> _pixels(Path path, {double opacity = 1}) async {
  final recorder = PictureRecorder();
  Canvas(recorder).drawPath(
    path,
    Paint()
      ..isAntiAlias = true
      ..color = const Color(0xff333333).withValues(alpha: opacity),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(160, 140);
  final data = await image.toByteData(format: ImageByteFormat.rawRgba);
  final bytes = Uint8List.fromList(data!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'round pen edges preserve the reference ellipse at any azimuth',
    () async {
      const points = [
        InkPoint(12, 25, pressure: .12, tilt: .3, orientation: -1.4, time: 0),
        InkPoint(96, 80, pressure: .93, tilt: 1.2, orientation: 2.6, time: 9),
        InkPoint(14, 27, pressure: .34, tilt: .8, orientation: -.7, time: 17),
      ];
      for (final kind in [BrushKind.fountain, BrushKind.ballpoint]) {
        final brush = BrushPreset(kind: kind, width: 8, smoothing: 0);
        final ref = Path(), live = InkOutlineBuilder(brush);
        double lastWidth = 0;
        for (var i = 0; i < points.length; i++) {
          final p = points[i], prev = i > 0 ? points[i - 1] : null;
          final width = inkPointWidth(p, prev, brush);
          expect(inkNibMinorRatio(p, brush), 1);
          ref.addOval(Rect.fromCircle(center: p.offset, radius: width / 2));
          if (prev != null) {
            final d = p.offset - prev.offset;
            final n = Offset(-d.dy, d.dx) / d.distance;
            final a = inkNibSupport(prev, lastWidth, n, brush);
            final b = inkNibSupport(p, width, n, brush);
            ref.addPolygon([
              prev.offset - a,
              p.offset - b,
              p.offset + b,
              prev.offset + a,
            ], true);
          }
          lastWidth = width;
          live.add(p);
        }
        expect(
          await _pixels(live.path, opacity: .35),
          await _pixels(ref, opacity: .35),
        );
      }
    },
  );
  test('sparse corner is a quadratic curve, not the old angular polyline', () {
    final object = _object(_corner);
    final display = inkDisplaySamples(object);
    // Exact t=.5 of Q((50,20), (80,20), (80,50)).
    const middle = Offset(72.5, 27.5);
    expect(
      display.any((sample) => (sample.point.offset - middle).distance < 1e-9),
      isTrue,
    );
    final path = buildInkOutline(object);
    expect(path.contains(middle), isTrue);
    expect(path.contains(const Offset(80, 20)), isFalse);
    expect(display.first.point.offset, _corner.first.offset);
    expect(display.last.point.offset, _corner.last.offset);
    expect(object.points, _corner);
  });

  test(
    'quadratic neighbors share tangents and stay inside the sample hull',
    () {
      final raw = [
        for (final point in _corner) InkDisplaySample(point, 2),
        const InkDisplaySample(InkPoint(120, 100), 2),
      ];
      final a = InkBezierSegment(
        InkDisplaySample.lerp(raw[0], raw[1], 0.5),
        raw[1],
        InkDisplaySample.lerp(raw[1], raw[2], 0.5),
      );
      final b = InkBezierSegment(
        a.end,
        raw[2],
        InkDisplaySample.lerp(raw[2], raw[3], 0.5),
      );
      expect(
        (a.end.point.offset - a.control.point.offset) * 2,
        (b.control.point.offset - b.start.point.offset) * 2,
      );
      for (final curve in [a, b]) {
        final hull = boundsOfPoints([
          curve.start.point.offset,
          curve.control.point.offset,
          curve.end.point.offset,
        ]).inflate(1e-8);
        for (final sample in curve.samples) {
          expect(hull.contains(sample.point.offset), isTrue);
        }
        expect(
          curve.chordError / math.pow(curve.subdivisions, 2),
          lessThanOrEqualTo(InkBezierSegment.targetError),
        );
      }
    },
  );

  test('pressure, speed and wrapped azimuth use original hardware inputs', () {
    const brush = BrushPreset(kind: BrushKind.brush, width: 8);
    const points = [
      InkPoint(20, 20, time: 0, pressure: 0.2, tilt: 0.5, orientation: 6.2),
      InkPoint(80, 20, time: 10, pressure: 0.9, tilt: 1.2, orientation: 0.05),
      InkPoint(80, 80, time: 20, pressure: 0.4, tilt: 0.8, orientation: 0.1),
    ];
    final object = createInkStroke(points, brush);
    final snapshot = jsonEncode(object.toJson());
    final rawWidths = [
      for (var i = 0; i < points.length; i++)
        inkPointWidth(points[i], i == 0 ? null : points[i - 1], brush),
    ];
    final display = inkDisplaySamples(object);
    final midpoint = display.singleWhere(
      (sample) =>
          (sample.point.offset - const Offset(52.5, 7.5)).distance < 1e-8,
    );
    expect(
      midpoint.width,
      closeTo(
        rawWidths[0] * 0.125 + rawWidths[1] * 0.75 + rawWidths[2] * 0.125,
        1e-8,
      ),
    );
    expect(
      midpoint.point.pressure,
      closeTo(0.2 * .125 + .9 * .75 + .4 * .125, 1e-8),
    );
    expect(
      display.every((sample) => math.cos(sample.point.orientation) > .98),
      isTrue,
    );
    expect(jsonEncode(object.toJson()), snapshot);
    for (var i = 0; i < points.length; i++) {
      expect(
        object.points[i].translated(const Offset(20, 20)).toJson(),
        points[i].toJson(),
      );
    }
    final decoded = NoteObject.fromJson(jsonDecode(snapshot));
    expect(
      decoded.points.map((point) => point.toJson()).toList(),
      object.points.map((point) => point.toJson()).toList(),
    );
  });

  test(
    'live incremental outline and committed mesh have identical pixels',
    () async {
      const points = [
        InkPoint(12, 26, time: 0, pressure: .2),
        InkPoint(42, 14, time: 4, pressure: .6, tilt: .8, orientation: 6.2),
        InkPoint(82, 56, time: 8, pressure: .9, tilt: 1, orientation: .1),
        InkPoint(34, 86, time: 12, pressure: .4),
        InkPoint(116, 100, time: 16, pressure: .8),
        InkPoint(116, 100, time: 24, pressure: .8),
      ];
      for (final kind in BrushKind.values) {
        final brush = BrushPreset(kind: kind, width: 7);
        final builder = InkOutlineBuilder(brush);
        for (var i = 0; i < points.length; i++) {
          builder.add(points[i]);
          final before = builder.path;
          expect(identical(builder.path, before), isTrue);
          final committed = buildInkOutline(
            _object(points.sublist(0, i + 1), brush: brush),
          );
          final opacity = kind == BrushKind.highlighter ? .38 : .8;
          expect(
            await _pixels(before, opacity: opacity),
            await _pixels(committed, opacity: opacity),
            reason: '$kind sample $i',
          );
        }
      }
    },
  );

  test(
    'a time-only pointer-up duplicate neither fattens nor moves the tip',
    () async {
      const brush = BrushPreset(kind: BrushKind.brush, width: 8);
      const points = [
        InkPoint(20, 20, time: 0, pressure: .8),
        InkPoint(110, 30, time: 3, pressure: .8),
      ];
      final withUp = [...points, points.last.copyWith(time: 10)];
      expect(
        await _pixels(buildInkOutline(_object(points, brush: brush))),
        await _pixels(buildInkOutline(_object(withUp, brush: brush))),
      );
      final stationaryPressure = [
        ...points,
        points.last.copyWith(time: 10, pressure: 1),
      ];
      expect(
        inkDisplaySamples(_object(stationaryPressure, brush: brush)).last.width,
        greaterThan(
          inkDisplaySamples(_object(points, brush: brush)).last.width,
        ),
      );
      expect(_object(withUp, brush: brush).points.length, 3);
    },
  );

  test('dots, short marks, reversals and extreme gaps remain finite and bounded', () {
    for (final points in <List<InkPoint>>[
      [const InkPoint(40, 40)],
      [const InkPoint(40, 40), const InkPoint(40.001, 40.002)],
      [const InkPoint(20, 50), const InkPoint(100, 50), const InkPoint(20, 50)],
      [
        const InkPoint(20, 50),
        const InkPoint(100, 50),
        const InkPoint(100, 50),
        const InkPoint(20, 50),
      ],
      [
        const InkPoint(0, 0),
        const InkPoint(1000000, 1000000),
        const InkPoint(-1000000, 0),
      ],
    ]) {
      final object = createInkStroke(points, _brush);
      final display = inkDisplaySamples(object);
      final originalBounds = boundsOfPoints(
        object.points.map((point) => point.offset),
      ).inflate(1e-7);
      for (final sample in display) {
        expect(
          sample.point.x.isFinite &&
              sample.point.y.isFinite &&
              sample.width.isFinite,
          isTrue,
        );
        expect(originalBounds.contains(sample.point.offset), isTrue);
      }
      final pathBounds = buildInkOutline(object)
          .getBounds()
          .shift(object.position);
      // Skia stores Path coordinates as float32. At million-pixel positions its
      // rounding error can exceed 0.01px; this allowance is numerical only.
      final allowed = objectBounds(object)
          .inflate(points.any((p) => p.x.abs() > 10000) ? .2 : 1e-6);
      expect(allowed.contains(pathBounds.topLeft), isTrue);
      expect(allowed.contains(pathBounds.bottomRight), isTrue);
      expect(display.length, lessThanOrEqualTo(64 * points.length + 2));
    }
  });

  test(
    'selection and whole-stroke erasing follow the rounded visible corner',
    () {
      final object = _object(_corner);
      const visible = Offset(72.5, 27.5), oldCorner = Offset(80, 20);
      expect(hitTestObject(object, visible, tolerance: 0), isTrue);
      expect(hitTestObject(object, oldCorner, tolerance: 0), isFalse);
      List<Offset> lassoAround(Offset point) => [
        point + const Offset(-1, -1),
        point + const Offset(1, -1),
        point + const Offset(1, 1),
        point + const Offset(-1, 1),
      ];
      expect(objectIntersectsLasso(object, lassoAround(visible)), isTrue);
      expect(objectIntersectsLasso(object, lassoAround(oldCorner)), isFalse);
      expect(
        eraseInkObjects(
          [object],
          [visible],
          radius: .8,
          wholeStroke: true,
        ).objects,
        isEmpty,
      );
      final miss = eraseInkObjects(
        [object],
        [oldCorner],
        radius: .8,
        wholeStroke: true,
      );
      expect(miss.changed, isFalse);
      expect(identical(miss.objects.single, object), isTrue);
      final clipped = eraseInkObjects([object], [visible], radius: 2);
      expect(clipped.objects.length, greaterThanOrEqualTo(2));
      for (final fragment in clipped.objects) {
        expect(
          buildInkOutline(fragment).contains(pageToObject(fragment, visible)),
          isFalse,
        );
      }
      expect(object.points, _corner);
    },
  );

  test(
    'incremental construction does bounded work and resets without stale ink',
    () {
      final builder = InkOutlineBuilder(_brush);
      final timer = Stopwatch()..start();
      const count = 5000;
      for (var i = 0; i < count; i++) {
        final previousWork = builder.geometryEdges;
        builder.add(
          InkPoint(i * 0.7, 40 + math.sin(i * .19) * 20, time: i * 4),
        );
        expect(builder.geometryEdges - previousWork, lessThanOrEqualTo(65));
      }
      timer.stop();
      expect(builder.sampleCount, count);
      expect(builder.geometryEdges, lessThanOrEqualTo(count * 65));
      // Numeric construction only. Rendering still traverses the visible path;
      // this measurement is not a device latency or Apple Pencil claim.
      final measurements = jsonEncode({
        'samples': count,
        'emittedEdges': builder.geometryEdges,
        'constructionUs': timer.elapsedMicroseconds,
      });
      // ignore: avoid_print
      print('INK_GEOMETRY_BENCHMARK $measurements');
      builder.clear();
      expect(builder.sampleCount, 0);
      expect(builder.path.getBounds(), Rect.zero);
      builder.add(const InkPoint(10, 10));
      expect(builder.path.contains(const Offset(10, 10)), isTrue);
      expect(builder.path.contains(const Offset(100, 40)), isFalse);
    },
  );
}

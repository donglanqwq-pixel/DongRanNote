import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/core/ink_compaction.dart';
import 'package:lightweight_notes/core/models.dart';

Future<Uint8List> pixels(
  List<InkPoint> points,
  BrushPreset brush,
  bool live,
) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  if (live) {
    final outline = InkOutlineBuilder(brush);
    final grain = InkGrainBuilder(brush);
    for (final p in points) {
      outline.add(p);
      grain.add(p);
    }
    paintInkOutline(canvas, outline, brush);
    final paint = Paint()
      ..isAntiAlias = true
      ..color = Color(brush.color).withValues(alpha: inkOpacity(brush) * .2);
    for (final dot in grain.dots) {
      canvas.drawCircle(dot.$1, dot.$2, paint);
    }
  } else {
    final object = createInkStroke(points, brush);
    canvas.translate(object.position.dx, object.position.dy);
    paintInk(canvas, object);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(180, 100);
  final bytes = Uint8List.fromList(
    (await image.toByteData(format: ImageByteFormat.rawRgba))!.buffer
        .asUint8List(),
  );
  image.dispose();
  picture.dispose();
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('screen y-axis azimuth rotates into document exactly once', () {
    final view = ViewportController(
      rotation: math.pi / 2,
      translation: const Offset(200, 0),
    );
    final actions = <GestureAction>[];
    final input = InteractionCoordinator(viewport: view, onAction: actions.add);
    for (final orientation in [0.0, math.pi / 2]) {
      final down = PointerSample(
        pointer: 1,
        position: const Offset(100, 100),
        timeStamp: const Duration(milliseconds: 1),
        device: InputDevice.stylus,
        tilt: 1.4,
        orientation: orientation,
      );
      input.handleDown(down);
      input.handleMove(
        down.copyWith(
          position: const Offset(110, 100),
          timeStamp: const Duration(milliseconds: 10),
        ),
      );
      input.handleUp(
        down.copyWith(
          position: const Offset(110, 100),
          timeStamp: const Duration(milliseconds: 20),
        ),
      );
      final sample = actions.last.samples.first;
      expect(sample.orientation, orientation - math.pi / 2);
      final point = InkPoint(
        0,
        0,
        tilt: sample.tilt,
        orientation: sample.orientation,
      );
      final angle = inkNibAngle(
        point,
        const BrushPreset(kind: BrushKind.pencil),
      );
      final screenAxis = rotateOffset(
        Offset(math.cos(angle), math.sin(angle)),
        view.rotation,
      );
      expect(
        (screenAxis - Offset(-math.sin(orientation), math.cos(orientation)))
            .distance,
        lessThan(1e-8),
      );
    }
    input.dispose();
    view.dispose();
  });
  test('pencil pressure controls tone more than width; side shading follows barrel', () {
    const pencil = BrushPreset(kind: BrushKind.pencil, width: 10);
    const light = InkPoint(0, 0, pressure: .1);
    const heavy = InkPoint(0, 0, pressure: .9);
    expect(
      inkDensity(heavy, pencil),
      greaterThan(inkDensity(light, pencil) * 2.5),
    );
    expect(
      inkPointWidth(heavy, null, pencil) / inkPointWidth(light, null, pencil),
      lessThan(1.4),
    );
    final a = buildInkOutline(
      createInkStroke(const [InkPoint(30, 30, tilt: 1.5)], pencil),
    ).getBounds();
    final b = buildInkOutline(
      createInkStroke(const [
        InkPoint(30, 30, tilt: 1.5, orientation: math.pi / 2),
      ], pencil),
    ).getBounds();
    expect(a.height, greaterThan(a.width * 2));
    expect(b.width, closeTo(a.height, .001));
    final disabled = pencil.copyWith(
      pressureEnabled: false,
      tiltEnabled: false,
    );
    expect(inkDensity(light, disabled), inkDensity(heavy, disabled));
    expect(
      inkPointWidth(light, null, disabled),
      inkPointWidth(heavy, null, disabled),
    );
    expect(
      inkDensity(const InkPoint(0, 0), pencil),
      inkDensity(const InkPoint(0, 0, pressure: .5, tilt: 0), pencil),
    );
  });
  test('heavy pressure survives fast fountain and brush movement', () {
    for (final kind in [BrushKind.fountain, BrushKind.brush]) {
      final brush = BrushPreset(kind: kind);
      const p = InkPoint(100, 0, time: 1, pressure: 1);
      expect(
        inkPointWidth(p, const InkPoint(0, 0), brush),
        greaterThan(inkPointWidth(p, null, brush) * .9),
      );
      final slow = inkPointWidth(p.copyWith(pressure: .1), null, brush);
      final fast = inkPointWidth(
        p.copyWith(pressure: .1),
        const InkPoint(0, 0),
        brush,
      );
      expect(fast, lessThan(slow));
    }
    const stable = BrushPreset(kind: BrushKind.ballpoint);
    expect(
      inkPointWidth(const InkPoint(0, 0, pressure: .9), null, stable) /
          inkPointWidth(const InkPoint(0, 0, pressure: .1), null, stable),
      lessThan(1.11),
    );
  });
  test('fountain responds visibly to ordinary document speed without losing heavy body', () {
    const brush = BrushPreset(kind: BrushKind.fountain);
    double width(double speed, double pressure) => inkPointWidth(
      InkPoint(speed * 10, 0, time: 10, pressure: pressure),
      const InkPoint(0, 0),
      brush,
    );
    expect(width(3, .45) / width(.2, .45), inInclusiveRange(.80, .9));
    expect(width(3, 1) / width(.2, 1), greaterThan(.94));
    final disabled = brush.copyWith(speedEnabled: false);
    expect(
      inkPointWidth(
        const InkPoint(30, 0, time: 10, pressure: .45),
        const InkPoint(0, 0),
        disabled,
      ),
      inkPointWidth(
        const InkPoint(2, 0, time: 10, pressure: .45),
        const InkPoint(0, 0),
        disabled,
      ),
    );
  });
  test('material version follows copy, recreate, erase and serialization', () {
    const brush = BrushPreset(kind: BrushKind.pencil, width: 8);
    final fresh = createInkStroke(const [
      InkPoint(0, 30),
      InkPoint(100, 30),
    ], brush);
    final json = fresh.toJson()..remove('inkVersion');
    final old = NoteObject.fromJson(json);
    expect(old.inkVersion, 1);
    expect(fresh.inkVersion, currentInkVersion);
    for (final o in [fresh, old]) {
      expect(NoteObject.fromJson(o.toJson()).inkVersion, o.inkVersion);
      expect(o.clone().brushPreset.inkVersion, o.inkVersion);
      expect(createInkStroke(o.points, o.brushPreset).inkVersion, o.inkVersion);
      expect(
        eraseInkObjects(
          [o],
          [const Offset(50, 30)],
          radius: 3,
        ).objects.every((f) => f.inkVersion == o.inkVersion),
        isTrue,
      );
      final compact = InkCompaction.compact(o);
      expect(compact.points, o.points);
      expect(compact.inkCompacted, isTrue);
    }
    expect(
      inkPointWidth(const InkPoint(0, 0, pressure: .1), null, old.brushPreset),
      closeTo(8 * (.5 + .1 * .75), 1e-10),
    );
  });
  test(
    'varying pencil tone and grain match live and committed pixels',
    () async {
      for (final pressure in [true, false]) {
        final brush = BrushPreset(
          kind: BrushKind.pencil,
          width: 10,
          opacity: .7,
          pressureEnabled: pressure,
        );
        final points = [
          for (var i = 0; i < 24; i++)
            InkPoint(
              20 + i * 6,
              50,
              time: i * 8,
              pressure: i / 23,
              tilt: i / 23 * 1.5,
              orientation: 1.2,
            ),
        ];
        expect(
          await pixels(points, brush, true),
          await pixels(points, brush, false),
        );
      }
    },
  );
}

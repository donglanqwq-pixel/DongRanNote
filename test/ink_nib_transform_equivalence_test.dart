import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

// Original oval transformation retained only as an independent numerical oracle.
void originalNib(Path path, InkPoint point, double width, BrushPreset brush) {
  final radius = width / 2, minor = radius * inkNibMinorRatio(point, brush);
  if ((radius - minor).abs() < .00001) {
    path.addOval(Rect.fromCircle(center: point.offset, radius: radius));
    return;
  }
  final c = math.cos(inkNibAngle(point, brush)),
      s = math.sin(inkNibAngle(point, brush));
  final ellipse = Path()
    ..addOval(Rect.fromLTRB(-radius, -minor, radius, minor));
  path.addPath(
    ellipse.transform(
      Float64List.fromList([
        c,
        s,
        0,
        0,
        -s,
        c,
        0,
        0,
        0,
        0,
        1,
        0,
        point.x,
        point.y,
        0,
        1,
      ]),
    ),
    Offset.zero,
  );
}

Path originalOutline(NoteObject object) {
  final path = Path(), brush = object.brushPreset;
  InkDisplaySample? prior;
  for (final sample in inkDisplaySamples(object)) {
    final point = sample.point;
    originalNib(path, point, sample.width, brush);
    if (prior != null) {
      final previous = prior.point, delta = point.offset - previous.offset;
      if (delta.distance >= .00001) {
        final normal = Offset(-delta.dy, delta.dx) / delta.distance;
        final round =
            brush.kind == BrushKind.fountain ||
            brush.kind == BrushKind.ballpoint;
        final a = round
            ? normal * (prior.width / 2)
            : inkNibSupport(previous, prior.width, normal, brush);
        final b = round
            ? normal * (sample.width / 2)
            : inkNibSupport(point, sample.width, normal, brush);
        path.moveTo(previous.x - a.dx, previous.y - a.dy);
        path.lineTo(point.x - b.dx, point.y - b.dy);
        path.lineTo(point.x + b.dx, point.y + b.dy);
        path.lineTo(previous.x + a.dx, previous.y + a.dy);
        path.close();
      }
    }
    prior = sample;
  }
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'native oval append preserves original outline metrics and intersections',
    () {
      final random = math.Random(231123);
      for (var i = 0; i < 100; i++) {
        final kind = [
          BrushKind.pencil,
          BrushKind.brush,
          BrushKind.fountain,
          BrushKind.ballpoint,
        ][i % 4];
        final brush = BrushPreset(
          kind: kind,
          inkVersion: [1, 3, 4, 7, 10][i % 5],
          width: .1 + random.nextDouble() * 25,
          smoothing: i % 3 * .3,
          tiltEnabled: i % 7 != 0,
          pressureEnabled: i % 9 != 0,
        );
        final object = createInkStroke([
          for (var j = 0; j < 8; j++)
            InkPoint(
              random.nextDouble() * 100 - 50,
              random.nextDouble() * 100 - 50,
              pressure: random.nextDouble(),
              tilt: random.nextDouble() * math.pi / 2,
              orientation: random.nextDouble() * math.pi * 6 - math.pi * 3,
              time: j * .01,
            ),
        ], brush);
        final a = originalOutline(object), b = buildInkOutline(object);
        expect(b.getBounds(), a.getBounds());
        final am = a.computeMetrics().toList(),
            bm = b.computeMetrics().toList();
        expect(bm.length, am.length);
        for (var j = 0; j < am.length; j++) {
          expect(bm[j].length, am[j].length);
          expect(bm[j].isClosed, am[j].isClosed);
          for (final f in [.1, .5, .9]) {
            final at = am[j].getTangentForOffset(am[j].length * f),
                bt = bm[j].getTangentForOffset(bm[j].length * f);
            expect(bt?.position, at?.position);
            expect(bt?.vector, at?.vector);
          }
        }
        final clip = Path()
          ..addRect(Rect.fromLTWH(i % 10 * 3.0, i % 7 * 4.0, 25, 30));
        final ap = Path.combine(PathOperation.intersect, a, clip),
            bp = Path.combine(PathOperation.intersect, b, clip);
        expect(bp.getBounds(), ap.getBounds());
        expect(
          bp.computeMetrics().map((m) => m.length),
          ap.computeMetrics().map((m) => m.length),
        );
      }
    },
  );
}

// Procedural geometry only; no private notebook samples or object identifiers.
import 'dart:math' as math;
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as previous;

import '../datasets/processed/external-continuation-20261120/local-envelope-candidate-v5/candidate_eraser.dart';

const trace = [
  Offset(0, 0),
  Offset(200, 0),
  Offset(0, 20),
  Offset(200, 40),
  Offset(0, 60),
  Offset(130, 80),
  Offset(0, 100),
  Offset(200, 120),
  Offset(0, 140),
];
NoteObject ink(String id, List<Offset> points, {double width = 1.6}) =>
    createInkStroke(
      [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
      BrushPreset(kind: BrushKind.ballpoint, width: width, smoothing: 0),
      id: id,
    );
List<Offset> body(double x, double y) => [
  Offset(x, y),
  Offset(x + 2, y + 10),
  Offset(x + 12, y + 12),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'broad sweep preserves an unsupported two-body formula in its notch',
    () {
      final targets = [
        for (final y in [20.0, 50.0, 80.0, 110.0])
          for (final x in [25.0, 55.0, 85.0, 115.0])
            ink('target-$x-$y', body(x, y)),
      ];
      final neighbors = [
        ink('neighbor-a', body(173, 74)),
        ink('neighbor-b', body(192, 74)),
      ];
      final original = [...targets, ...neighbors];
      final result = eraseScribbleInk(original, trace);
      expect(result.aborted, false);
      expect(
        result.objects.map((o) => o.id),
        containsAll(neighbors.map((o) => o.id)),
      );
      expect(result.objects, neighbors);
      expect(result.affectedStrokes, targets.length);
      final expected = result.objects.map((o) => o.id).toSet();
      final diagnostics = <Map<String, dynamic>>[];
      for (final (angle, scale) in [(0.0, 1.0), (.3, 2.0), (1.7, .6)]) {
        Offset transform(Offset p) => Offset(
          (p.dx * math.cos(angle) - p.dy * math.sin(angle)) * scale + 300,
          (p.dx * math.sin(angle) + p.dy * math.cos(angle)) * scale + 300,
        );
        final copy = [
          for (final o in original)
            ink(o.id, [
              for (final p in o.points) transform(objectToPage(o, p.offset)),
            ], width: 1.6 * scale),
        ];
        final path = [
          for (var i = 1; i < trace.length; i++)
            for (final t in [0.0, .2, .5, .8, 1.0, 1.0])
              transform(Offset.lerp(trace[i - 1], trace[i], t)!),
        ];
        final next = eraseScribbleInk(copy, path);
        final old = previous.eraseScribbleInk(copy, path);
        expect(next.aborted, false);
        diagnostics.add({
          'angle': angle,
          'scale': scale,
          'baseline': old.objects.map((o) => o.id).toList(),
          'candidate': next.objects.map((o) => o.id).toList(),
        });
      }
      print(jsonEncode(diagnostics));
      expect(
        diagnostics.every(
          (r) => (r['candidate'] as List).toSet().containsAll(expected),
        ),
        true,
      );
    },
  );
}

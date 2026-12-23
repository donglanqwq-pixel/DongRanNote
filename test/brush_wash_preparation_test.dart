import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink_wash.dart';
import 'package:lightweight_notes/core/ink_smoothing.dart';
import 'package:lightweight_notes/core/models.dart';

List<double>? values(InkDisplaySample? s) => s == null
    ? null
    : [
        s.point.x,
        s.point.y,
        s.point.pressure,
        s.point.tilt,
        s.point.orientation,
        s.point.time,
        s.width,
      ];
InkDisplaySample sample(List<dynamic> row) => InkDisplaySample(
  InkPoint(
    (row[0] as num).toDouble(),
    (row[1] as num).toDouble(),
    pressure: (row[2] as num).toDouble(),
    tilt: (row[3] as num).toDouble(),
    orientation: (row[4] as num).toDouble(),
    time: (row[5] as num).toDouble(),
  ),
  (row[6] as num).toDouble(),
);
void main() {
  test('wash preparation retains the original contours at clip boundaries', () {
    final cases = jsonDecode(
      File('test/fixtures/brush_wash_edges.json').readAsStringSync(),
    ) as List;
    for (final row in cases) {
      final brush = BrushPreset(
        kind: BrushKind.brush,
        width: 7,
        inkVersion: row['version'] as int,
      );
      final current = sample(row['current']),
          previous = row['previous'] == null ? null : sample(row['previous']);
      final origin = Offset(
        (row['origin'][0] as num).toDouble(),
        (row['origin'][1] as num).toDouble(),
      );
      final segment = BrushWashSegment(current, previous, brush, origin);
      for (var i = 0; i < (row['levels'] as List).length; i++) {
        final edge = segment.at((row['levels'][i] as num).toDouble()),
            expected = row['expected'][i];
        expect(edge == null, expected == null);
        if (edge == null) continue;
        for (var endpoint = 0; endpoint < 2; endpoint++) {
          final actual = values(endpoint == 0 ? edge.$1 : edge.$2),
              wanted = expected[endpoint] as List?;
          expect(actual == null, wanted == null);
          if (actual == null || wanted == null) continue;
          for (var field = 0; field < actual.length; field++) {
            expect(
              actual[field],
              closeTo((wanted[field] as num).toDouble(), 1e-11),
            );
          }
        }
      }
    }
  });
  test('prepared and one-shot contours agree across pressure and tilt response versions', () {
    final random = math.Random(81120);
    InkDisplaySample point() => InkDisplaySample(
      InkPoint(
        random.nextDouble() * 200 - 100,
        random.nextDouble() * 200 - 100,
        pressure: random.nextDouble(),
        tilt: random.nextDouble() * math.pi / 2,
        orientation: random.nextDouble() * math.pi * 6 - math.pi * 3,
        time: random.nextDouble(),
      ),
      random.nextDouble() * 40 + .1,
    );
    for (final version in [4, 5, 6, 7, 8, 9, 10]) {
      for (var trial = 0; trial < 80; trial++) {
        final brush = BrushPreset(
          kind: BrushKind.brush,
          inkVersion: version,
          width: .1 + random.nextDouble() * 45,
          pressureEnabled: trial % 7 != 0,
          tiltEnabled: trial % 9 != 0,
          tiltShading: trial % 11 != 0,
        );
        final b = point(), a = trial % 8 == 0 ? null : point();
        final origin = Offset(
          random.nextDouble() * 70,
          random.nextDouble() * 70,
        );
        final segment = BrushWashSegment(b, a, brush, origin);
        for (final level in brushWashLevels) {
          final prepared = segment.at(level),
              single = brushWashEdge(b, a, brush, origin, level);
          expect(prepared == null, single == null);
          if (prepared != null && single != null) {
            expect(values(prepared.$1), values(single.$1));
            expect(values(prepared.$2), values(single.$2));
          }
        }
      }
    }
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink_smoothing.dart';
import 'package:lightweight_notes/core/models.dart';

InkDisplaySample sample(List<dynamic> values) => InkDisplaySample(
  InkPoint(
    (values[0] as num).toDouble(),
    (values[1] as num).toDouble(),
    pressure: (values[2] as num).toDouble(),
    tilt: (values[3] as num).toDouble(),
    orientation: (values[4] as num).toDouble(),
    time: (values[5] as num).toDouble(),
  ),
  (values[6] as num).toDouble(),
);
void main() {
  test(
    'paper grain rectangles retain the original values and traversal order',
    () {
      final cases = jsonDecode(
        File('test/fixtures/ink_paper_grains.json').readAsStringSync(),
      ) as List;
      for (final row in cases) {
        final brush = BrushPreset(
          kind: BrushKind.pencil,
          inkVersion: row['version'] as int,
          width: (row['brushWidth'] as num).toDouble(),
          pressureEnabled: row['pressureEnabled'] as bool,
          tiltEnabled: row['tiltEnabled'] as bool,
        );
        final current = sample(row['current']),
            previous = row['previous'] == null ? null : sample(row['previous']);
        final origin = Offset(
          (row['origin'][0] as num).toDouble(),
          (row['origin'][1] as num).toDouble(),
        );
        final actual = inkPaperGrains(
              current,
              previous,
              brush,
              origin,
            ).toList(),
            expected = row['rectangles'] as List;
        expect(actual.length, expected.length);
        for (var i = 0; i < actual.length; i++) {
          final rect = actual[i];
          final values = [rect.left, rect.top, rect.right, rect.bottom];
          for (var j = 0; j < 4; j++) {
            expect(
              values[j],
              closeTo((expected[i][j] as num).toDouble(), 1e-12),
            );
          }
        }
      }
    },
  );
  test(
    'large imported gaps keep the original bounded lattice and finite grains',
    () {
      const brush = BrushPreset(
        kind: BrushKind.pencil,
        inkVersion: 10,
        width: 8,
      );
      for (final end in [
        const Offset(1000000, 0),
        const Offset(0, -1000000),
        Offset.zero,
      ]) {
        final grains = inkPaperGrains(
          InkDisplaySample(
            InkPoint(end.dx, end.dy, pressure: .8, tilt: 1.4, orientation: 1.1),
            40,
          ),
          const InkDisplaySample(InkPoint(0, 0, pressure: .2, tilt: .3), 15),
          brush,
          Offset.zero,
        ).toList();
        expect(grains.length, lessThanOrEqualTo(256 * 96));
        expect(grains.every((rect) => rect.isFinite), isTrue);
      }
    },
  );
}

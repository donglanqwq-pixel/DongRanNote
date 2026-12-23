import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/viewport.dart';

void main() {
  test('isotropic star retains rotation invariant features', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final path = <Offset>[
      Offset.zero,
      for (var arm = 0; arm < 5; arm++) ...[
        Offset(
          80 * math.cos(arm * 2 * math.pi / 5),
          80 * math.sin(arm * 2 * math.pi / 5),
        ),
        Offset.zero,
      ],
    ];
    final baseline = recognizer.classify(path);
    final outcomes = <String>[];
    for (var d = 0; d < 360; d += 7) {
      final rotated = path
          .map((p) => rotateOffset(p, d * math.pi / 180))
          .toList();
      final result = recognizer.classify(rotated);
      outcomes.add('$d ${result.isErase} ${result.features!.reversals}');
    }
    final evidence = File(
      'artifacts/reports/verification/scribble-intent/rotation-probe.txt',
    );
    evidence.parent.createSync(recursive: true);
    evidence.writeAsStringSync(outcomes.join('\n'));
    expect(
      outcomes.map((line) => line.split(' ').skip(1).join(' ')).toSet(),
      hasLength(1),
      reason: outcomes.join('\n'),
    );
    expect(baseline.features, isNotNull);
  });
}

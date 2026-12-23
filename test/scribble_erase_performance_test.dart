import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('dense overlapping stroke deletion benchmark', () {
    for (final count in [100, 500, 1500]) {
      final objects = List.generate(
        3,
        (s) => createInkStroke(
          [
            for (var i = 0; i < count; i++)
              InkPoint(
                i * 100 / count,
                50 + math.sin(i / count * 30) * 10 + s,
                time: i * 1.0,
              ),
          ],
          const BrushPreset(width: 3),
          id: 's$s',
        ),
      );
      final times = <int>[];
      for (var k = 0; k < 7; k++) {
        final timer = Stopwatch()..start();
        final r = eraseScribbleInk(objects, const [
          Offset(-10, 20),
          Offset(120, 20),
          Offset(120, 80),
          Offset(-10, 80),
        ]);
        timer.stop();
        expect(r.objects, isEmpty);
        if (k > 1) times.add(timer.elapsedMicroseconds);
      }
      times.sort();
      // ignore: avoid_print
      print(
        'ERASE_BENCH points=$count median_us=${times[2]} max_us=${times.last}',
      );
    }
  });
}

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('outline pieces preserve dense reversing variable-nib coverage', () {
    for (final kind in BrushKind.values) {
      final object = createInkStroke([
        for (var i = 0; i < 61; i++)
          InkPoint(
            50 + 25 * math.sin(i * .47),
            50 + 22 * math.cos(i * .23),
            time: i * 8.0,
            pressure: .1 + (i % 9) * .1,
            tilt: (i % 5) * .3,
            orientation: i * .3,
          ),
      ], BrushPreset(kind: kind, width: 8));
      final whole = buildInkOutline(object);
      final samples = inkDisplaySamples(object);
      for (final size in [1, 7, 16, 31, samples.length, samples.length + 1]) {
        final pieces = buildInkOutlinePieces(
          samples,
          object.brushPreset,
          samplesPerPiece: size,
        ).toList();
        expect(pieces.length, (samples.length / size).ceil());
        // Deterministic non-integer probes avoid testing numerical boundary
        // coincidences; all reversals, nib orientations and chunk seams remain.
        for (var x = -12; x <= 70; x += 2) {
          for (var y = -12; y <= 70; y += 2) {
            final point = Offset(x + .371, y + .619);
            expect(
              pieces.any((piece) => piece.contains(point)),
              whole.contains(point),
              reason: '$kind / chunk $size / $point',
            );
          }
        }
      }
    }
  });

  test(
    'piece boundaries retain connecting edge, singleton and empty input',
    () {
      const preset = BrushPreset(width: 2);
      const samples = [
        InkDisplaySample(InkPoint(0, 0), 2),
        InkDisplaySample(InkPoint(100, 0), 2),
        InkDisplaySample(InkPoint(100, 100), 2),
      ];
      final pieces = buildInkOutlinePieces(
        samples,
        preset,
        samplesPerPiece: 1,
      ).toList();
      expect(pieces.length, 3);
      expect(pieces[1].contains(const Offset(50, 0)), isTrue);
      expect(pieces[2].contains(const Offset(100, 50)), isTrue);
      expect(pieces[0].contains(Offset.zero), isTrue);
      expect(buildInkOutlinePieces([], preset), isEmpty);
    },
  );
}

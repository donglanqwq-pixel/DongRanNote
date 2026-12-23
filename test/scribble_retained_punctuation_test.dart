import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'support/retained_punctuation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('row completion retains an unswept vertical symbol instead of borrowing its last dot', () {
    final f = retainedPunctuationFixture();
    final objects = [...f.row, ...f.marks, f.upper];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, f.sweep);
      expect(result.aborted, false);
      expect(result.objects, hasLength(4));
      for (final object in [...f.marks, f.upper]) {
        expect(result.objects, contains(same(object)));
      }
    }
  });
  test('retained punctuation follows translated, scaled and mildly rotated source geometry', () {
    for (final scale in [.7, 1.8]) {
      for (final angle in [-.10, 0.0, .10]) {
        final f = retainedPunctuationFixture(scale: scale, angle: angle);
        final result = eraseScribbleInk([
          ...f.row,
          ...f.marks,
          f.upper,
        ], f.sweep);
        expect(result.aborted, false);
        expect(result.objects, [...f.marks, f.upper], reason: '$scale/$angle');
      }
    }
  });
  test(
    'sweeping the three-dot symbol still deletes its actual covered members',
    () {
      final f = retainedPunctuationFixture(sweepMarks: true);
      final result = eraseScribbleInk([...f.row, ...f.marks, f.upper], f.sweep);
      expect(result.aborted, false);
      expect(result.changed, true);
      for (final mark in f.marks) {
        expect(result.objects.any((o) => o.id == mark.id), false);
      }
    },
  );
}

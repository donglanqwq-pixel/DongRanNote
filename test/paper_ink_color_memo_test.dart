import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';

void main() {
  test('paper, opacity and contrast remain independent cache keys', () {
    // Fixed outputs from the original 16-step integer colour conversion.
    const rows = [
      (0xff252831, .2, 1.3, 0xff848484),
      (0xff252831, .2, 4.5, 0xffffffff),
      (0xff252831, 1.0, 1.3, 0xff3b3b3b),
      (0xff252831, 1.0, 4.5, 0xff8f8f8f),
      (0xfffffefa, .2, 1.3, 0xff111111),
      (0xfffffefa, .2, 4.5, 0xff000000),
      (0xfffffefa, 1.0, 1.3, 0xff111111),
      (0xfffffefa, 1.0, 4.5, 0xff111111),
    ];
    for (final sequence in [rows, rows.reversed]) {
      for (final row in sequence) {
        expect(
          readablePaperInk(
            0xff111111,
            row.$1,
            opacity: row.$2,
            contrast: row.$3,
          ),
          row.$4,
        );
      }
    }
    // Eviction must not change the result when returning to an earlier key.
    for (var i = 0; i < 300; i++) {
      readablePaperInk(0xff000000 | i * 12347, 0xff252831);
    }
    for (final row in rows) {
      expect(
        readablePaperInk(0xff111111, row.$1, opacity: row.$2, contrast: row.$3),
        row.$4,
      );
    }
  });
}

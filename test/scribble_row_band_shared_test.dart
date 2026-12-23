import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'support/row_band_shared.dart';

void main() {
  test(
    'isolated marks need shared row support without excluding a swept body',
    () {
      final f = rowBandSharedFixture();
      final original = [...f.targets, ...f.neighbors];
      final before = jsonEncode([for (final o in original) o.toJson()]);
      for (final source in [original, original.reversed.toList()]) {
        final result = eraseScribbleInk(source, f.path);
        expect(result.aborted, false);
        expect(result.objects, f.neighbors);
        expect(result.affectedStrokes, f.targets.length);
      }
      expect(jsonEncode([for (final o in original) o.toJson()]), before);
    },
  );
}

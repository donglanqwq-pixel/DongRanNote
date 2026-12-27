import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

// Compare the raw channels directly. A recursive collection matcher spends
// most of the test's time treating each byte as a possibly nested collection.
void expectSameRgba(Uint8List actual, Uint8List expected, String sample) {
  expect(actual.length, expected.length, reason: sample);
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) {
      fail(
        '$sample: pixel ${i ~/ 4}, channel ${'RGBA'[i % 4]}: '
        'expected ${expected[i]}, got ${actual[i]}',
      );
    }
  }
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'support/inherited_graze.dart';

void main() {
  test(
    'component permission does not cut a barely touching exterior neighbor',
    () {
      for (final reverse in [false, true]) {
        final f = inheritedGrazeFixture(reverse: reverse);
        final original = [f.target, f.neighbor];
        final snapshot = jsonEncode([for (final o in original) o.toJson()]);
        for (final source in [original, original.reversed.toList()]) {
          final result = eraseScribbleInk(source, f.path);
          expect(result.aborted, false);
          expect(result.objects, [same(f.neighbor)]);
          expect(result.affectedStrokes, 1);
        }
        expect(jsonEncode([for (final o in original) o.toJson()]), snapshot);
      }
    },
  );

  test('a locally supported endpoint permits clipping in either direction', () {
    for (final reverse in [false, true]) {
      final f = inheritedGrazeFixture(neighborStart: 49, reverse: reverse);
      final result = eraseScribbleInk([f.target, f.neighbor], f.path);
      expect(result.aborted, false);
      expect(result.objects, isNotEmpty);
      expect(result.objects, isNot(contains(same(f.target))));
      expect(result.objects, isNot(contains(same(f.neighbor))));
      expect(result.affectedStrokes, 2);
    }
  });
}

import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'support/bounded_return.dart';

void main() {
  test('bounded body loops complete without expanding to a nearby body', () {
    final fixture = boundedReturnFixture();
    final objects = [...fixture.targets, ...fixture.neighbors];
    final before = jsonEncode([for (final object in objects) object.toJson()]);
    for (final source in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(source, fixture.path);
      expect(result.aborted, false);
      expect(result.objects, fixture.neighbors);
      expect(result.affectedStrokes, fixture.targets.length);
    }
    expect(jsonEncode([for (final object in objects) object.toJson()]), before);
  });

  test('separate real page fragments leave the untraversed gap intact', () {
    final fixture = boundedReturnFixture();
    final body = fixture.targets[1];
    final result = erasePageScribbleInk(
      [body],
      const [
        [Offset(80, 85), Offset(130, 85), Offset(130, 95), Offset(80, 95)],
        [Offset(80, 145), Offset(130, 145), Offset(130, 160), Offset(80, 160)],
      ],
      const Size(400, 400),
    );
    expect(result.aborted, false);
    expect(result.changed, false);
    expect(result.objects, [same(body)]);
  });
}

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  void near(Rect a, Rect b) {
    expect((a.topLeft - b.topLeft).distance, lessThan(1e-10));
    expect((a.bottomRight - b.bottomRight).distance, lessThan(1e-10));
  }

  for (final kind in BrushKind.values) {
    test(
      '$kind selection follows the rendered outline and not worst-case pressure',
      () {
        final object = createInkStroke(
          [
            const InkPoint(40, 70, pressure: .1),
            const InkPoint(140, 70, pressure: .1, time: .1),
          ],
          BrushPreset(kind: kind, width: 18),
          id: 'line',
        );
        final actual = buildInkOutline(object)
            .getBounds()
            .shift(object.position);
        near(inkSelectionBounds(object), actual);
        expect(
          inkSelectionBounds(object).height,
          lessThan(objectBounds(object).height),
        );
        final moved = object.copyWith(
          position: object.position + const Offset(17, 29),
        );
        near(inkSelectionBounds(moved), actual.shift(const Offset(17, 29)));
        final changed = moved.copyWith(strokeWidth: 30);
        expect(inkSelectionBounds(changed).height, greaterThan(actual.height));
      },
    );
  }
  for (final kind in [BrushKind.fountain, BrushKind.ballpoint]) {
    test(
      '$kind exact bounds include every variable-width cap after smoothing',
      () {
        for (final smoothing in [0.0, .35, 1.0]) {
          for (final count in [1, 2, 13, 127]) {
            final points = [
              for (var i = 0; i < count; i++)
                InkPoint(
                  (i % 17 - 7) * 4.1967,
                  (i * 13 % 19 - 9) * 7.123,
                  pressure: (i % 7) / 6,
                  time: i * 8.0,
                ),
            ];
            final stroke = NoteObject(
              id: 'caps',
              type: ObjectType.ink,
              brush: kind,
              strokeWidth: 7.43,
              pressureEnabled: true,
              speedEnabled: true,
              smoothing: smoothing,
              points: [...points, points.last],
              position: const Offset(100, 20),
              rotation: .76,
              scaleX: -1.1,
              scaleY: .82,
            );
            final path = buildInkOutline(stroke).getBounds();
            final expected = boundsOfPoints([
              for (final p in [
                path.topLeft,
                path.topRight,
                path.bottomLeft,
                path.bottomRight,
              ])
                objectToPage(stroke, p),
            ]);
            expect(inkSelectionBounds(stroke), expected);
          }
        }
      },
    );
  }
  test('imported samples outside the nominal box and reflected objects stay enclosed', () {
    final object = NoteObject(
      id: 'outside',
      type: ObjectType.ink,
      width: 2,
      height: 2,
      position: const Offset(50, 80),
      points: const [InkPoint(-40, 0), InkPoint(60, 20)],
      scaleX: -2,
      scaleY: .7,
      rotation: .5,
    );
    final local = buildInkOutline(object).getBounds();
    final expected = boundsOfPoints([
      objectToPage(object, local.topLeft),
      objectToPage(object, local.topRight),
      objectToPage(object, local.bottomLeft),
      objectToPage(object, local.bottomRight),
    ]);
    expect(inkSelectionBounds(object), expected);
    expect(selectionBoundsOf([object]), expected);
    expect(selectionBoundsOf([]), isNull);
  });
}

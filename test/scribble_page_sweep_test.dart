import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject dot(String id, double x, double y) => createInkStroke(
  [InkPoint(x, y)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 2, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'same-edge overlapping passes own interior gaps but not the next line',
    () {
      final inner = dot('dot', 55, 47), neighbor = dot('next-line', 55, 85);
      const parts = [
        [Offset(0, 10), Offset(95, 25), Offset(0, 50)],
        [Offset(0, 48), Offset(95, 65), Offset(0, 75)],
      ];
      for (final part in parts) {
        expect(eraseScribbleInk([inner], part).changed, isFalse);
      }
      final result = erasePageScribbleInk(
        [inner, neighbor],
        parts,
        const Size(100, 100),
      );
      expect(result.objects, [neighbor]);
    },
  );
  test('separate passes cannot consume ink in the blank band between them', () {
    final inner = dot('unrelated', 35, 50);
    const parts = [
      [Offset(0, 10), Offset(80, 10), Offset(0, 20)],
      [Offset(0, 70), Offset(80, 85), Offset(0, 92)],
    ];
    expect(
      erasePageScribbleInk([inner], parts, const Size(100, 100)).changed,
      isFalse,
    );
  });
}

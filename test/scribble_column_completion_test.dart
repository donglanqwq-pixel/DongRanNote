import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _stroke(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 15)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sweep = [Offset(0, 0), Offset(16, 0), Offset(16, 58), Offset(0, 58)];
  final upper = _stroke('upper', const [Offset(.25, 5), Offset(15.75, 13)]);
  final lower = _stroke('lower', const [Offset(.25, 45), Offset(15.75, 53)]);
  final side = _stroke('side', const [Offset(25, 25), Offset(33, 34)]);
  NoteObject middle(double right) => _stroke('middle', [
    const Offset(2, 25),
    const Offset(13, 25),
    const Offset(4, 31),
    Offset(right, 33),
  ]);

  test('a narrow vertical pass completes short sideways tips', () {
    final entries = [upper, middle(21), lower, side];
    for (final order in [entries, entries.reversed.toList()]) {
      final result = eraseScribbleInk(order, sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, [same(side)]);
    }
  });

  test('a neighboring column cannot supply the missing lower anchor', () {
    final shifted = _stroke('shifted', const [
      Offset(13, 45),
      Offset(15.75, 53),
    ]);
    final result = eraseScribbleInk([upper, middle(21), shifted, side], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, contains(same(side)));
    expect(result.objects.any((o) => o.id == 'middle'), isTrue);
  });

  test(
    'two aligned anchors cannot complete a farther sideways continuation',
    () {
      final result = eraseScribbleInk([upper, middle(23), lower, side], sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, contains(same(side)));
      final retained = result.objects.singleWhere((o) => o.id == 'middle');
      expect(
        inkDisplaySamples(retained)
            .map((s) => objectToPage(retained, s.point.offset).dx),
        contains(closeTo(23, 1e-6)),
      );
    },
  );
}

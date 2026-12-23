import 'package:flutter_test/flutter_test.dart';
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
  final row = [
    for (final x in [20.0, 50.0, 85.0])
      _stroke('body-$x', [Offset(x, 53), Offset(x + 14, 32)]),
  ];
  final raised = _stroke('raised', const [
    Offset(64, 24),
    Offset(68, 21),
    Offset(70, 27),
  ]);
  final neighbor = _stroke('neighbor', const [
    Offset(122, 10),
    Offset(128, 16),
  ]);
  List<Offset> sweep(double right) => [
    const Offset(0, 31),
    Offset(right, 31),
    Offset(right, 55),
    const Offset(0, 55),
  ];

  test('a broad row sweep completes a compact upper-right member', () {
    final objects = [...row, raised, neighbor];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, sweep(150));
      expect(result.aborted, isFalse);
      expect(result.objects, [same(neighbor)]);
    }
  });

  test('an upper row body closer to the small member vetoes completion', () {
    final upper = _stroke('upper-row', const [Offset(56, 3), Offset(66, 21)]);
    final result = eraseScribbleInk([...row, raised, upper], sweep(150));
    expect(result.aborted, isFalse);
    expect(result.objects, [same(raised), same(upper)]);
  });

  test('a smaller line above still owns its own short mark', () {
    final upper = _stroke('smaller-upper-row', const [
      Offset(61, 5),
      Offset(66, 19),
    ]);
    final result = eraseScribbleInk([...row, raised, upper], sweep(150));
    expect(result.aborted, isFalse);
    expect(result.objects, [same(raised), same(upper)]);
  });

  test('a small sweep does not borrow the row-wide completion rule', () {
    final result = eraseScribbleInk([...row, raised], sweep(103));
    expect(result.aborted, isFalse);
    expect(result.objects, [same(raised)]);
  });
}

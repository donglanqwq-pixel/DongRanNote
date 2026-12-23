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
  List<Offset> hull(double top, double bottom) => [
    Offset(0, top),
    Offset(105, top),
    Offset(105, bottom),
    Offset(0, bottom),
  ];
  final left = _stroke('left', [
    const Offset(28, 0),
    for (var i = 0; i < 10; i++) Offset(15, i * 100 / 9),
    const Offset(28, 100),
  ]);
  final right = _stroke('right', [
    const Offset(78, 0),
    for (var i = 0; i < 10; i++) Offset(91, i * 100 / 9),
    const Offset(78, 100),
  ]);
  final neighbor = _stroke('neighbor', const [
    Offset(111, 40),
    Offset(119, 46),
  ]);
  List<NoteObject> row(double y) => [
    for (final x in [32.0, 49.0, 68.0])
      _stroke('row-$x-$y', [Offset(x, y), Offset(x + 4, y + 3)]),
  ];

  test('sweeping separate rows inside both delimiters completes the pair', () {
    final objects = [left, right, ...row(33), ...row(67), neighbor];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, hull(20, 80));
      expect(result.aborted, isFalse);
      expect(result.objects, [same(neighbor)]);
    }
  });

  test('a single-row band leaves the other ends of both delimiters', () {
    final objects = [left, right, ...row(50), neighbor];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, hull(20, 80));
      expect(result.aborted, isFalse);
      expect(result.objects, contains(same(neighbor)));
      expect(result.objects, hasLength(5));
      final out = result.objects
          .where((o) => o != neighbor)
          .expand(
            (o) =>
                inkDisplaySamples(o)
                    .map((p) => objectToPage(o, p.point.offset)),
          )
          .toList();
      for (final tip in [15.0, 91.0]) {
        expect(out.any((p) => (p.dx - tip).abs() < 15 && p.dy < 10), isTrue);
        expect(out.any((p) => (p.dx - tip).abs() < 15 && p.dy > 90), isTrue);
      }
      expect(out.any((p) => p.dy > 20.001 && p.dy < 79.999), isFalse);
    }
  });
}

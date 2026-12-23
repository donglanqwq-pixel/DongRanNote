import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _ink(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 15)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sweep = [
    Offset(20, 25),
    Offset(60, 25),
    Offset(60, 55),
    Offset(20, 55),
  ];
  final stem = _ink('stem', const [Offset(40, 28), Offset(40, 48)]);
  final dot = _ink('dot', const [Offset(39, 15), Offset(40, 16)]);
  final tail = _ink('tail', const [Offset(37, 12), Offset(47, 17)]);
  final unrelated = _ink('unrelated', const [Offset(59, 14), Offset(59, 16)]);
  final competitor = _ink('competitor', const [Offset(41, 2), Offset(41, 12)]);

  test('short detached dot belongs to the stem swept under it', () {
    for (final order in [
      [stem, dot, unrelated],
      [unrelated, dot, stem],
    ]) {
      final result = eraseScribbleInk(order, sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, [same(unrelated)]);
    }
  });

  test('closer surviving ink vetoes attachment of a detached dot', () {
    final result = eraseScribbleInk([stem, competitor, dot], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, [same(competitor), same(dot)]);
  });

  test('a detached long stroke cannot be completed as a dot', () {
    final result = eraseScribbleInk([stem, tail], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, [same(tail)]);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _stroke(String id, List<Offset> points) => createInkStroke(
  [
    for (final (index, point) in points.indexed)
      InkPoint(point.dx, point.dy, time: index * 15),
  ],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sweep = [
    Offset(8, 27),
    Offset(105, 27),
    Offset(105, 62),
    Offset(8, 62),
  ];
  final left = _stroke('left', const [Offset(22, 34), Offset(25, 35)]);
  final right = _stroke('right', const [Offset(37, 35), Offset(40, 34)]);
  final top = _stroke('top', const [Offset(29, 20), Offset(30, 21)]);
  final body = _stroke('body', const [Offset(49, 31), Offset(59, 55)]);
  final precedingBody = _stroke('preceding-body', const [
    Offset(11, 31),
    Offset(17, 55),
  ]);
  final neighbor = _stroke('neighbor', const [Offset(60, 9), Offset(61, 13)]);

  test('sweeping two marks completes an isolated three-mark symbol', () {
    final objects = [left, top, right, body, precedingBody, neighbor];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, [same(neighbor)]);
    }
  });

  test('an unrelated stroke in the gap prevents grouping', () {
    final interference = _stroke('interference', const [
      Offset(27, 19),
      Offset(36, 19),
    ]);
    final result = eraseScribbleInk([
      left,
      right,
      top,
      body,
      precedingBody,
      interference,
      neighbor,
    ], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, [same(top), same(interference), same(neighbor)]);
  });

  test('one owned mark cannot pull an unswept pair into the erase', () {
    const narrowSweep = [
      Offset(11, 27),
      Offset(30, 27),
      Offset(30, 61),
      Offset(11, 61),
    ];
    final result = eraseScribbleInk([
      left,
      right,
      top,
      body,
      neighbor,
    ], narrowSweep);
    expect(result.aborted, isFalse);
    expect(result.objects, [
      same(right),
      same(top),
      same(body),
      same(neighbor),
    ]);
  });
}

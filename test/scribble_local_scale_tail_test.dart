import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _stroke(String id, Offset a, Offset b) => createInkStroke(
  [InkPoint(a.dx, a.dy), InkPoint(b.dx, b.dy, time: 30)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hull = [Offset(0, 0), Offset(100, 0), Offset(100, 100), Offset(0, 100)];
  final anchor = _stroke('anchor', const Offset(30, 24), const Offset(30, 53));
  final near = _stroke('near', const Offset(70, 30), const Offset(105, 65));
  final long = _stroke('long', const Offset(70, 76), const Offset(135, 112));
  final neighbor = _stroke(
    'neighbor',
    const Offset(127, 24),
    const Offset(128, 53),
  );

  test('two short tips can finish without another deleted stroke', () {
    final body = createInkStroke(
      const [
        InkPoint(104, 28, time: 0),
        InkPoint(83, 38, time: 10),
        InkPoint(82, 55, time: 20),
        InkPoint(104, 64, time: 30),
      ],
      const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
      id: 'body',
    );
    final result = eraseScribbleInk([body, neighbor], hull);
    expect(result.aborted, isFalse);
    expect(result.objects, [same(neighbor)]);
  });

  test(
    'completes short tails on owned bodies, not the exterior of long strokes',
    () {
      final result = eraseScribbleInk([anchor, near, long, neighbor], hull);
      expect(result.aborted, isFalse);
      expect(result.objects, contains(same(neighbor)));
      expect(result.objects.any((o) => o.id == 'near'), isFalse);
      expect(result.objects.any((o) => o.id == 'anchor'), isFalse);
      expect(result.objects.length, 2);
    },
  );
}

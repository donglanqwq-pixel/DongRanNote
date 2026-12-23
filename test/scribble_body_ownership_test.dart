import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as candidate;

NoteObject line(String id, List<Offset> points, double width) =>
    createInkStroke(
      [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
      BrushPreset(
        kind: BrushKind.ballpoint,
        width: width,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
        smoothing: 0,
      ),
      id: id,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('budget denial discards row completion and next page recovers', () {
    final path = <Offset>[];
    for (var i = 0; i < 7; i++) {
      final y = 20 + i * 10.0;
      path.addAll(
        i.isEven
            ? [Offset(20, y), Offset(80, y)]
            : [Offset(80, y), Offset(20, y)],
      );
    }
    List<NoteObject> original() => [
      line('upper', const [
        Offset(50, 10),
        Offset(52, 10),
        Offset(50, 15),
        Offset(52, 15),
        Offset(52, 30),
      ], 4),
      line('anchor-a', const [Offset(28, 22), Offset(28, 42)], 4),
      line('anchor-b', const [Offset(76, 22), Offset(76, 42)], 4),
      line('anchor-c', const [Offset(24, 28), Offset(24, 48)], 4),
      line('anchor-d', const [Offset(78, 28), Offset(78, 48)], 4),
      line('upper-peer', const [Offset(35, 5), Offset(35, 15)], 4),
    ];
    for (final extra in [800, 1000, 0]) {
      final source = original();
      for (var i = 0; i < extra; i++) {
        source.add(
          line('far-$i', const [Offset(1000, 1000), Offset(1000, 1025)], 4),
        );
      }
      final result = candidate.eraseScribbleInk(source, path);
      expect(result.aborted, isFalse);
      expect(result.changed, isTrue);
      expect(result.objects.any((o) => o.id == 'anchor-a'), isFalse);
      expect(
        result.objects.any(
          (o) =>
              o.id == 'upper' &&
              inkDisplaySamples(o)
                  .any((s) => objectToPage(o, s.point.offset).dy < 20),
        ),
        isTrue,
      );
    }
  });
}

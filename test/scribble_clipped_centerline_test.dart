import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

List<Offset> display(NoteObject stroke) => [
  for (final sample in inkDisplaySamples(stroke))
    objectToPage(stroke, sample.point.offset),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a curved clipped remainder keeps the original display polyline', () {
    final stroke = createInkStroke(
      const [
        InkPoint(10, 50, time: 0),
        InkPoint(25, 61, time: 50),
        InkPoint(40, 43, time: 100),
        InkPoint(65, 69, time: 150),
        InkPoint(110, 55, time: 200),
      ],
      const BrushPreset(
        kind: BrushKind.ballpoint,
        width: 2,
        pressureEnabled: false,
        speedEnabled: false,
        smoothing: 1,
      ),
    );
    const right = 28.0;
    const hull = [
      Offset(0, 0),
      Offset(right, 0),
      Offset(right, 100),
      Offset(0, 100),
    ];
    final original = display(stroke);
    final i = original.indexWhere((p) => p.dx > right);
    expect(i, greaterThan(0));
    final cross = Offset.lerp(
      original[i - 1],
      original[i],
      (right - original[i - 1].dx) / (original[i].dx - original[i - 1].dx),
    )!;
    final result = eraseScribbleInk([stroke], hull);
    expect(result.aborted, isFalse);
    expect(result.changed, isTrue);
    final fragment = result.objects.single;
    expect(fragment.id, stroke.id);
    final expected = [cross, ...original.skip(i)];
    final actual = display(fragment);
    expect(actual.length, expected.length);
    for (var j = 0; j < expected.length; j++) {
      expect((actual[j] - expected[j]).distance, lessThan(1e-8));
    }
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as current;

NoteObject line(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
    smoothing: 0,
  ),
  id: id,
);
NoteObject capital() => line('capital', const [
  Offset(25, 10),
  Offset(40, 58),
  Offset(10, 58),
  Offset(25, 10),
]);
NoteObject numeral(String id, double x) => line(id, [
  Offset(x, 32),
  Offset(x + 18, 32),
  Offset(x, 54),
  Offset(x + 18, 54),
]);
NoteObject bracket() => line('bracket', const [
  Offset(85, 0),
  Offset(80, 0),
  Offset(80, 100),
  Offset(85, 100),
]);
const sweep = [Offset(5, 30), Offset(90, 30), Offset(90, 80), Offset(5, 80)];
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('two distinct removed anchor rows veto the extra glyph, all orders', () {
    final objects = [capital(), numeral('left', -15), numeral('right', 65)];
    const region = [
      Offset(-20, 30),
      Offset(90, 30),
      Offset(90, 80),
      Offset(-20, 80),
    ];
    for (final order in [
      objects,
      objects.reversed.toList(),
      [objects[1], objects[0], objects[2]],
    ]) {
      final now = current.eraseScribbleInk(order, region);
      expect(now.objects.any((o) => o.id == 'capital'), isTrue);
      expect(
        now.objects.any((o) => o.id == 'left' || o.id == 'right'),
        isFalse,
      );
    }
  });
  test(
    'the added capital cannot anchor punctuation outside the numeral row',
    () {
      final mark = line('mark', const [Offset(42, 15), Offset(45, 15)]);
      final objects = [capital(), numeral('numeral', 47), bracket(), mark];
      for (final order in [objects, objects.reversed.toList()]) {
        final now = current.eraseScribbleInk(order, sweep);
        expect(now.objects.any((o) => identical(o, mark)), isTrue);
        expect(now.objects.any((o) => o.id == 'capital'), isFalse);
      }
    },
  );
  test(
    'glyph budget exhaustion discards only extra completion in either order',
    () {
      final oldTarget = line('old-target', const [
        Offset(1000, 15),
        Offset(1015, 15),
        Offset(1015, 50),
        Offset(1000, 50),
      ]);
      final oldAnchor = line('old-anchor', const [
        Offset(1020, 35),
        Offset(1035, 35),
        Offset(1035, 70),
        Offset(1020, 70),
      ]);
      final objects = [
        capital(),
        numeral('numeral', 47),
        bracket(),
        oldTarget,
        oldAnchor,
        for (var i = 0; i < 130; i++)
          line('extra-$i', [
            Offset(2000 + i * 80, 35),
            Offset(2010 + i * 80, 35),
            Offset(2010 + i * 80, 50),
            Offset(2000 + i * 80, 50),
          ]),
      ];
      const region = [
        Offset(5, 30),
        Offset(13000, 30),
        Offset(13000, 80),
        Offset(5, 80),
      ];
      final control = current.eraseScribbleInk(
        objects.take(5).toList(),
        region,
      );
      expect(control.objects.any((o) => o.id == 'capital'), isFalse);
      for (final order in [objects, objects.reversed.toList()]) {
        final now = current.eraseScribbleInk(order, region);
        expect(now.aborted, isFalse);
        expect(now.objects.any((o) => o.id == 'capital'), isTrue);
        expect(now.objects.any((o) => o.id == 'old-target'), isFalse);
      }
    },
  );
}

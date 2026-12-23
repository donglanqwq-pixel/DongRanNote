import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart' as candidate;

NoteObject line(String id, List<Offset> xy) => createInkStroke(
  [for (final (i, p) in xy.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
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
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('upper-row glyph must keep its body when only its descender enters a lower-row erase', () {
    const polygon = [
      Offset(20, 20),
      Offset(140, 20),
      Offset(140, 80),
      Offset(20, 80),
    ];
    final anchor = line('lower-anchor', const [
      Offset(30, 25),
      Offset(45, 25),
      Offset(45, 60),
      Offset(30, 60),
    ]);
    final upper = line('upper-body-with-descender', const [
      Offset(55, -5),
      Offset(64, -5),
      Offset(55, 5),
      Offset(64, 5),
      Offset(64, 40),
    ]);
    final upperPeer = line('upper-peer', const [
      Offset(30, -5),
      Offset(39, -5),
      Offset(39, 5),
      Offset(30, 5),
    ]);
    final chain1 = line('staggered-1', const [
      Offset(85, 50),
      Offset(100, 50),
      Offset(100, 85),
      Offset(85, 85),
    ]);
    final chain2 = line('staggered-2', const [
      Offset(115, 75),
      Offset(130, 75),
      Offset(130, 110),
      Offset(115, 110),
    ]);
    for (final objects in [
      [anchor, upper, upperPeer, chain1, chain2],
      [chain2, chain1, upperPeer, upper, anchor],
    ]) {
      final after = candidate.eraseScribbleInk(objects, polygon);
      expect(
        after.objects.any((o) => identical(o, upper)),
        isTrue,
        reason: 'the upper body lies outside the erase region and must remain',
      );
    }
  });
  test('new fallback cannot revoke an existing ordinary-row completion', () {
    const polygon = [
      Offset(0, 20),
      Offset(2000, 100),
      Offset(2000, 200),
      Offset(0, 120),
    ];
    final crowded = [
      for (var i = 0; i < 190; i++)
        line('slanted-$i', [
          Offset(i * 10.0, 20 + i * .4 + (i < 80 ? 1 : -13)),
          Offset(i * 10.0, 20 + i * .4 + (i < 80 ? 21 : 7)),
        ]),
    ];
    final anchor = line('ordinary-anchor', const [
      Offset(1930, 160),
      Offset(1930, 195),
    ]);
    final target = line('ordinary-target', const [
      Offset(1950, 185),
      Offset(1950, 220),
    ]);
    for (final objects in [
      [anchor, target, ...crowded],
      [...crowded, target, anchor],
    ]) {
      final after = candidate.eraseScribbleInk(objects, polygon);
      final a = after.objects.where((o) => o.id == 'ordinary-target').toList();
      expect(
        a,
        isEmpty,
        reason: 'optional search must not revoke an existing completion',
      );
    }
  });
  test(
    'center-inside descender must not authorize deletion of its upper-row body',
    () {
      const polygon = [
        Offset(-100, 20),
        Offset(140, 20),
        Offset(140, 80),
        Offset(-100, 80),
      ];
      final anchor = line('lower-anchor', const [
        Offset(30, 25),
        Offset(45, 25),
        Offset(45, 60),
        Offset(30, 60),
      ]);
      final upper = line('upper-body-with-descender', const [
        Offset(55, -5),
        Offset(64, -5),
        Offset(55, 5),
        Offset(64, 5),
        Offset(64, 60),
      ]);
      final upperPeer = line('upper-peer', const [
        Offset(30, -5),
        Offset(39, -5),
        Offset(39, 5),
        Offset(30, 5),
      ]);
      final chain1 = line('staggered-1', const [
        Offset(-25, 50),
        Offset(-10, 50),
        Offset(-10, 85),
        Offset(-25, 85),
      ]);
      final chain2 = line('staggered-2', const [
        Offset(-70, 75),
        Offset(-55, 75),
        Offset(-55, 110),
        Offset(-70, 110),
      ]);
      final outcomes = <bool>[];
      for (final objects in [
        [anchor, upper, upperPeer, chain1, chain2],
        [chain2, chain1, upperPeer, upper, anchor],
      ]) {
        final after = candidate.eraseScribbleInk(objects, polygon);
        bool bodyRemains(List<NoteObject> os) => os.any(
          (o) =>
              o.id == upper.id && o.points.any((p) => p.y + o.position.dy < 0),
        );
        outcomes.add(bodyRemains(after.objects));
      }
      expect(
        outcomes,
        everyElement(isTrue),
        reason: 'an entering descender must not consume the body of the upper-row glyph',
      );
    },
  );
  test('mostly exterior side stroke is not owned by an interior neighbor', () {
    const hull = [
      Offset(20, 20),
      Offset(80, 20),
      Offset(80, 80),
      Offset(20, 80),
    ];
    final target = line('side-neighbor', const [
      Offset(18.9, 40),
      Offset(20.9, 50),
    ]);
    final anchor = line('anchor', const [Offset(26, 42), Offset(26, 47)]);
    final peers = [
      for (final y in [10.0, 27.0, 45.0, 63.0])
        line('row-$y', [Offset(30, y), Offset(100, y), Offset(100, y + 22)]),
    ];
    for (final objects in [
      [target, anchor, ...peers],
      [...peers.reversed, anchor, target],
    ]) {
      final after = candidate.eraseScribbleInk(objects, hull);
      expect(
        after.objects.any((o) => identical(o, target)),
        isTrue,
        reason: 'most of the side stroke lies outside the gesture reach',
      );
    }
  });
  test('compact upper body cannot borrow staggered lower-row anchors', () {
    const hull = [
      Offset(20, 20),
      Offset(80, 20),
      Offset(80, 80),
      Offset(20, 80),
    ];
    final upper = line('upper-body', const [
      Offset(50, 10),
      Offset(52, 10),
      Offset(50, 15),
      Offset(52, 15),
      Offset(52, 30),
    ]);
    final anchor = line('small-anchor', const [
      Offset(57, 20.5),
      Offset(57, 30.5),
    ]);
    final peers = [
      line('upper-peer', const [Offset(30, -20), Offset(30, 20)]),
      line('mid', const [Offset(35, 0), Offset(35, 40)]),
      line('lower-anchor', const [Offset(40, 20), Offset(40, 60)]),
      line('lower', const [Offset(45, 45), Offset(45, 85)]),
    ];
    for (final objects in [
      [upper, anchor, ...peers],
      [...peers.reversed, anchor, upper],
    ]) {
      final after = candidate.eraseScribbleInk(objects, hull);
      expect(
        after.objects.any((o) => identical(o, upper)),
        isTrue,
        reason: 'an entering connector must not consume the upper-row body',
      );
    }
  });
  test('upper straight stem is not a disposable terminal connector', () {
    const polygon = [
      Offset(20, 20), Offset(80, 20), Offset(80, 80), Offset(20, 80),
    ];
    final upper = line('upper-stem', const [
      Offset(50, 0), Offset(50, 30), Offset(60, 30),
    ]);
    final anchor = line('anchor', const [Offset(65, 25), Offset(65, 40)]);
    final peer = line('upper-peer', const [Offset(35, 0), Offset(35, 15)]);
    for (final objects in [[upper, anchor, peer], [peer, anchor, upper]]) {
      final after = candidate.eraseScribbleInk(objects, polygon);
      expect(
        after.objects.any((o) => o.id == upper.id &&
            o.points.any((p) => p.y + o.position.dy < 10)),
        isTrue,
        reason: 'a straight upper body remains even when its only bend is below',
      );
      expect(after.objects.any((o) => o.id == peer.id), isTrue);
      expect(after.objects.any((o) => o.id == anchor.id), isFalse);
    }
  });
}

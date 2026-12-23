import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import '../datasets/processed/external-continuation-20261120/row-band-prebaseline-v1/scribble_eraser.dart' as baseline;

import '../datasets/processed/external-continuation-20261120/row-band-shared-strip-v4/candidate_eraser.dart'
    as candidate;

({List<NoteObject> targets, NoteObject protected, List<Offset> trace})
fixture() {
  NoteObject stroke(String id, List<Offset> points) => createInkStroke(
    [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 16)],
    const BrushPreset(
      kind: BrushKind.ballpoint,
      width: 2,
      smoothing: 0,
      pressureEnabled: false,
      speedEnabled: false,
      tiltEnabled: false,
    ),
    id: id,
  );
  return (
    targets: [
      stroke('tall-body', const [
        Offset(50, 60),
        Offset(52, 90),
        Offset(80, 100),
      ]),
      for (var i = 0; i < 5; i++)
        stroke('body-$i', [
          Offset(111 + i * 16, 82),
          Offset(119 + i * 16, 102),
          Offset(124 + i * 16, 84),
        ]),
      stroke('near-trace-mark', const [
        Offset(92, 76),
        Offset(96, 77),
        Offset(92, 79.2),
      ]),
    ],
    protected: stroke('unrelated-dot', const [
      Offset(145, 65),
      Offset(146, 66),
    ]),
    trace: const [
      Offset(20, 80),
      Offset(280, 80),
      Offset(20, 86),
      Offset(280, 92),
      Offset(20, 98),
      Offset(280, 104),
      Offset(20, 110),
      Offset(280, 110),
      Offset(20, 106),
    ],
  );
}

void main() {
  test('isolated mark does not inherit the union of two swept row heights', () {
    final f = fixture();
    final original = [...f.targets, f.protected];
    final old = baseline.eraseScribbleInk(original, f.trace);
    expect(
      old.objects,
      isNot(contains(same(f.protected))),
      reason: 'The procedural scene must reproduce the old row-band expansion',
    );
    for (final source in [original, original.reversed.toList()]) {
      final next = candidate.eraseScribbleInk(source, f.trace);
      expect(next.aborted, false);
      expect(next.objects, [same(f.protected)]);
      expect(next.affectedStrokes, f.targets.length);
    }
  });
}

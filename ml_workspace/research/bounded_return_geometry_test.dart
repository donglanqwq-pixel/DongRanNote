import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import '../datasets/processed/external-continuation-20261120/bounded-return-prebaseline-v1/scribble_eraser.dart'
    as baseline;

import '../datasets/processed/external-continuation-20261120/bounded-return-candidate-v3/candidate_eraser.dart'
    as candidate;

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
const hull = [Offset(0, 20), Offset(50, 20), Offset(50, 80), Offset(0, 80)];
NoteObject returning(String id, double y) => stroke(id, [
  Offset(25, y),
  Offset(55, y),
  Offset(55, y + 20),
  Offset(25, y + 20),
]);
NoteObject prior() =>
    stroke('prior', const [Offset(5, 25), Offset(15, 55), Offset(25, 25)]);
List<String> geometry(List<NoteObject> objects) => [
  for (final object in objects) jsonEncode(object.toJson()..remove('id')),
];
List<NoteObject> piecesFor(
  List<NoteObject> result,
  List<NoteObject> original,
  String id,
) {
  final known = {for (final object in original) object.id};
  String? owner;
  return [
    for (final object in result)
      if ((known.contains(object.id) ? owner = object.id : owner) == id) object,
  ];
}

void main() {
  test(
    'bounded return, mixed open tail and boundary touch remain distinct',
    () {
      final mixed = stroke('mixed', const [
        Offset(25, 30),
        Offset(55, 30),
        Offset(55, 50),
        Offset(25, 50),
        Offset(55, 55),
      ]);
      final stats = candidate.researchReturnTopology(mixed, hull);
      expect(stats['bounded'], greaterThan(0));
      expect(stats['open'], greaterThan(0));
      expect(stats['owned_endpoint'], true);
      final result = candidate.researchReturnBatch(
        [mixed, prior(), returning('other', 55)],
        hull,
        {'mixed'},
      );
      expect(result.exhausted, false);
      expect(result.removed, {'mixed'});
      final touching = stroke('touch', const [
        Offset(25, 30),
        Offset(50, 30),
        Offset(25, 50),
      ]);
      expect(candidate.researchReturnTopology(touching, hull)['bounded'], 0);
    },
  );

  test('two open endpoints cannot acquire coverage by discounting a loop', () {
    final open = stroke('open', const [
      Offset(55, 25),
      Offset(25, 25),
      Offset(25, 45),
      Offset(55, 45),
      Offset(55, 65),
      Offset(25, 65),
      Offset(55, 75),
    ]);
    final stats = candidate.researchReturnTopology(open, hull);
    expect(stats['owned_endpoint'], false);
    expect(stats['covered'] / stats['length'], lessThan(.8));
    expect(
      stats['covered'] / (stats['length'] - stats['bounded']),
      greaterThan(.8),
    );
    final result = candidate.researchReturnBatch(
      [open, prior()],
      hull,
      {'open'},
    );
    expect(result.removed, isEmpty);
    expect(result.exhausted, false);
  });

  test(
    'budget failing after a first draft retains the entire previous result',
    () {
      final a = returning('a', 25), b = returning('b', 55), kept = prior();
      final objects = [kept, a, b];
      final original = jsonEncode([
        for (final object in objects) object.toJson(),
      ]);
      final complete = candidate.researchReturnBatch(
        objects,
        hull,
        {'a', 'b'},
        priorRemoved: {'prior'},
      );
      expect(complete.exhausted, false);
      expect(complete.removed, {'prior', 'a', 'b'});
      final exact = candidate.researchReturnBatch(
        objects,
        hull,
        {'a', 'b'},
        priorRemoved: {'prior'},
        maxWork: complete.work,
      );
      expect(exact.removed, complete.removed);
      expect(exact.exhausted, false);
      final short = candidate.researchReturnBatch(
        objects,
        hull,
        {'a', 'b'},
        priorRemoved: {'prior'},
        maxWork: complete.work - 1,
      );
      expect(short.exhausted, true);
      expect(short.removed, {'prior'});
      final lastBandWork = (inkDisplaySamples(b).length + 1) * hull.length;
      expect(short.work, complete.work - lastBandWork);
      final recovered = candidate.researchReturnBatch(
        objects,
        hull,
        {'a', 'b'},
        priorRemoved: {'prior'},
        maxWork: complete.work,
      );
      expect(recovered.removed, complete.removed);
      expect(recovered.exhausted, false);
      expect(
        jsonEncode([for (final object in objects) object.toJson()]),
        original,
      );
    },
  );

  test('a reserved member retains the original delimiter contract', () {
    final result = candidate.researchReturnBatch(
      [returning('a', 25), returning('b', 55)],
      hull,
      {'a', 'b'},
      reserved: {'a'},
    );
    expect(result.exhausted, false);
    expect(result.removed, {'b'});
  });

  test(
    'overlapping real page fragments share the original owned hull only',
    () {
      final a = returning('a', 25),
          b = returning('b', 55),
          word = stroke('word', const [Offset(-10, 50), Offset(80, 50)]);
      final objects = [a, b, word];
      const paths = [
        [Offset(0, 20), Offset(50, 20), Offset(50, 50), Offset(0, 50)],
        [Offset(0, 40), Offset(50, 40), Offset(50, 80), Offset(0, 80)],
      ];
      final old = baseline.erasePageScribbleInk(
        objects,
        paths,
        const Size(200, 100),
      );
      final result = candidate.erasePageScribbleInk(
        objects,
        paths,
        const Size(200, 100),
      );
      expect(result.aborted, false);
      expect(result.objects.any((o) => o.id == 'a' || o.id == 'b'), false);
      expect(
        geometry(piecesFor(result.objects, objects, 'word')),
        geometry(piecesFor(old.objects, objects, 'word')),
      );
      expect(piecesFor(result.objects, objects, 'word'), hasLength(2));
    },
  );

  test(
    'separated page fragments never turn their unswept gap into a region',
    () {
      final body = returning('gap', 40);
      const paths = [
        [Offset(0, 10), Offset(50, 10), Offset(50, 25), Offset(0, 25)],
        [Offset(0, 65), Offset(50, 65), Offset(50, 80), Offset(0, 80)],
      ];
      final result = candidate.erasePageScribbleInk(
        [body],
        paths,
        const Size(200, 100),
      );
      expect(result.aborted, false);
      expect(result.changed, false);
      expect(result.objects, [same(body)]);
    },
  );
}

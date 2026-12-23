import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

import 'package:lightweight_notes/core/scribble_range/range_recall.dart';

NoteObject ink(String id, Offset a, Offset b) => createInkStroke(
  [InkPoint(a.dx, a.dy), InkPoint(b.dx, b.dy, time: 20)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hull = [Offset(0, 0), Offset(40, 0), Offset(40, 40), Offset(0, 40)];
  Set<String> proposals({
    bool competitor = false,
    bool covered = true,
    bool reverse = false,
    double endpoint = 41,
    int? limit,
  }) {
    final objects = [
      ink('owned', const Offset(10, 2), const Offset(10, 20)),
      ink('tail', const Offset(10, 20), Offset(20, endpoint)),
      if (competitor) ink('kept', const Offset(20, 36), const Offset(18, 36)),
    ];
    final context = prepareMemberContext(
      reverse ? objects.reversed.toList() : objects,
    )!;
    final ids = context.geometry.keys.toList();
    final partition = ContentPartition(
      blocks: [
        ContentBlock(
          members: ids,
          bodies: ids,
          bounds: Rect.zero,
          kind: 'body',
        ),
      ],
      roles: {for (final id in ids) id: 'body'},
      localScales: {for (final id in ids) id: 20},
      bodyCenters: {},
      testedEdges: 0,
      heightRejections: 0,
    );
    return recallOwnedMembers(
      context,
      partition,
      {'owned'},
      reverse ? hull.reversed.toList() : hull,
      limit == null ? GeometryWorkBudget() : GeometryWorkBudget(limit: limit),
      mostlyCovered: covered ? {'tail'} : {},
    );
  }

  test(
    'close real join can complete a short exposed tail, independent of order',
    () {
      expect(proposals(), {'tail'});
      expect(proposals(reverse: true), {'tail'});
    },
  );

  test(
    'minority coverage, competing owner and excessive extent block recall',
    () {
      expect(proposals(covered: false), isEmpty);
      expect(proposals(competitor: true), isEmpty);
      expect(proposals(endpoint: 60), isEmpty);
    },
  );

  test('exhausting only the supplemental work does not publish proposals', () {
    expect(proposals(limit: 4), isEmpty);
    expect(proposals(), {'tail'});
  });
}

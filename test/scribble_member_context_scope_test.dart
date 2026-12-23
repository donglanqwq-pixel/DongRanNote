import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';

NoteObject stroke(String id, double x) => createInkStroke(
  [InkPoint(x, 0), InkPoint(x + 10, 10, time: 10)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 1,
    smoothing: 0,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
  ),
  id: id,
);

NoteObject farHeavy() => NoteObject(
  id: 'far-heavy',
  type: ObjectType.ink,
  position: const Offset(10000, 10000),
  width: 1,
  height: 1,
  points: List.filled(memberMaxRawPoints + 1, const InkPoint(0, 0)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const region = Rect.fromLTRB(-1, -1, 11, 11);

  test('an explicit region stays local even below the complete-page cap', () {
    final source = [stroke('local', 0), stroke('other', 300)];
    final complete = prepareMemberContext(source)!;
    expect(complete.geometry.keys, containsAll(['local', 'other']));
    final local = prepareMemberContext(source, region: region)!;
    expect(local.geometry.keys, ['local']);
    expect(prepareMemberContext(source, region: region), same(local));
  });

  test('unrelated page samples cannot disable local geometry', () {
    final local = stroke('local', 0), far = farHeavy();
    final source = [local, far];
    expect(prepareMemberContext(source), isNull);
    final context = prepareMemberContext(source, region: region)!;
    expect(context.source, [same(local)]);
    expect(context.geometry.keys, ['local']);
    expect(far.points.length, memberMaxRawPoints + 1);
  });

  test('two scale-support hops remain outside the gesture footprint', () {
    final source = [
      for (var i = 0; i < 4; i++) stroke('s$i', i * 22),
      farHeavy(),
    ];
    final context = prepareMemberContext(source, region: region)!;
    expect(context.geometry.keys, ['s0', 's1', 's2']);
    final reversed = prepareMemberContext(
      source.reversed.toList(),
      region: region,
    )!;
    expect(reversed.geometry.keys.toSet(), context.geometry.keys.toSet());
  });

  test('neighborhood proof keeps the original squared-gap underflow', () {
    final source = [
      for (final entry in [('a', 0.0), ('b', 0.0), ('c', 1e-170)])
        NoteObject(
          id: entry.$1,
          type: ObjectType.ink,
          position: Offset(entry.$2, 0),
          width: 1e-180,
          height: 1e-180,
          strokeWidth: 0,
          brush: BrushKind.ballpoint,
          points: const [InkPoint(0, 0)],
        ),
    ];
    // The original pair predicate squares a 1e-170 gap to zero. A purely
    // axis-based proof would incorrectly discard c before that predicate.
    final context = prepareMemberContext(
      source,
      region: const Rect.fromLTWH(0, 0, 1e-180, 1e-180),
    )!;
    expect(context.geometry.keys, ['a', 'b', 'c']);
  });

  test('metadata reuse follows the query and invalidates replaced objects', () {
    final source = [stroke('local', 0), stroke('other', 300)];
    expect(prepareMemberContext(source, region: region)!.geometry.keys, [
      'local',
    ]);
    const otherRegion = Rect.fromLTRB(299, -1, 311, 11);
    expect(prepareMemberContext(source, region: otherRegion)!.geometry.keys, [
      'other',
    ]);
    final moved = [source.first, stroke('other', 22)];
    expect(prepareMemberContext(moved, region: region)!.geometry.keys, [
      'local',
      'other',
    ]);
    expect(prepareMemberContext(source, region: region)!.geometry.keys, [
      'local',
    ]);
  });

  test('warm metadata does not bypass the logical neighborhood budget', () {
    final source = [for (var i = 0; i < 1001; i++) stroke('s$i', i * 22)];
    const all = Rect.fromLTRB(-1, -1, 23000, 11);
    expect(prepareMemberContext(source, region: all), isNull);
    expect(prepareMemberContext(source, region: all), isNull);
    expect(prepareMemberContext(source, region: region), isNotNull);
  });

  test(
    'second-hop work is charged even with no remaining nearby candidates',
    () {
      final source = [
        stroke('seed', 0),
        for (var i = 0; i < 999; i++) stroke('near$i', 22),
      ];
      // 1000 first-hop pairs + 999000 second-hop pairs exactly fit the cap.
      final context = prepareMemberContext(source, region: region)!;
      expect(context.source, source);
      final excess = [...source, stroke('far', 300)];
      // The far object is not in the resulting neighborhood, but its logical
      // source/frontier comparisons still put the second hop over the cap.
      expect(prepareMemberContext(excess, region: region), isNull);
      expect(prepareMemberContext(excess, region: region), isNull);
      expect(
        prepareMemberContext(
          excess,
          region: const Rect.fromLTRB(299, -1, 311, 11),
        )!.source,
        [same(excess.last)],
      );
    },
  );

  test(
    'required outside members stay present and real local excess fails closed',
    () {
      final far = farHeavy();
      final source = [stroke('local', 0), stroke('required', 300), far];
      final context = prepareMemberContext(
        source,
        region: region,
        requiredIds: {'required'},
      )!;
      expect(context.geometry.keys, containsAll(['local', 'required']));
      expect(
        prepareMemberContext(source, region: region, requiredIds: {far.id}),
        isNull,
      );
      expect(
        prepareMemberContext(source, region: region, requiredIds: {'missing'}),
        isNull,
      );
    },
  );

  test(
    'an actually over-budget indexed batch publishes no partial features',
    () {
      final source = [
        NoteObject(
          id: 'point',
          type: ObjectType.ink,
          width: 1,
          height: 1,
          smoothing: 0,
          points: const [InkPoint(0, 0)],
        ),
        NoteObject(
          id: 'line',
          type: ObjectType.ink,
          width: 9,
          height: 1,
          smoothing: 0,
          points: [for (var i = 0; i < 10; i++) InkPoint(i * 1.0, 0)],
        ),
      ];
      final context = prepareMemberContext(source)!;
      final fragments = [
        List<Offset>.filled(memberMaxGestureSegments + 1, Offset.zero),
      ];
      expect(context.features({'point', 'line'}, fragments), isNull);
      expect(context.features({'point', 'line'}, fragments), isNull);
      expect(
        context
            .features(
              {'point', 'line'},
              const [
                [Offset(-1, 0), Offset(10, 0)],
              ],
            )!
            .keys,
        containsAll(['point', 'line']),
      );
    },
  );
}

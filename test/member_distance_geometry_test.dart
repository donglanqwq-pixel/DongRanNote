import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

void main() {
  test('crossing proves zero while charging the original bounded work', () {
    final member = [for (var i = 0; i <= 100; i++) Offset(i.toDouble(), 0)];
    const gesture = [Offset(99.5, -10), Offset(99.5, 10)];
    final cost = 4 * member.length * gesture.length;
    final budget = GeometryWorkBudget(limit: cost);
    expect(memberCenterlineGap(member, gesture, budget), 0);
    expect(budget.used, cost);
    expect(
      () => memberCenterlineGap(
        member,
        gesture,
        GeometryWorkBudget(limit: cost - 1),
      ),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
  });

  test('disjoint segments keep their endpoint minimum', () {
    expect(
      memberCenterlineGap(
        const [Offset.zero, Offset(2, 0)],
        const [Offset(3, 4), Offset(3, 6)],
        GeometryWorkBudget(),
      ),
      closeTo(math.sqrt(17), 1e-12),
    );
  });

  test('separate paths never acquire a joining contact', () {
    final actual = memberDistanceFeatures(
      const [Offset(5, -1), Offset(5, 1)],
      const [
        [Offset(0, -2), Offset(0, 2)],
        [Offset(10, -2), Offset(10, 2)],
      ],
      1,
    );
    expect(actual, [1, 5, 5, 5, 5, 5]);
  });

  test('points, zero-length segments and collinear overlap retain contact', () {
    for (final member in [
      const [Offset(1, 0)],
      const [Offset(1, 0), Offset(1, 0)],
      const [Offset(1, 0), Offset(3, 0)],
    ]) {
      expect(
        memberCenterlineGap(member, const [
          Offset.zero,
          Offset(2, 0),
        ], GeometryWorkBudget()),
        0,
      );
    }
  });

  test('invalid local scale retains the original missing-feature contract', () {
    final features = memberDistanceFeatures(const [], const [], 0);
    expect(features.first, 0);
    expect(features.skip(1).every((x) => x.isNaN), true);
  });

  test(
    'indexed long paths retain the exact parallel distance distribution',
    () {
      final gesture = [for (var i = 0; i <= 128; i++) Offset(i * 1.0, 0)];
      const member = [Offset(40, 5), Offset(50, 5)];
      final budget = GeometryWorkBudget(limit: 300000);
      expect(memberDistanceFeatures(member, [gesture], 1, budget: budget), [
        1,
        5,
        5,
        5,
        5,
        5,
      ]);
      expect(budget.used, greaterThan(0));
      expect(budget.used, lessThanOrEqualTo(budget.limit));
      expect(
        () => memberDistanceFeatures(
          member,
          [gesture],
          1,
          budget: GeometryWorkBudget(limit: 1),
        ),
        throwsA(isA<GeometryWorkBudgetExceeded>()),
      );
    },
  );

  test('indexed disjoint fragments keep the gap without a joining segment', () {
    final gestures = [
      [for (var i = 0; i <= 80; i++) Offset(0, i * 1.0)],
      [for (var i = 80; i >= 0; i--) Offset(10, i * 1.0)],
    ];
    expect(
      memberDistanceFeatures(const [Offset(5, 30), Offset(5, 50)], gestures, 1),
      [1, 5, 5, 5, 5, 5],
    );
  });

  test('a batch reuses the gesture index without sharing distance results', () {
    final gestures = [
      [for (var i = 0; i <= 128; i++) Offset(i * 1.0, 0)],
    ];
    final members = {
      'touch': const [Offset.zero],
      'near': const [Offset(40, 5), Offset(50, 5)],
      'far': const [Offset(60, 14), Offset(80, 14)],
    };
    final scales = {'touch': 1.0, 'near': 1.0, 'far': 2.0};
    final independent = GeometryWorkBudget(limit: 300000);
    final expected = {
      for (final entry in members.entries)
        entry.key: memberDistanceFeatures(
          entry.value,
          gestures,
          scales[entry.key]!,
          budget: independent,
        ),
    };
    final shared = GeometryWorkBudget(limit: 300000);
    final actual = memberDistanceFeatureBatch(
      members,
      gestures,
      scales,
      budget: shared,
    );
    expect(actual, expected);
    expect(actual['touch'], [1, 0, 0, 0, 0, 0]);
    expect(actual['near'], [1, 5, 5, 5, 5, 5]);
    expect(actual['far'], [1, 7, 7, 7, 7, 7]);
    expect(shared.used, lessThan(independent.used));
  });

  test('a shared batch stays atomic on late exhaustion and can be retried', () {
    final gestures = [
      [for (var i = 0; i < 64; i++) Offset(i * 1.0, 0)],
    ];
    final members = {
      'first': const [Offset.zero],
      'second': const [Offset(20, 5), Offset(40, 5)],
    };
    final scales = {'first': 1.0, 'second': 1.0};
    final first = GeometryWorkBudget(limit: 300000);
    memberDistanceFeatureBatch(
      {'first': members['first']!},
      gestures,
      scales,
      budget: first,
    );
    Map<String, List<double>>? partial;
    expect(
      () => partial = memberDistanceFeatureBatch(
        members,
        gestures,
        scales,
        budget: GeometryWorkBudget(limit: first.used + 20),
      ),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    expect(partial, isNull);
    final recovered = memberDistanceFeatureBatch(members, gestures, scales);
    expect(recovered['second'], [1, 5, 5, 5, 5, 5]);
    expect(memberDistanceFeatureBatch({}, [], {}), isEmpty);
    final missing = memberDistanceFeatureBatch(
      {'missing': const []},
      [],
      {'missing': 0},
    );
    expect(missing['missing']!.first, 0);
    expect(missing['missing']!.skip(1).every((x) => x.isNaN), true);
  });
}

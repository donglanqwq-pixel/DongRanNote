import 'package:flutter_test/flutter_test.dart';

import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

Map<String, List<Offset>> _fixture() => {
  'left': [Offset.zero, const Offset(0, 20)],
  'right': [const Offset(9, 0), const Offset(9, 20)],
  'dot': [const Offset(4, 5)],
};
void main() {
  test(
    'budget accepts its exact limit and rejects one extra without accumulating',
    () {
      final budget = GeometryWorkBudget(limit: 7);
      budget.take(3);
      budget.take(4);
      expect(budget.used, 7);
      expect(() => budget.take(1), throwsA(isA<GeometryWorkBudgetExceeded>()));
      expect(budget.used, 7);
      expect(() => budget.take(-1), throwsArgumentError);
      expect(budget.used, 7);
      budget.take(0);
    },
  );
  test('partition exact work boundary and failure leave next call complete', () {
    final strokes = _fixture();
    final measured = GeometryWorkBudget(limit: 1000000);
    final expected = partitionContent(strokes, budget: measured);
    expect(measured.used, greaterThan(0));
    final exact = GeometryWorkBudget(limit: measured.used);
    final actual = partitionContent(strokes, budget: exact);
    expect(exact.used, exact.limit);
    expect(actual.roles, expected.roles);
    expect(
      actual.blocks.map((b) => b.members),
      expected.blocks.map((b) => b.members),
    );
    final short = GeometryWorkBudget(limit: measured.used - 1);
    expect(
      () => partitionContent(strokes, budget: short),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    expect(short.used, lessThanOrEqualTo(short.limit));
    final next = partitionContent(strokes);
    expect(next.roles, expected.roles);
    expect(
      next.blocks.map((b) => b.members),
      expected.blocks.map((b) => b.members),
    );
    expect(next.bodyCenters, expected.bodyCenters);
    print(
      'BUDGET_BOUNDARY partitionUsed=${measured.used} rejectedUsed=${short.used}',
    );
  });
  test('standalone scale and body center obey a shared optional budget', () {
    final strokes = _fixture();
    final measured = GeometryWorkBudget();
    final scales = intrinsicLocalScales(strokes, budget: measured);
    final scaleUsed = measured.used;
    final center = intrinsicBodyCenter(
      strokes['left']!,
      scales['left']!,
      budget: measured,
    );
    expect(measured.used, greaterThan(scaleUsed));
    final exact = GeometryWorkBudget(limit: measured.used);
    expect(intrinsicLocalScales(strokes, budget: exact), scales);
    expect(
      intrinsicBodyCenter(strokes['left']!, scales['left']!, budget: exact),
      center,
    );
    expect(exact.used, exact.limit);
    expect(
      () => intrinsicLocalScales(strokes, budget: GeometryWorkBudget(limit: 0)),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    expect(
      () => intrinsicBodyCenter(
        strokes['left']!,
        scales['left']!,
        budget: GeometryWorkBudget(limit: 0),
      ),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    expect(intrinsicLocalScales(strokes), scales);
    expect(intrinsicBodyCenter(strokes['left']!, scales['left']!), center);
  });
  test('requested bodies match the full partition without merging blocks', () {
    final strokes = _fixture()
      ..['structural'] = [const Offset(-3, 0), const Offset(-3, 120)];
    final partition = partitionContent(strokes);
    for (final id in strokes.keys) {
      final work = GeometryWorkBudget();
      final body = intrinsicBodyGeometry(strokes, {id}, work);
      expect(body.keys, partition.roles[id] == 'body' ? [id] : isEmpty);
      if (body[id] case final intrinsic?) {
        expect(intrinsic.scale, partition.localScales[id]);
        expect(intrinsic.center, partition.bodyCenters[id]);
      }
      expect(
        () =>
            intrinsicBodyGeometry(strokes, {id}, GeometryWorkBudget(limit: 0)),
        throwsA(isA<GeometryWorkBudgetExceeded>()),
      );
    }
  });
}

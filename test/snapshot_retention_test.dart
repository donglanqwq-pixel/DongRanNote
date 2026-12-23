import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_snapshots.dart';

void main() {
  final start = DateTime.utc(2026, 11, 15);

  test('online retention stays dense recently while spanning three days', () {
    final policy = AutomaticSnapshotPolicy.standard;
    var retained = <DateTime>[];
    for (var minute = 0; minute <= 3 * 24 * 60; minute += 15) {
      retained.add(start.add(Duration(minutes: minute)));
      retained = [
        for (final i in policy.retainedIndices(retained)) retained[i],
      ];
    }
    expect(retained, hasLength(20));
    final newest = retained.last;
    final ages = retained.reversed.map((t) => newest.difference(t)).toList();
    expect(ages.take(4), [
      Duration.zero,
      const Duration(minutes: 15),
      const Duration(minutes: 30),
      const Duration(minutes: 45),
    ]);
    expect(ages.last, const Duration(days: 3));
    expect(
      ages
          .where(
            (age) =>
                age >= const Duration(days: 1) && age < const Duration(days: 3),
          )
          .length,
      greaterThanOrEqualTo(3),
    );
    expect(
      ages
          .where(
            (age) =>
                age > const Duration(hours: 3) && age < const Duration(days: 1),
          )
          .length,
      greaterThanOrEqualTo(3),
    );
  });

  test(
    'month-long editing keeps month coverage instead of a five-hour window',
    () {
      final policy = AutomaticSnapshotPolicy.standard;
      var retained = <DateTime>[];
      for (var minute = 0; minute <= 30 * 24 * 60; minute += 15) {
        retained.add(start.add(Duration(minutes: minute)));
        retained = [
          for (final i in policy.retainedIndices(retained)) retained[i],
        ];
      }
      expect(retained, hasLength(20));
      expect(retained.first, start);
      expect(
        retained.last.difference(retained.first),
        const Duration(days: 30),
      );
      expect(
        retained
            .where(
              (t) => retained.last.difference(t) >= const Duration(days: 7),
            )
            .length,
        greaterThanOrEqualTo(3),
      );
    },
  );

  test(
    'sparse activity does not synthesize or discard versions within budget',
    () {
      final timestamps = [
        0,
        1,
        4,
        7,
        30,
        100,
      ].map((days) => start.add(Duration(days: days))).toList();
      expect(AutomaticSnapshotPolicy.standard.retainedIndices(timestamps), [
        0,
        1,
        2,
        3,
        4,
        5,
      ]);
      final unlimited = AutomaticSnapshotPolicy(
        interval: const Duration(minutes: 15),
      );
      expect(
        unlimited.retainedIndices(List.filled(30, start)),
        List.generate(30, (i) => i),
      );
    },
  );

  test(
    'small budgets and repeated or reversed clocks retain newest commits',
    () {
      for (final count in [1, 2, 3, 4, 20]) {
        final policy = AutomaticSnapshotPolicy(
          interval: const Duration(minutes: 15),
          maxPerNotebook: count,
        );
        for (final times in [
          List.filled(25, start),
          List.generate(25, (i) => start.subtract(Duration(minutes: i))),
        ]) {
          final kept = policy.retainedIndices(times);
          expect(kept, hasLength(count));
          expect(kept.last, 24);
          expect(kept.toSet(), hasLength(count));
          if (count > 1) expect(kept.first, 0);
        }
      }
    },
  );
}

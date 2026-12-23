import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

void main() {
  test(
    'bounded mark attachment keeps the exact radius boundary at every scale',
    () {
      for (final factor in [.25, 1.0, 4.0]) {
        final shift = Offset(1234 * factor, -537 * factor);
        for (final gap in [0.0, 14.999999, 15.0, 15.000001, 18.0]) {
          final input = {
            'body': [
              Offset.zero * factor + shift,
              Offset(0, 20) * factor + shift,
            ],
            'mark': [Offset(gap, 10) * factor + shift],
          };
          for (final entries in [
            input.entries,
            input.entries.toList().reversed,
          ]) {
            final source = Map.fromEntries(entries);
            final work = GeometryWorkBudget();
            final result = partitionContent(source, budget: work);
            final block = result.blocks.singleWhere(
              (b) => b.members.contains('mark'),
            );
            expect(
              block.members.toSet(),
              gap <= 15 ? {'body', 'mark'} : {'mark'},
              reason: 'gap=$gap factor=$factor',
            );
            final exact = GeometryWorkBudget(limit: work.used);
            expect(
              partitionContent(
                source,
                budget: exact,
              ).blocks.map((b) => b.members).toList(),
              result.blocks.map((b) => b.members).toList(),
            );
            expect(exact.used, work.used);
          }
        }
      }
    },
  );
}

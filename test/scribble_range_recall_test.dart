import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';
import 'package:lightweight_notes/core/scribble_range/range_recall.dart';

NoteObject stroke(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 1,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
    smoothing: 0,
  ),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hull = [Offset(0, 0), Offset(40, 0), Offset(40, 40), Offset(0, 40)];
  List<NoteObject> fixture() => [
    stroke('body', const [Offset(10, 1), Offset(10, 21)]),
    stroke('dot', const [Offset(10, -2)]),
  ];
  test('recall reaches a detached mark entirely outside the initial query', () {
    final objects = fixture();
    final result = eraseScribbleInk(objects, hull);
    expect(result.aborted, isFalse);
    expect(result.objects, isEmpty);
  });
  test('recall does not propagate from new marks or cross to another body', () {
    final objects = [
      ...fixture(),
      stroke('far-dot', const [Offset(10, -8)]),
      stroke('neighbor', const [Offset(30, -6), Offset(30, 14)]),
    ];
    final context = prepareMemberContext(objects)!;
    final partition = partitionContent(context.geometry);
    final proposals = recallOwnedMembers(
      context,
      partition,
      {'body'},
      hull,
      GeometryWorkBudget(),
    );
    expect(proposals.contains('neighbor'), isFalse);
    expect(proposals.contains('far-dot'), isFalse);
    expect(proposals.contains('body'), isFalse);
  });
  test('bounded recall is order independent and failure leaves the next call usable', () {
    final objects = fixture();
    final context = prepareMemberContext(objects)!;
    final partition = partitionContent(context.geometry);
    expect(
      () => recallOwnedMembers(
        context,
        partition,
        {'body'},
        hull,
        GeometryWorkBudget(limit: 0),
      ),
      throwsA(isA<GeometryWorkBudgetExceeded>()),
    );
    final expected = recallOwnedMembers(
      context,
      partition,
      {'body'},
      hull,
      GeometryWorkBudget(),
    );
    final reversed = prepareMemberContext(objects.reversed.toList())!;
    expect(
      recallOwnedMembers(
        reversed,
        partitionContent(reversed.geometry),
        {'body'},
        hull.reversed.toList(),
        GeometryWorkBudget(),
      ),
      expected,
    );
    expect(expected, {'dot'});
  });
}

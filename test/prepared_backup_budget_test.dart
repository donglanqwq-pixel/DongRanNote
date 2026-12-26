import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/data/safe_archive.dart';

Notebook _note({List<InkPoint> points = const []}) => Notebook(
  id: 'budget',
  title: '预算',
  pages: [
    NotePage(
      id: 'page',
      objects: [NoteObject(id: 'ink', type: ObjectType.ink, points: points)],
    ),
  ],
);

void main() {
  for (final idle in [false, true]) {
    Future<Uint8List?> prepare(Notebook note, {int? maxBytes}) {
      Future<Uint8List?> action() => prepareNotebookExportEntry(
        note,
        shouldContinue: () => true,
        maxBytes: maxBytes,
      );
      return idle ? withIdlePagePriority(action, () => true) : action();
    }

    test('complete envelope respects exact budget (idle=$idle)', () async {
      final note = _note(points: [const InkPoint(1, 2)]);
      final unbounded = (await prepare(note))!;
      expect(await prepare(note, maxBytes: unbounded.length), unbounded);
      expect(await prepare(note, maxBytes: unbounded.length - 1), isNull);
      expect(await prepare(note, maxBytes: 0), isNull);
      expect((await parsePreparedNotebookExportEntry(unbounded)).pointCount, 1);
      final live = await prepareLiveNotebookExportEntry(note);
      expect(live.pointCount, 1);
    });

    test(
      'budget stops before encoding the remaining stroke (idle=$idle)',
      () async {
        final note = _note(
          points: [
            for (var i = 0; i < 4000; i++) InkPoint(i.toDouble(), 0),
            const InkPoint(double.nan, 0),
          ],
        );
        expect(await prepare(note, maxBytes: 4096), isNull);
        // Unbounded preparation still reaches and rejects the invalid source.
        await expectLater(prepare(note), throwsFormatException);
      },
    );
  }

  test(
    'bounded idle encoding remains interruptible inside a long stroke',
    () async {
      var active = true;
      final note = _note(
        points: [for (var i = 0; i < 100000; i++) InkPoint(i.toDouble(), 0)],
      );
      final pending = withIdlePagePriority(
        () => prepareNotebookExportEntry(
          note,
          shouldContinue: () => active,
          maxBytes: 32 * 1024 * 1024,
        ),
        () => active,
      );
      await Future<void>.delayed(Duration.zero);
      active = false;
      expect(await pending, isNull);
    },
  );
}

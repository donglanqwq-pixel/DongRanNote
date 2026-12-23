import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject stroke(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 15)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

final open = stroke('open', const [
  Offset(85, 60),
  Offset(75, 60),
  Offset(75, 100),
  Offset(75, 165),
  Offset(75, 205),
  Offset(85, 205),
]);
final close = stroke('close', const [
  Offset(236, 60),
  Offset(246, 60),
  Offset(246, 100),
  Offset(246, 165),
  Offset(246, 205),
  Offset(236, 205),
]);
List<NoteObject> cells(List<double> rows) => [
  for (final y in rows)
    for (final x in [110.0, 150.0, 190.0])
      stroke('cell-$x-$y', [
        Offset(x, y + 4),
        Offset(x + 6, y),
        Offset(x + 12, y + 12),
        Offset(x + 4, y + 17),
      ]),
];
const sweep = [
  Offset(20, 40),
  Offset(250, 114),
  Offset(20, 80),
  Offset(250, 128),
  Offset(20, 120),
  Offset(250, 142),
  Offset(20, 160),
  Offset(250, 158),
  Offset(20, 200),
  Offset(250, 172),
  Offset(20, 220),
  Offset(250, 186),
];

List<NoteObject> outsideSupport() => [
  for (final x in [32.0, 52.0])
    for (final y in [75.0, 120.0, 165.0])
      stroke('support-$x-$y', [
        Offset(x, y + 4),
        Offset(x + 6, y),
        Offset(x + 12, y + 12),
        Offset(x + 4, y + 17),
      ]),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a broad sweep finishes a unique fence around already owned cells', () {
    final objects = [
      open,
      ...cells([110, 145, 170]),
      close,
    ];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, isEmpty);
    }
  });
  test(
    'fence completion preserves translated, scaled and reversed geometry',
    () {
      for (final factor in [.5, 2.0]) {
        const delta = Offset(320, 180);
        final objects =
            [
                  open,
                  ...cells([110, 145, 170]),
                  close,
                ]
                .map(
                  (o) => o.copyWith(
                    position:
                        o.center * factor +
                        delta -
                        Offset(o.width / 2, o.height / 2),
                    scaleX: o.scaleX * factor,
                    scaleY: o.scaleY * factor,
                  ),
                )
                .toList();
        final original = [
          open,
          ...cells([110, 145, 170]),
          close,
        ];
        for (var i = 0; i < objects.length; i++) {
          final local = original[i].points.first.offset;
          final expected = objectToPage(original[i], local) * factor + delta;
          expect(
            (objectToPage(objects[i], local) - expected).distance,
            lessThan(1e-8),
          );
        }
        final path = [for (final p in sweep.reversed) p * factor + delta];
        final result = eraseScribbleInk(objects.reversed.toList(), path);
        expect(result.aborted, isFalse);
        expect(result.objects, isEmpty);
      }
    },
  );
  test('a surviving interior object vetoes fence completion', () {
    final retained = stroke('retained', const [
      Offset(180, 70),
      Offset(184, 73),
    ]);
    final result = eraseScribbleInk([
      open,
      ...cells([110, 145, 170]),
      close,
      retained,
    ], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, containsAll([same(close), same(retained)]));
  });
  test('one occupied row cannot own the uncovered ends of a fence', () {
    // Keep the local handwriting scale with glyphs outside the enclosure.
    final result = eraseScribbleInk([
      open,
      ...cells([145]),
      ...outsideSupport(),
      close,
    ], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, contains(same(close)));
  });
  test(
    'retained crossing ink vetoes completion even with its center outside',
    () {
      final crossing = stroke('crossing', const [
        Offset(-200, 130),
        Offset(160, 130),
      ]);
      final result = eraseScribbleInk([
        open,
        ...cells([110, 145, 170]),
        ...outsideSupport(),
        close,
        crossing,
      ], sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, containsAll([same(close), same(crossing)]));
    },
  );
  test(
    'locked ink and typed content retain both shared fences without sampling',
    () {
      final locked = stroke('locked', const [
        Offset(135, 130),
        Offset(139, 137),
      ]).copyWith(locked: true);
      final text = NoteObject(
        id: 'text',
        type: ObjectType.text,
        position: const Offset(130, 125),
        width: 20,
        height: 14,
        text: 'x',
      );
      for (final retained in [locked, text]) {
        final result = eraseScribbleInk([
          open,
          ...cells([110, 145, 170]),
          close,
          retained,
        ], sweep);
        expect(result.aborted, isFalse);
        expect(
          result.objects,
          containsAll([same(open), same(close), same(retained)]),
        );
      }
    },
  );
  test('a missing or ambiguous mate leaves the fence intact', () {
    final duplicateOpen = stroke('second-open', const [
      Offset(94, 60),
      Offset(84, 60),
      Offset(84, 100),
      Offset(84, 165),
      Offset(84, 205),
      Offset(94, 205),
    ]);
    for (final objects in [
      [
        ...cells([110, 145, 170]),
        close,
      ],
      [
        open,
        duplicateOpen,
        ...cells([110, 145, 170]),
        close,
      ],
    ]) {
      final result = eraseScribbleInk(objects, sweep);
      expect(result.aborted, isFalse);
      expect(result.objects, contains(same(close)));
    }
  });
  test('same-facing delimiters do not form a matrix enclosure', () {
    final sameFacing = stroke('same-facing', const [
      Offset(246, 60),
      Offset(236, 60),
      Offset(236, 100),
      Offset(236, 165),
      Offset(236, 205),
      Offset(246, 205),
    ]);
    final result = eraseScribbleInk([
      open,
      ...cells([110, 145, 170]),
      sameFacing,
    ], sweep);
    expect(result.aborted, isFalse);
    expect(result.objects, contains(same(sameFacing)));
  });
  test('the live editor index keeps completion in one reversible edit', () {
    final typed = NoteObject(
      id: 'typed',
      type: ObjectType.text,
      position: const Offset(130, 125),
      width: 20,
      height: 14,
      text: 'x',
    );
    for (final retained in <NoteObject?>[null, typed]) {
      final original = [
        open,
        ...cells([110, 145, 170]),
        close,
        ?retained,
      ];
      final editor = EditorController(
        Notebook(
          id: 'fences',
          title: 'fences',
          pages: [NotePage(id: 'page', objects: original)],
        ),
      );
      addTearDown(editor.dispose);
      expect(editor.eraseScribble(sweep), isTrue);
      final expected = [
        if (retained != null) ...[open, close, retained],
      ];
      expect(editor.page.objects, expected);
      expect(editor.undoCount, 1);
      editor.undo();
      expect(editor.page.objects, original);
      editor.redo();
      expect(editor.page.objects, expected);
    }
  });
}

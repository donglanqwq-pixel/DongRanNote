import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

const region = [Offset(20, 20), Offset(80, 20), Offset(80, 80), Offset(20, 80)];
NoteObject line(String id, List<Offset> points) => createInkStroke(
  [for (final (i, p) in points.indexed) InkPoint(p.dx, p.dy, time: i * 10)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
    smoothing: 0,
  ),
  id: id,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('remote text in the same row cannot dilute local ownership', () {
    final anchor = line('anchor', const [
      Offset(30, 25),
      Offset(45, 25),
      Offset(45, 60),
      Offset(30, 60),
    ]);
    final target = line('target', const [
      Offset(55, 10),
      Offset(70, 10),
      Offset(70, 45),
      Offset(55, 45),
    ]);
    final remote = [
      for (var i = 0; i < 8; i++)
        line('remote-$i', [
          Offset(100 + i * 40.0, 25),
          Offset(115 + i * 40.0, 25),
          Offset(115 + i * 40.0, 60),
          Offset(100 + i * 40.0, 60),
        ]),
    ];
    for (final objects in [
      [anchor, target, ...remote],
      [...remote.reversed, target, anchor],
    ]) {
      final result = eraseScribbleInk(objects, region);
      expect(result.objects.length, remote.length);
      for (final o in remote) {
        expect(result.objects.any((r) => identical(r, o)), isTrue);
      }
    }
  });
  test(
    'finish an enclosed member without consuming its connected neighbor',
    () {
      final target = line('target', [
        const Offset(30, 19),
        const Offset(30, 35),
        const Offset(70, 35),
      ]);
      final neighbor = line('neighbor', [
        const Offset(70, 35),
        const Offset(110, 35),
      ]);
      for (final objects in [
        [target, neighbor],
        [neighbor, target],
      ]) {
        final result = eraseScribbleInk(objects, region);
        expect(result.changed, isTrue);
        expect(result.objects.any((o) => o.id == 'target'), isFalse);
        expect(
          result.objects.any(
            (o) => o.points.any((p) => o.position.dx + p.x > 100),
          ),
          isTrue,
        );
      }
    },
  );
  test('a substantial outside tail stays even with high coverage', () {
    final target = line('long-tail', [
      const Offset(30, 10),
      const Offset(30, 70),
      const Offset(70, 70),
    ]);
    final result = eraseScribbleInk([target], region);
    expect(result.objects, isNotEmpty);
    expect(
      result.objects.any((o) => o.points.any((p) => o.position.dy + p.y < 15)),
      isTrue,
    );
  });
  test('mostly outside nib-sized grazing stroke is not completed', () {
    final neighbor = line('grazed', [
      const Offset(25, 19),
      const Offset(75, 19),
      const Offset(75, 21),
    ]);
    final result = eraseScribbleInk([neighbor], region);
    expect(result.objects, isNotEmpty);
  });

  test(
    'row inference must not swallow an adjacent character past the side edge',
    () {
      final anchor = line('anchor', [
        const Offset(30, 30),
        const Offset(30, 65),
        const Offset(60, 65),
        const Offset(60, 30),
      ]);
      final neighbor = line('neighbor', [
        const Offset(70, 30),
        const Offset(95, 30),
        const Offset(95, 65),
        const Offset(70, 65),
      ]);
      final result = eraseScribbleInk([anchor, neighbor], region);
      expect(result.objects.any((o) => o.id == 'anchor'), isFalse);
      expect(
        result.objects.any(
          (o) => o.points.any((p) => o.position.dx + p.x > 90),
        ),
        isTrue,
      );
    },
  );
  test('an upper neighboring row and unbracketed punctuation stay', () {
    final anchor = line('anchor', [
      const Offset(30, 30),
      const Offset(30, 65),
      const Offset(60, 65),
      const Offset(60, 30),
    ]);
    final above = line('above', [
      const Offset(30, 0),
      const Offset(30, 18),
      const Offset(60, 18),
    ]);
    final punctuation = line('punctuation', [
      const Offset(83, 34),
      const Offset(90, 34),
    ]);
    final result = eraseScribbleInk([anchor, above, punctuation], region);
    expect(result.objects.any((o) => identical(o, above)), isTrue);
    expect(result.objects.any((o) => identical(o, punctuation)), isTrue);
  });

  test(
    'owned local row completes the clipped glyph and bracketed short mark',
    () {
      final anchor = line('anchor', const [
        Offset(30, 25),
        Offset(45, 25),
        Offset(45, 60),
        Offset(30, 60),
      ]);
      final target = line('glyph', const [
        Offset(55, 10),
        Offset(70, 10),
        Offset(70, 45),
        Offset(55, 45),
      ]);
      final mark = line('short-mark', const [Offset(47, 14), Offset(53, 14)]);
      final above = line('next-row', const [
        Offset(30, 0),
        Offset(30, 8),
        Offset(45, 8),
      ]);
      for (final objects in [
        [anchor, target, mark, above],
        [above, mark, target, anchor],
      ]) {
        final result = eraseScribbleInk(objects, region);
        expect(result.objects, [above]);
      }
    },
  );

  test(
    'row completion is one reversible edit and does not need a second erase',
    () {
      final anchor = line('anchor', const [
        Offset(30, 25),
        Offset(45, 25),
        Offset(45, 60),
        Offset(30, 60),
      ]);
      final target = line('glyph', const [
        Offset(55, 10),
        Offset(70, 10),
        Offset(70, 45),
        Offset(55, 45),
      ]);
      final mark = line('short-mark', const [Offset(47, 14), Offset(53, 14)]);
      final above = line('next-row', const [
        Offset(30, 0),
        Offset(30, 8),
        Offset(45, 8),
      ]);
      final editor = EditorController(
        Notebook(
          id: 'row',
          title: 'Row',
          pages: [
            NotePage(id: 'p', objects: [anchor, target, mark, above]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      expect(editor.eraseScribble(region), isTrue);
      expect(editor.page.objects, [above]);
      expect(editor.undoCount, 1);
      expect(editor.eraseScribble(region), isFalse);
      expect(editor.undoCount, 1);
      editor.undo();
      expect(editor.page.objects, [anchor, target, mark, above]);
      editor.redo();
      expect(editor.page.objects, [above]);
    },
  );

  test('a tall bracket cannot merge separate local text rows', () {
    final anchor = line('anchor', const [
      Offset(30, 25),
      Offset(45, 25),
      Offset(45, 60),
      Offset(30, 60),
    ]);
    final target = line('glyph', const [
      Offset(55, 10),
      Offset(70, 10),
      Offset(70, 45),
      Offset(55, 45),
    ]);
    final bracket = line('bracket', const [
      Offset(23, 0),
      Offset(18, 0),
      Offset(18, 100),
      Offset(23, 100),
    ]);
    final above = line('next-row', const [
      Offset(30, 0),
      Offset(30, 8),
      Offset(45, 8),
    ]);
    for (final objects in [
      [anchor, target, bracket, above],
      [above, bracket, target, anchor],
    ]) {
      final result = eraseScribbleInk(objects, region);
      expect(result.objects.any((o) => o.id == 'glyph'), isFalse);
      expect(result.objects.any((o) => identical(o, above)), isTrue);
      expect(
        result.objects.any((o) => o.points.any((p) => o.position.dy + p.y < 5)),
        isTrue,
      );
    }
  });

  test('split matrix rows still complete bracketed short punctuation', () {
    final anchor = line('anchor', const [
      Offset(30, 25),
      Offset(45, 25),
      Offset(45, 60),
      Offset(30, 60),
    ]);
    final target = line('glyph', const [
      Offset(55, 10),
      Offset(70, 10),
      Offset(70, 45),
      Offset(55, 45),
    ]);
    final mark = line('short-mark', const [Offset(47, 14), Offset(53, 14)]);
    final bracket = line('bracket', const [
      Offset(23, 0),
      Offset(18, 0),
      Offset(18, 100),
      Offset(23, 100),
    ]);
    final above = line('next-row', const [
      Offset(30, 0),
      Offset(30, 8),
      Offset(45, 8),
    ]);
    for (final objects in [
      [anchor, target, mark, bracket, above],
      [above, bracket, mark, target, anchor],
    ]) {
      final result = eraseScribbleInk(objects, region);
      expect(
        result.objects.any((o) => o.id == 'glyph' || o.id == 'short-mark'),
        isFalse,
      );
      expect(result.objects.any((o) => identical(o, above)), isTrue);
    }
  });

  test('tall structural brackets do not own text below the erased row', () {
    final left = line('left-bracket', const [Offset(30, 20), Offset(30, 80)]);
    final right = line('right-bracket', const [Offset(70, 10), Offset(70, 90)]);
    final mark = line('outside-mark', const [Offset(47, 85), Offset(53, 85)]);
    final digits = [
      for (var i = 0; i < 6; i++)
        line('digit-$i', [Offset(39 + i * 4, 30), Offset(39 + i * 4, 40)]),
    ];
    final objects = [left, right, mark, ...digits];
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, region);
      expect(result.objects.any((o) => identical(o, mark)), isTrue);
      expect(result.objects.any((o) => o.id.startsWith('digit-')), isFalse);
    }
  });

  test(
    'compact capital shares its centered numeral row, not the row above',
    () {
      final capital = line('capital', const [
        Offset(25, 10),
        Offset(40, 58),
        Offset(10, 58),
        Offset(25, 10),
      ]);
      final numeral = line('numeral', const [
        Offset(47, 32),
        Offset(65, 32),
        Offset(47, 54),
        Offset(65, 54),
      ]);
      final bracket = line('bracket', const [
        Offset(85, 0),
        Offset(80, 0),
        Offset(80, 100),
        Offset(85, 100),
      ]);
      final above = line('above', const [
        Offset(10, 0),
        Offset(30, 0),
        Offset(30, 8),
      ]);
      const sweep = [
        Offset(5, 30),
        Offset(90, 30),
        Offset(90, 80),
        Offset(5, 80),
      ];
      for (final objects in [
        [capital, numeral, bracket, above],
        [above, bracket, numeral, capital],
      ]) {
        final result = eraseScribbleInk(objects, sweep);
        expect(result.objects.any((o) => o.id == 'capital'), isFalse);
        expect(result.objects.any((o) => identical(o, above)), isTrue);
        expect(
          result.objects.any(
            (o) => o.points.any((p) => o.position.dy + p.y > 90),
          ),
          isTrue,
        );
      }
    },
  );

  test('a tall compact neighbor off the anchor row keeps its outside tail', () {
    final neighbor = line('neighbor', const [
      Offset(25, 0),
      Offset(40, 48),
      Offset(10, 48),
      Offset(25, 0),
    ]);
    final numeral = line('numeral', const [
      Offset(47, 32),
      Offset(65, 32),
      Offset(47, 54),
      Offset(65, 54),
    ]);
    final bracket = line('bracket', const [
      Offset(85, 0),
      Offset(80, 0),
      Offset(80, 100),
      Offset(85, 100),
    ]);
    const sweep = [
      Offset(5, 30),
      Offset(90, 30),
      Offset(90, 80),
      Offset(5, 80),
    ];
    for (final objects in [
      [neighbor, numeral, bracket],
      [bracket, numeral, neighbor],
    ]) {
      final result = eraseScribbleInk(objects, sweep);
      expect(result.objects.any((o) => o.id == 'neighbor'), isTrue);
      expect(
        result.objects
            .where((o) => o.id == 'neighbor')
            .single
            .points
            .any((p) => p.y + neighbor.position.dy < 5),
        isTrue,
      );
    }
  });
}

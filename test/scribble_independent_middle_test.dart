import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';

import 'package:lightweight_notes/core/scribble_eraser.dart';

import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

// Procedural geometry only; no original handwriting or corpus identifiers.
NoteObject _glyph(String id, double x, double y) => createInkStroke(
  [
    InkPoint(x, y),
    InkPoint(x + 8, y + 4),
    InkPoint(x + 2, y + 16),
    InkPoint(x + 10, y + 12),
  ],
  const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
  id: id,
);

List<NoteObject> _group(String prefix, double x) => [
  for (final y in [40.0, 65.0, 90.0])
    for (var i = 0; i < 4; i++) _glyph('$prefix-$i-$y', x + i * 15, y),
];

List<Offset> _sweepTrace() => [
  for (var i = 0; i < 6; i++) Offset(i.isEven ? 0 : 90, 30 + i * 16.0),
  for (var i = 0; i < 6; i++) Offset(i.isEven ? 240 : 330, 30 + i * 16.0),
];

List<Offset> _split(List<Offset> points) => [
  points.first,
  for (var i = 1; i < points.length; i++)
    for (var k = 1; k <= 7; k++)
      points[i - 1] + (points[i] - points[i - 1]) * (k / 7),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final sameBlock in [false, true]) {
    test(
      'confirmed middle semantics sameBlock=$sameBlock survives scale, order and subdivision',
      () {
        for (final factor in [.25, 1.0, 4.0]) {
          for (final subdivide in [false, true]) {
            final originals = sameBlock
                ? [
                    for (final y in [40.0, 65.0, 90.0])
                      for (var i = 0; i < 20; i++)
                        _glyph('body-$i-$y', 20 + i * 15, y),
                  ]
                : [
                    ..._group('left', 20),
                    ..._group('middle', 140),
                    ..._group('right', 260),
                  ];
            final translation = Offset(-320 * factor, 180 * factor);
            Offset transform(Offset p) => p * factor + translation;
            final objects = [
              for (final object in originals)
                createInkStroke(
                  [
                    for (final (i, p)
                        in (subdivide
                                ? _split([
                                    for (final p in object.points)
                                      p.offset + object.position,
                                  ])
                                : [
                                    for (final p in object.points)
                                      p.offset + object.position,
                                  ])
                            .indexed)
                      InkPoint(
                        transform(p).dx,
                        transform(p).dy,
                        time: i.toDouble(),
                      ),
                  ],
                  BrushPreset(
                    kind: BrushKind.ballpoint,
                    width: factor,
                    smoothing: 0,
                  ),
                  id: object.id,
                ),
            ];
            final rawTrace = _sweepTrace();
            final trace = [
              for (final p in subdivide ? _split(rawTrace) : rawTrace)
                transform(p),
            ];
            for (final order in [objects, objects.reversed.toList()]) {
              final before = jsonEncode([for (final o in order) o.toJson()]);
              final result = eraseScribbleInk(order, trace);
              expect(jsonEncode([for (final o in order) o.toJson()]), before);
              expect(result.aborted, isFalse);
              expect(result.changed, isTrue);
              final expected = {
                for (final o in objects)
                  if (!sameBlock && o.id.startsWith('middle')) o.id,
              };
              expect(
                result.objects.map((o) => o.id).toSet(),
                expected,
                reason:
                    'factor=$factor subdivision=$subdivide sameBlock=$sameBlock',
              );
              expect(
                result.objects.every(
                  (o) => objects.any((original) => identical(o, original)),
                ),
                isTrue,
              );
            }
          }
        }
      },
    );
  }
  test('small tremor and duplicate events during the connecting visit are not repeated deletion', () {
    final original = _sweepTrace();
    final trace = [
      ...original.take(6),
      const Offset(140, 85),
      const Offset(142, 84),
      const Offset(140, 83),
      const Offset(140, 83),
      const Offset(200, 55),
      ...original.skip(6),
    ];
    final objects = [
      ..._group('left', 20),
      ..._group('middle', 140),
      ..._group('right', 260),
    ];
    final result = eraseScribbleInk(objects, trace);
    expect(result.aborted, isFalse);
    expect(result.objects.map((o) => o.id).toSet(), {
      for (final o in objects)
        if (o.id.startsWith('middle')) o.id,
    });
  });
  test('a nearby separate intrinsic piece still belongs to its swept row', () {
    final piece = _glyph('piece', 116, 65);
    final objects = [..._group('left', 35), piece, ..._group('right', 260)];
    final context = prepareMemberContext(objects)!;
    final partition = partitionContent(
      context.geometry,
      budget: GeometryWorkBudget(limit: 8000000),
    );
    expect(
      partition.blocks.singleWhere((b) => b.members.contains('piece')).members,
      ['piece'],
    );
    for (final order in [objects, objects.reversed.toList()]) {
      final result = eraseScribbleInk(order, _sweepTrace());
      expect(result.aborted, isFalse);
      expect(result.objects, isEmpty);
    }
  });

  for (final dx in [0.0, 160.0]) {
    for (final jitter in [false, true]) {
      for (final subdivide in [false, true]) {
        test(
          'large separated patches preserve middle offset=$dx jitter=$jitter subdivide=$subdivide',
          () {
            final objects = [
              ..._group('upper', 20),
              for (final o in _group('middle', 20))
                o.copyWith(position: o.position + Offset(dx / 2, 160)),
              for (final o in _group('lower', 20))
                o.copyWith(position: o.position + Offset(dx, 320)),
            ];
            final trace = [
              for (var i = 0; i < 10; i++)
                Offset(i.isEven ? 0 : 150, 30 + i * 9.0),
              if (jitter)
                for (final t in [.25, .5, .75]) ...[
                  Offset(150 + (dx - 150) * t, 111 + (350 - 111) * t),
                  Offset(152 + (dx - 150) * t, 111 + (350 - 111) * t),
                ],
              for (var i = 0; i < 10; i++)
                Offset(dx + (i.isEven ? 0 : 150), 350 + i * 9.0),
            ];
            final result = eraseScribbleInk(
              objects,
              subdivide ? _split(trace) : trace,
            );
            expect(result.aborted, isFalse);
            expect(result.objects.map((o) => o.id).toSet(), {
              for (final o in objects)
                if (o.id.startsWith('middle')) o.id,
            });
            expect(
              result.objects.every((o) => objects.any((v) => identical(v, o))),
              isTrue,
            );
          },
        );
      }
    }
  }

  test('surrounding glyph scale distinguishes independent content from a self-sized speck', () {
    for (final tiny in [false, true]) {
      final glyph = _glyph('middle-glyph', 140, 65);
      final middle = tiny
          ? glyph.copyWith(
              position:
                  glyph.position +
                  Offset(
                    glyph.width * (.15 - 1) / 2,
                    glyph.height * (.15 - 1) / 2,
                  ),
              scaleX: .15,
              scaleY: .15,
            )
          : glyph;
      final objects = [..._group('left', 20), middle, ..._group('right', 260)];
      final context = prepareMemberContext(objects)!;
      final partition = partitionContent(
        context.geometry,
        budget: GeometryWorkBudget(limit: 8000000),
      );
      expect(partition.roles[middle.id], 'body');
      final result = eraseScribbleInk(objects, _sweepTrace());
      expect(result.aborted, isFalse);
      expect(result.objects, tiny ? isEmpty : [same(middle)]);
    }
  });

  test('ordinary between-pass space belongs to the same large sweep', () {
    final objects = [
      for (final y in [80.0, 140.0, 200.0])
        for (var i = 0; i < 9; i++) _glyph('row-$y-$i', 20 + i * 30, y),
    ];
    final trace = [
      for (var i = 0; i < 9; i++) Offset(i.isEven ? 0 : 330, i * 60.0),
    ];
    final result = eraseScribbleInk(objects, trace);
    expect(result.aborted, isFalse);
    expect(result.objects, isEmpty);
  });

  test(
    'preserved middle ink and deleted targets form one editor undo transaction',
    () {
      final objects = [
        ..._group('left', 20),
        ..._group('middle', 140),
        ..._group('right', 260),
      ];
      final editor = EditorController(
        Notebook(
          id: 'book',
          title: '',
          pages: [NotePage(id: 'page', objects: objects)],
        ),
      );
      addTearDown(editor.dispose);
      final before = jsonEncode([
        for (final o in editor.page.objects) o.toJson(),
      ]);
      expect(editor.canUndo, isFalse);
      expect(editor.eraseScribble(_sweepTrace()), isTrue);
      expect(editor.page.objects.map((o) => o.id).toSet(), {
        for (final o in objects)
          if (o.id.startsWith('middle')) o.id,
      });
      expect(editor.spatialIndex.length, 12);
      final after = jsonEncode([
        for (final o in editor.page.objects) o.toJson(),
      ]);
      editor.undo();
      expect(
        jsonEncode([for (final o in editor.page.objects) o.toJson()]),
        before,
      );
      expect(editor.spatialIndex.length, objects.length);
      expect(editor.canUndo, isFalse);
      editor.redo();
      expect(
        jsonEncode([for (final o in editor.page.objects) o.toJson()]),
        after,
      );
      expect(editor.spatialIndex.length, 12);
    },
  );
  for (final dx in [0.0, 160.0]) {
    for (final jitter in [false, true]) {
      for (final subdivide in [false, true]) {
        test(
          'narrow patch transfer preserves independent middle dx=$dx jitter=$jitter subdivision=$subdivide',
          () {
            for (final factor in [.25, 1.0, 4.0]) {
              final raw = [
                ..._group('upper', 20),
                for (final o in _group('middle', 20))
                  o.copyWith(position: o.position + Offset(dx / 2, 160)),
                for (final o in _group('lower', 20))
                  o.copyWith(position: o.position + Offset(dx, 320)),
              ];
              final shift = Offset(-210 * factor, 180 * factor);
              final objects = [
                for (final o in raw)
                  o.copyWith(
                    position:
                        o.center * factor +
                        shift -
                        Offset(o.width / 2, o.height / 2),
                    scaleX: o.scaleX * factor,
                    scaleY: o.scaleY * factor,
                  ),
              ];
              final trace = [
                for (var i = 0; i < 6; i++)
                  Offset(i.isEven ? 0 : 90, 30 + i * 16.0),
                if (jitter)
                  for (final t in [.25, .5, .75]) ...[
                    Offset(90 + (dx - 90) * t, 110 + (350 - 110) * t),
                    Offset(92 + (dx - 90) * t, 110 + (350 - 110) * t),
                  ],
                for (var i = 0; i < 6; i++)
                  Offset(dx + (i.isEven ? 0 : 90), 350 + i * 16.0),
              ];
              for (final order in [objects, objects.reversed.toList()]) {
                final before = jsonEncode([for (final o in order) o.toJson()]);
                final result = eraseScribbleInk(order, [
                  for (final p in subdivide ? _split(trace) : trace)
                    p * factor + shift,
                ]);
                expect(result.aborted, isFalse);
                expect(result.objects.map((o) => o.id).toSet(), {
                  for (final o in objects)
                    if (o.id.startsWith('middle')) o.id,
                }, reason: 'factor=$factor');
                expect(
                  result.objects.every(
                    (o) => objects.any((v) => identical(v, o)),
                  ),
                  isTrue,
                );
                expect(jsonEncode([for (final o in order) o.toJson()]), before);
              }
            }
          },
        );
      }
    }
  }
  test('a single object spanning both narrow patches is removed whole', () {
    final spanning = createInkStroke(
      [
        const InkPoint(10, 60),
        const InkPoint(80, 60),
        const InkPoint(80, 400),
        const InkPoint(10, 400),
        const InkPoint(10, 60),
      ],
      const BrushPreset(kind: BrushKind.ballpoint, width: 1, smoothing: 0),
      id: 'spanning',
    );
    final objects = [
      ..._group('upper', 20),
      for (final o in _group('lower', 20))
        o.copyWith(position: o.position + const Offset(0, 320)),
      spanning,
    ];
    final trace = [
      for (var i = 0; i < 6; i++) Offset(i.isEven ? 0 : 90, 30 + i * 16.0),
      for (var i = 0; i < 6; i++) Offset(i.isEven ? 0 : 90, 350 + i * 16.0),
    ];
    final result = eraseScribbleInk(objects, trace);
    expect(result.aborted, isFalse);
    expect(result.objects, isEmpty);
  });
  test('narrow separated patches and preserved middle ink form one editor undo transaction', () {
    final objects = [
      ..._group('upper', 20),
      for (final o in _group('middle', 20))
        o.copyWith(position: o.position + const Offset(80, 160)),
      for (final o in _group('lower', 20))
        o.copyWith(position: o.position + const Offset(160, 320)),
    ];
    final editor = EditorController(
      Notebook(
        id: 'book',
        title: '',
        pages: [NotePage(id: 'page', objects: objects)],
      ),
    );
    addTearDown(editor.dispose);
    final before = jsonEncode([
      for (final o in editor.page.objects) o.toJson(),
    ]);
    expect(editor.canUndo, isFalse);
    expect(
      editor.eraseScribble([
        for (var i = 0; i < 6; i++) Offset(i.isEven ? 0 : 90, 30 + i * 16.0),
        for (var i = 0; i < 6; i++)
          Offset(160 + (i.isEven ? 0 : 90), 350 + i * 16.0),
      ]),
      isTrue,
    );
    expect(editor.page.objects.map((o) => o.id).toSet(), {
      for (final o in objects)
        if (o.id.startsWith('middle')) o.id,
    });
    expect(editor.spatialIndex.length, 12);
    final after = jsonEncode([for (final o in editor.page.objects) o.toJson()]);
    editor.undo();
    expect(
      jsonEncode([for (final o in editor.page.objects) o.toJson()]),
      before,
    );
    expect(editor.spatialIndex.length, objects.length);
    expect(editor.canUndo, isFalse);
    editor.redo();
    expect(
      jsonEncode([for (final o in editor.page.objects) o.toJson()]),
      after,
    );
    expect(editor.spatialIndex.length, 12);
  });
}

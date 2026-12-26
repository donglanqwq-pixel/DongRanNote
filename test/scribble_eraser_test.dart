import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

const _region = Rect.fromLTRB(20, 20, 80, 80);

NoteObject _stroke(
  String id,
  List<Offset> points, {
  double width = 2,
  String? groupId,
  bool locked = false,
}) => createInkStroke(
  [
    for (var i = 0; i < points.length; i++)
      InkPoint(
        points[i].dx,
        points[i].dy,
        time: i * 16,
        pressure: 0.25 + i / (points.length + 1) * 0.6,
        tilt: 0.4,
        orientation: 0.7,
      ),
  ],
  BrushPreset(
    kind: BrushKind.ballpoint,
    width: width,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
  ),
  id: id,
).copyWith(groupId: groupId, locked: locked);

/// Repeated turns around the boundary deliberately leave the middle untouched
/// by the pointer polyline. The filled gesture hull still covers the middle.
List<Offset> _scribble(Rect rect) => [
  for (var lap = 0; lap < 3; lap++) ...[
    rect.topLeft,
    rect.topRight,
    rect.bottomRight,
    rect.bottomLeft,
    rect.topLeft,
  ],
];

List<NoteObject> _crossGlyph(String id, {Offset offset = Offset.zero}) => [
  _stroke('$id-horizontal', [
    const Offset(35, 50) + offset,
    const Offset(65, 50) + offset,
  ]),
  _stroke('$id-vertical', [
    const Offset(50, 35) + offset,
    const Offset(50, 65) + offset,
  ]),
];

bool _painted(Iterable<NoteObject> objects, Offset pagePoint) => objects.any(
  (object) =>
      object.type == ObjectType.ink &&
      buildInkOutline(object).contains(pageToObject(object, pagePoint)),
);

List<Offset> _pageSamples(NoteObject object) => [
  for (final sample in inkDisplaySamples(object))
    objectToPage(object, sample.point.offset),
];

List<String> _geometry(List<NoteObject> objects) =>
    [for (final object in objects) jsonEncode(object.toJson()..remove('id'))]
      ..sort();

EditorController _editor(
  List<NoteObject> objects, {
  void Function(Notebook)? onChanged,
}) => EditorController(
  Notebook(
    id: 'scribble-notebook',
    title: 'Geometry fixtures',
    pages: [NotePage(id: 'page', objects: objects)],
  ),
  onChanged: onChanged,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'owned center with spilling endpoints clips locally without expansion',
    () {
      final target = _stroke('synthetic-local', [
        const Offset(10, 50),
        const Offset(90, 50),
      ]);
      final neighbor = _stroke('synthetic-outside', [
        const Offset(86, 20),
        const Offset(86, 40),
      ]);
      final result = eraseScribbleInk([target, neighbor], _scribble(_region));
      expect(result.changed, isTrue);
      expect(_painted(result.objects, const Offset(50, 50)), isFalse);
      expect(_painted(result.objects, const Offset(12, 50)), isTrue);
      expect(_painted(result.objects, const Offset(88, 50)), isTrue);
      expect(result.objects.any((o) => identical(o, neighbor)), isTrue);
      for (final fragment in result.objects.where((o) => o.id != neighbor.id)) {
        for (final p in _pageSamples(fragment)) {
          expect(p.dx <= 20.000001 || p.dx >= 79.999999, isTrue);
        }
      }
    },
  );

  test(
    'center inside but coverage below existing ownership floor is retained',
    () {
      final object = _stroke('synthetic-sparse', const [
        Offset(0, 0),
        Offset(100, 0),
        Offset(100, 100),
        Offset(0, 100),
        Offset(0, 0),
        Offset(100, 100),
      ]);
      final result = eraseScribbleInk([object], _scribble(_region));
      expect(result.changed, isFalse);
      expect(identical(result.objects.single, object), isTrue);
    },
  );

  test('boundary touch with outside center remains unchanged', () {
    final neighbor = _stroke('synthetic-boundary', [
      const Offset(79, -30),
      const Offset(79, 40),
    ]);
    final result = eraseScribbleInk([neighbor], _scribble(_region));
    expect(result.changed, isFalse);
    expect(identical(result.objects.single, neighbor), isTrue);
  });

  test(
    'filled scribble hull erases interior ink missed by every pointer segment',
    () {
      final objects = [
        ..._crossGlyph('inside'),
        _stroke('dot', [const Offset(60, 60)]),
      ];
      final path = _scribble(_region);
      // Establish that this fixture cannot be satisfied by the old swept
      // eight-pixel eraser following only the actual gesture trace.
      for (final object in objects) {
        for (final point in _pageSamples(object)) {
          for (var i = 1; i < path.length; i++) {
            expect(
              distanceToSegment(point, path[i - 1], path[i]),
              greaterThan(8),
            );
          }
        }
      }
      final result = eraseScribbleInk(objects, path);
      expect(result.changed, isTrue);
      expect(result.objects, isEmpty);
      expect(result.affectedStrokes, 3);
    },
  );

  test(
    'a neighboring vertical stroke outside the hull has no eight-pixel halo',
    () {
      final outside = _stroke('neighbor', [
        const Offset(86, 30),
        const Offset(86, 70),
      ]);
      final objects = [..._crossGlyph('inside'), outside];
      expect(_painted([outside], const Offset(86, 50)), isTrue);
      final result = eraseScribbleInk(objects, _scribble(_region));
      expect(result.objects, [outside]);
      expect(identical(result.objects.single, outside), isTrue);
      expect(result.affectedStrokes, 2);
    },
  );

  test(
    'overlapping bounding boxes do not connect an inner dash to an outer arch',
    () {
      final arch = _stroke('outer-arch', const [
        Offset(10, 90),
        Offset(10, 10),
        Offset(90, 10),
        Offset(90, 90),
      ]);
      final dash = _stroke('inner-dash', const [
        Offset(44, 55),
        Offset(56, 55),
      ]);
      const region = Rect.fromLTRB(38, 35, 62, 75);
      expect(objectBounds(arch).overlaps(region), isTrue);
      expect(objectBounds(arch).contains(objectBounds(dash).center), isTrue);
      expect(_painted([arch], const Offset(50, 55)), isFalse);
      final result = eraseScribbleInk([arch, dash], _scribble(region));
      expect(result.changed, isTrue);
      expect(result.objects, [arch]);
      expect(identical(result.objects.single, arch), isTrue);
    },
  );

  test('sharing a user group never spreads scribble deletion to a distant character', () {
    final target = _stroke('target', const [
      Offset(35, 50),
      Offset(65, 50),
    ], groupId: 'user-group');
    final remote = _stroke('remote', const [
      Offset(140, 35),
      Offset(140, 65),
    ], groupId: 'user-group');
    final result = eraseScribbleInk([target, remote], _scribble(_region));
    expect(result.objects, [remote]);
    expect(identical(result.objects.single, remote), isTrue);
  });

  test(
    'a small overlap preserves every stroke of the neighboring connected glyph',
    () {
      final target = _crossGlyph('target');
      final neighbor = [
        _stroke('neighbor-bar', const [Offset(78, 54), Offset(125, 54)]),
        _stroke('neighbor-stem', const [Offset(108, 30), Offset(108, 80)]),
        _stroke('neighbor-leg', const [Offset(108, 54), Offset(135, 85)]),
      ];
      final result = eraseScribbleInk([
        ...target,
        ...neighbor,
      ], _scribble(_region));
      expect(result.changed, isTrue);
      expect(result.objects, neighbor);
      for (var i = 0; i < neighbor.length; i++) {
        expect(identical(result.objects[i], neighbor[i]), isTrue);
      }
      expect(
        _painted(result.objects, const Offset(79, 54)),
        isTrue,
        reason:
            'Even the tiny touched tip belongs to the preserved outside glyph.',
      );
    },
  );

  test('visible nib overlap connects strokes even when their centerlines do not meet', () {
    final tip = _stroke('tip', const [
      Offset(68, 50),
      Offset(77, 50),
    ], width: 6);
    final bar = _stroke('bar', const [
      Offset(82, 50),
      Offset(140, 50),
    ], width: 6);
    final stem = _stroke('stem', const [
      Offset(115, 20),
      Offset(115, 90),
    ], width: 6);
    final target = _stroke('target-dot', [const Offset(45, 45)]);
    // The centerlines have a five-pixel gap, but their six-pixel nibs overlap.
    // The short inside tip therefore belongs to the mostly outside character.
    expect(
      segmentsIntersect(
        const Offset(68, 50),
        const Offset(77, 50),
        const Offset(82, 50),
        const Offset(140, 50),
      ),
      isFalse,
    );
    // Probe a pixel center inside both round caps, away from their horizontal
    // conic seam where page/local floating-point cancellation can hit -0.0.
    expect(_painted([tip], const Offset(79.5, 50.5)), isTrue);
    expect(_painted([bar], const Offset(79.5, 50.5)), isTrue);
    final result = eraseScribbleInk([
      tip,
      target,
      bar,
      stem,
    ], _scribble(_region));
    expect(result.objects, [tip, bar, stem]);
    expect(result.affectedStrokes, 1);
  });

  test('connectivity outside the hull still protects the inside tip of a neighboring glyph', () {
    final tip = _stroke('inside-tip', const [
      Offset(68, 50),
      Offset(80, 50),
    ], width: 6);
    final bar = _stroke('outside-bar', const [
      Offset(85, 50),
      Offset(140, 50),
    ], width: 6);
    final stem = _stroke('outside-stem', const [
      Offset(115, 20),
      Offset(115, 90),
    ], width: 6);
    final target = _stroke('inside-target', [const Offset(45, 45)]);
    expect(objectBounds(bar).overlaps(_region), isFalse);
    expect(objectBounds(stem).overlaps(_region), isFalse);
    expect(_painted([tip], const Offset(82.5, 50.5)), isTrue);
    expect(_painted([bar], const Offset(82.5, 50.5)), isTrue);
    final objects = [tip, target, bar, stem];
    for (final index in [null, SpatialIndex()..rebuild(objects)]) {
      final result = eraseScribbleInk(
        objects,
        _scribble(_region),
        index: index,
      );
      expect(
        result.objects,
        [tip, bar, stem],
        reason: 'A connected neighboring character must be evaluated beyond the hull broad phase.',
      );
      expect(result.affectedStrokes, 1);
    }
  });

  test(
    'a long connected row is clipped locally while both remote ends survive',
    () {
      final line = _stroke('continuous-row', const [
        Offset(-100, 50),
        Offset(350, 50),
      ]);
      final original = jsonEncode(line.toJson());
      final result = eraseScribbleInk([line], _scribble(_region));
      expect(result.changed, isTrue);
      expect(result.objects, hasLength(2));
      expect(result.affectedStrokes, 1);
      for (final point in const [
        Offset(-80, 50),
        Offset(16, 50),
        Offset(84, 50),
        Offset(300, 50),
      ]) {
        expect(
          _painted(result.objects, point),
          isTrue,
          reason: 'Outside point $point was lost.',
        );
      }
      for (final point in const [
        Offset(25, 50),
        Offset(50, 50),
        Offset(75, 50),
      ]) {
        expect(
          _painted(result.objects, point),
          isFalse,
          reason: 'Inside point $point survived.',
        );
      }
      expect(
        (_pageSamples(result.objects.first).first - const Offset(-100, 50))
            .distance,
        lessThan(1e-8),
      );
      expect(
        (_pageSamples(result.objects.last).last - const Offset(350, 50))
            .distance,
        lessThan(1e-8),
      );
      for (final fragment in result.objects) {
        expect(fragment.brush, line.brush);
        expect(fragment.strokeWidth, line.strokeWidth);
        expect(fragment.opacity, line.opacity);
        expect(fragment.color, line.color);
        expect(fragment.pressureEnabled, line.pressureEnabled);
        expect(fragment.speedEnabled, line.speedEnabled);
        expect(fragment.tiltEnabled, line.tiltEnabled);
      }
      expect(
        jsonEncode(line.toJson()),
        original,
        reason: 'Source samples must stay available for undo.',
      );
    },
  );

  test('a rotated and nonuniformly scaled curve is erased at its displayed position', () {
    final curve =
        _stroke('transformed', const [
          Offset(20, 20),
          Offset(80, 20),
          Offset(80, 80),
        ]).copyWith(
          position: const Offset(220, 140),
          rotation: math.pi / 5,
          scaleX: 1.8,
          scaleY: .6,
        );
    final remote = _stroke('untransformed-neighbor', const [
      Offset(20, 20),
      Offset(80, 20),
      Offset(80, 80),
    ]);
    final region = boundsOfPoints(_pageSamples(curve)).inflate(5);
    final result = eraseScribbleInk([remote, curve], _scribble(region));
    expect(result.objects, [remote]);
    expect(identical(result.objects.single, remote), isTrue);
  });

  test('local clipping of a transformed long curve preserves its distant display endpoints', () {
    final curve = _stroke('curved-row', const [
      Offset(-300, 0),
      Offset(0, -80),
      Offset(300, 0),
      Offset(600, 60),
    ]).copyWith(rotation: .4, scaleX: 1.2, scaleY: .7);
    final displayed = _pageSamples(curve);
    final middle = displayed[displayed.length ~/ 2];
    expect(_painted([curve], middle), isTrue);
    final result = eraseScribbleInk([
      curve,
    ], _scribble(Rect.fromCircle(center: middle, radius: 20)));
    expect(result.changed, isTrue);
    expect(result.objects.length, greaterThanOrEqualTo(2));
    expect(_painted(result.objects, middle), isFalse);
    expect(_painted(result.objects, displayed.first), isTrue);
    expect(_painted(result.objects, displayed.last), isTrue);
    expect(
      (_pageSamples(result.objects.first).first - displayed.first).distance,
      lessThan(1e-8),
    );
    expect(
      (_pageSamples(result.objects.last).last - displayed.last).distance,
      lessThan(1e-8),
    );
  });

  test('locked ink, text, images and vector shapes remain intact inside the region', () {
    final protected = [
      _stroke('locked', const [Offset(30, 40), Offset(70, 40)], locked: true),
      NoteObject(
        id: 'text',
        type: ObjectType.text,
        position: const Offset(30, 30),
        width: 30,
        height: 30,
        text: '保留',
      ),
      NoteObject(
        id: 'image',
        type: ObjectType.image,
        position: const Offset(30, 30),
        width: 30,
        height: 30,
        assetId: 'original',
        crop: const Rect.fromLTWH(.2, .1, .5, .6),
      ),
      NoteObject(
        id: 'shape',
        type: ObjectType.shape,
        position: const Offset(30, 30),
        width: 30,
        height: 30,
        shape: ShapeKind.rectangle,
        fillColor: 0xff123456,
      ),
    ];
    final result = eraseScribbleInk([
      ...protected,
      ..._crossGlyph('ink'),
    ], _scribble(_region));
    expect(result.objects, protected);
    expect(result.affectedStrokes, 2);
    for (var i = 0; i < protected.length; i++) {
      expect(identical(result.objects[i], protected[i]), isTrue);
    }
  });

  test(
    'empty, nonfinite, repeated and collinear gestures are conservative no-ops',
    () {
      final original = _crossGlyph('ink');
      final invalid = <List<Offset>>[
        [],
        [const Offset(50, 50)],
        List.filled(20, const Offset(50, 50)),
        const [Offset(10, 50), Offset(90, 50), Offset(20, 50), Offset(80, 50)],
        const [
          Offset(50, 50),
          Offset(50.000000000001, 50),
          Offset(50, 50.000000000001),
        ],
        [..._scribble(_region), const Offset(double.nan, 40)],
        [const Offset(double.infinity, 40), ..._scribble(_region)],
      ];
      for (final path in invalid) {
        final result = eraseScribbleInk(original, path);
        expect(
          result.changed,
          isFalse,
          reason: 'Invalid gesture $path modified ink.',
        );
        expect(result.affectedStrokes, 0);
        expect(result.objects, original);
        for (var i = 0; i < original.length; i++) {
          expect(identical(result.objects[i], original[i]), isTrue);
        }
      }
    },
  );

  test(
    'spatial-index pruning and object order preserve the same visible result',
    () {
      final objects = [
        ..._crossGlyph('target'),
        _stroke('neighbor-bar', const [Offset(78, 54), Offset(125, 54)]),
        _stroke('neighbor-stem', const [Offset(108, 30), Offset(108, 80)]),
        _stroke('long-row', const [Offset(-100, 72), Offset(350, 72)]),
        for (var i = 0; i < 80; i++)
          _stroke('distant-$i', [
            Offset(500 + i * 10, 200),
            Offset(500 + i * 10, 230),
          ]),
      ];
      final path = _scribble(_region);
      final exhaustive = eraseScribbleInk(objects, path);
      expect(exhaustive.changed, isTrue);
      final index = SpatialIndex()..rebuild(objects);
      final indexed = eraseScribbleInk(objects, path, index: index);
      expect(indexed.affectedStrokes, exhaustive.affectedStrokes);
      expect(_geometry(indexed.objects), _geometry(exhaustive.objects));
      final reversed = objects.reversed.toList();
      final backwards = eraseScribbleInk(
        reversed,
        path,
        index: SpatialIndex()..rebuild(reversed),
      );
      expect(backwards.affectedStrokes, exhaustive.affectedStrokes);
      expect(_geometry(backwards.objects), _geometry(exhaustive.objects));
    },
  );

  test('one scribble is one history command and undo restores raw samples and selection', () {
    final objects = [
      _stroke('continuous-row', const [Offset(-100, 50), Offset(350, 50)]),
      _stroke('inside-dot', [const Offset(50, 30)]),
    ];
    var saves = 0;
    final editor = _editor(objects, onChanged: (_) => saves++);
    addTearDown(editor.dispose);
    editor.selectIds(objects.map((object) => object.id));
    final original = editor.notebook;
    final originalSamples = jsonEncode(
      objects.map((object) => object.toJson()).toList(),
    );
    editor.eraseScribble(_scribble(_region));
    expect(editor.undoCount, 1);
    expect(saves, 1);
    expect(_painted(editor.page.objects, const Offset(50, 50)), isFalse);
    expect(_painted(editor.page.objects, const Offset(-80, 50)), isTrue);
    final after = jsonEncode(
      editor.page.objects.map((object) => object.toJson()).toList(),
    );
    editor.undo();
    expect(editor.undoCount, 0);
    expect(editor.canRedo, isTrue);
    expect(identical(editor.notebook, original), isTrue);
    expect(editor.page.objects, objects);
    expect(editor.selection, {'continuous-row', 'inside-dot'});
    expect(
      jsonEncode(editor.page.objects.map((object) => object.toJson()).toList()),
      originalSamples,
    );
    for (var i = 0; i < objects.length; i++) {
      expect(identical(editor.page.objects[i], objects[i]), isTrue);
    }
    // A rejected gesture must not consume the redo branch or create a save.
    editor.eraseScribble([const Offset(double.nan, 50)]);
    expect(editor.canRedo, isTrue);
    expect(editor.undoCount, 0);
    expect(saves, 2);
    editor.redo();
    expect(editor.undoCount, 1);
    expect(saves, 3);
    expect(
      jsonEncode(editor.page.objects.map((object) => object.toJson()).toList()),
      after,
    );
  });

  test(
    'a cross-page scribble commits once and undo restores both original pages',
    () {
      final firstInk = _crossGlyph('first');
      final secondInk = _crossGlyph('second', offset: const Offset(0, 100));
      final outside = _stroke('outside', const [
        Offset(86, 30),
        Offset(86, 70),
      ]);
      final locked = _stroke('locked-second', const [
        Offset(30, 140),
        Offset(70, 140),
      ], locked: true);
      final beforePages = [
        NotePage(id: 'first-page', objects: [...firstInk, outside]),
        NotePage(id: 'second-page', objects: [...secondInk, locked]),
      ];
      var saves = 0;
      final editor = EditorController(
        Notebook(
          id: 'two-pages',
          title: 'Cross-page geometry',
          pages: beforePages,
        ),
        onChanged: (_) => saves++,
      );
      addTearDown(editor.dispose);
      editor.setPage(1);
      editor.selectIds(secondInk.map((object) => object.id));
      final before = editor.notebook;
      // Cross the ink to activate erasing; a perimeter alone is a lasso.
      final sweep = [..._scribble(_region), _region.bottomRight];
      editor.eraseScribbleAcrossPages({
        0: [sweep],
        1: [
          [for (final point in sweep) point + const Offset(0, 100)],
        ],
      });
      expect(editor.undoCount, 1);
      expect(saves, 1);
      expect(editor.pageIndex, 1);
      expect(editor.notebook.pages[0].objects, [outside]);
      expect(editor.notebook.pages[1].objects, [locked]);
      expect(editor.notebook.pages.map((page) => page.id), [
        'first-page',
        'second-page',
      ]);
      editor.undo();
      expect(editor.undoCount, 0);
      expect(editor.pageIndex, 1);
      expect(identical(editor.notebook, before), isTrue);
      expect(editor.selection, {'second-horizontal', 'second-vertical'});
      for (var pageIndex = 0; pageIndex < beforePages.length; pageIndex++) {
        final restored = editor.notebook.pages[pageIndex];
        expect(identical(restored, beforePages[pageIndex]), isTrue);
        for (var i = 0; i < restored.objects.length; i++) {
          expect(
            identical(restored.objects[i], beforePages[pageIndex].objects[i]),
            isTrue,
          );
        }
      }
      editor.redo();
      expect(editor.undoCount, 1);
      expect(saves, 3);
      expect(editor.notebook.pages[0].objects, [outside]);
      expect(editor.notebook.pages[1].objects, [locked]);
    },
  );
}

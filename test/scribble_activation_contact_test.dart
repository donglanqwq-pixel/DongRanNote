import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';

NoteObject line(String id, List<Offset> points) => createInkStroke(
  [
    for (final (i, point) in points.indexed)
      InkPoint(point.dx, point.dy, time: i * 10),
  ],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    smoothing: 0,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
  ),
  id: id,
);

const clip = Rect.fromLTWH(0, 0, 200, 200);
bool contact(List<NoteObject> objects, List<List<Offset>> parts) =>
    hasScribbleInkContact([
      ScribbleContactPage(clip: clip, fragments: parts, objects: objects),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final target = line('target', const [Offset(80, 90), Offset(120, 110)]);
  const wrap = [
    Offset(50, 50),
    Offset(150, 50),
    Offset(150, 150),
    Offset(50, 150),
    Offset(50, 50),
  ];
  const crossing = [Offset(40, 100), Offset(160, 100)];

  test('bounding box or enclosing hull alone cannot activate deletion', () {
    expect(objectBounds(target).overlaps(boundsOfPoints(wrap)), true);
    expect(contact([target], [wrap]), false);
    expect(contact([], [wrap]), false);
  });
  test('actual segment contact and an isolated small target suffice', () {
    expect(contact([target], [crossing]), true);
    final dot = line('dot', const [Offset(100, 100)]);
    expect(contact([dot], [crossing]), true);
    expect(
      contact(
        [dot],
        [
          const [Offset(40, 102), Offset(160, 102)],
        ],
      ),
      false,
    );
  });
  test('hidden, locked and non-ink targets do not activate', () {
    for (final object in [
      target.copyWith(locked: true),
      target.copyWith(opacity: 0),
      target.copyWith(color: 0x00000000),
      NoteObject(
        id: 'text',
        type: ObjectType.text,
        position: const Offset(80, 80),
        width: 40,
        height: 40,
        text: 'x',
      ),
    ]) {
      expect(contact([object], [crossing]), false);
    }
  });
  test('separate fragments never create a synthetic contact segment', () {
    expect(
      contact(
        [target],
        [
          const [Offset(40, 100), Offset(60, 100)],
          const [Offset(140, 100), Offset(160, 100)],
        ],
      ),
      false,
    );
  });
  test('page clipping rejects off-paper contact', () {
    final outside = line('outside', const [Offset(-20, 70), Offset(-20, 130)]);
    expect(
      contact(
        [outside],
        [
          const [Offset(-30, 100), Offset(-10, 100)],
        ],
      ),
      false,
    );
  });
  test('visible nib crossing the paper edge remains a contact target', () {
    final edge = line('edge', const [Offset(-.5, 90), Offset(-.5, 110)]);
    expect(
      contact(
        [edge],
        [
          const [Offset(.25, 90), Offset(.25, 110)],
        ],
      ),
      true,
    );
    expect(
      contact(
        [edge],
        [
          const [Offset(-.25, 90), Offset(-.25, 110)],
        ],
      ),
      false,
    );
  });
  test(
    'rotated mirrored targets use the same object transform as rendering',
    () {
      final transformed = target.copyWith(
        rotation: math.pi / 3,
        scaleX: -2,
        scaleY: .5,
      );
      final midpoint = objectToPage(
        transformed,
        Offset.lerp(
          transformed.points.first.offset,
          transformed.points.last.offset,
          .5,
        )!,
      );
      expect(
        contact(
          [transformed],
          [
            [midpoint - const Offset(12, 0), midpoint + const Offset(12, 0)],
          ],
        ),
        true,
      );
    },
  );
  test('budget exhaustion cannot authorize an uncertain erase', () {
    expect(
      hasScribbleInkContact([
        ScribbleContactPage(
          clip: clip,
          fragments: [crossing],
          objects: [target],
        ),
      ], maxWork: 0),
      false,
    );
  });
  test('controller keeps contact deletion and its single undo transaction', () {
    final controller = EditorController(
      Notebook(
        id: 'contact-positive',
        title: '',
        pages: [
          NotePage(id: 'page', width: 200, height: 200, objects: [target]),
        ],
      ),
      automaticBlankPages: 0,
    );
    addTearDown(controller.dispose);
    final sweep = [
      for (var i = 0; i < 10; i++) Offset(i.isEven ? 40 : 160, 60 + i * 10.0),
    ];
    expect(controller.eraseScribble(sweep), true);
    expect(controller.undoCount, 1);
    controller.undo();
    expect(controller.page.objects, [same(target)]);
    controller.redo();
    expect(controller.page.objects, isNot([same(target)]));
  });
  test('controller retains an enclosing gesture without modifying history', () {
    final controller = EditorController(
      Notebook(
        id: 'contact',
        title: '',
        pages: [
          NotePage(id: 'page', width: 200, height: 200, objects: [target]),
        ],
      ),
      automaticBlankPages: 0,
    );
    addTearDown(controller.dispose);
    expect(controller.eraseScribble(wrap), false);
    expect(controller.page.objects, [same(target)]);
    expect(controller.undoCount, 0);
    expect(
      controller.eraseScribbleAcrossPages({
        0: [wrap],
      }),
      false,
    );
    expect(controller.undoCount, 0);
  });
  test('cross-page controller requires real contact, without joining gaps', () {
    final controller = EditorController(
      Notebook(
        id: 'pages',
        title: '',
        pages: [
          NotePage(id: 'first', width: 200, height: 200, objects: [target]),
          NotePage(
            id: 'second',
            width: 200,
            height: 200,
            objects: [target.copyWith(id: 'next')],
          ),
        ],
      ),
      automaticBlankPages: 0,
    );
    addTearDown(controller.dispose);
    expect(
      controller.eraseScribbleAcrossPages({
        0: [wrap],
        1: [wrap],
      }),
      false,
    );
    expect(controller.notebook.pages.every((p) => p.objects.length == 1), true);
    expect(controller.undoCount, 0);
  });
}

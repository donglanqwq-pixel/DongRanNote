import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _line(String id, List<Offset> points) => createInkStroke(
  [for (final p in points) InkPoint(p.dx, p.dy)],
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
  final model = ScribbleEraseRecognizer.load(
    File('assets/models/model_config.json').readAsStringSync(),
  );
  final regular = [
    for (var i = 0; i <= 16; i++)
      Offset(100 + i.toDouble(), i.isEven ? 100 : 116),
  ];
  final steps = <double>[
    0.0,
    .3,
    2,
    2.3,
    5,
    5.2,
    5.6,
    7.5,
    8,
    8.2,
    11,
    12,
    12.2,
    13,
    13.2,
    15.8,
    16,
  ];
  final irregular = [
    for (var i = 0; i < steps.length; i++)
      Offset(100 + steps[i], i.isEven ? 100 : 116),
  ];
  final objects = [
    _line('target', const [Offset(103, 108), Offset(113, 108)]),
    _line('neighbor', const [Offset(120, 108), Offset(130, 108)]),
  ];
  bool contact(List<Offset> path, Offset axis, List<NoteObject> ink) =>
      hasOpposingScribbleInkContact([
        ScribbleContactPage(
          clip: const Rect.fromLTWH(0, 0, 500, 500),
          fragments: [path],
          objects: ink,
        ),
      ], axis);
  test(
    'small irregular overlapping sweeps erase target and preserve neighbor',
    () {
      final result = model.classify(
        irregular,
        hasOpposingInkContact: (axis) => contact(irregular, axis, objects),
      );
      expect(result.isErase, isTrue);
      final after = eraseScribbleInk(objects, irregular);
      expect(after.aborted, isFalse);
      expect(after.objects.map((o) => o.id), ['neighbor']);
      expect(
        model.classify(irregular, hasOpposingInkContact: (_) => false).isErase,
        isFalse,
      );
      expect(
        model
            .classify(
              irregular,
              sensitivity: ScribbleSensitivity.conservative,
              hasOpposingInkContact: (axis) =>
                  contact(irregular, axis, objects),
            )
            .isErase,
        isFalse,
      );
      expect(
        model
            .classify(
              irregular,
              hasOpposingInkContact: (axis) => contact(
                irregular,
                axis,
                objects.map((o) => o.copyWith(locked: true)).toList(),
              ),
            )
            .isErase,
        isFalse,
      );
    },
  );
  test('regular small advancing hatching does not use the new route', () {
    expect(
      model
          .classify(
            regular,
            hasOpposingInkContact: (axis) => contact(regular, axis, objects),
          )
          .isErase,
      isFalse,
    );
    expect(
      extractCoherentScribbleSweep(regular, extractScribbleFeatures(regular)!),
      isNull,
    );
  });
  test(
    'micro sweep requires irregular motion and real opposing ink contact',
    () {
      const origin = Offset(100, 100);
      List<Offset> scale(List<Offset> points, double factor) => [
        for (final p in points) origin + (p - origin) * factor,
      ];
      final micro = scale(irregular, .48);
      final ink = [
        _line('target', scale(const [Offset(103, 108), Offset(113, 108)], .48)),
        _line(
          'neighbor',
          scale(const [Offset(120, 108), Offset(130, 108)], .48),
        ),
      ];
      ScribbleResult classify(List<Offset> path) => model.classify(
        path,
        hasOpposingInkContact: (axis) => contact(path, axis, ink),
      );
      expect(
        extractScribbleFeatures(micro)!.extent,
        inInclusiveRange(10, 11.99),
      );
      expect(classify(micro).reason, scribbleContextRoute);
      expect(eraseScribbleInk(ink, micro).objects.map((o) => o.id), [
        'neighbor',
      ]);
      expect(classify(scale(regular, .48)).isErase, isFalse);
      expect(classify(scale(irregular, .39)).isErase, isFalse);
      expect(model.classify(micro).isErase, isFalse);
    },
  );
  test(
    'small regularity distinction survives rotation and collinear resampling',
    () {
      for (final angle in [0.0, .7, math.pi / 2]) {
        List<Offset> rotate(List<Offset> input) => [
          for (final p in input)
            Offset(
              p.dx * math.cos(angle) - p.dy * math.sin(angle),
              p.dx * math.sin(angle) + p.dy * math.cos(angle),
            ),
        ];
        List<Offset> densify(List<Offset> input) => [
          for (var i = 1; i < input.length; i++)
            for (var k = 0; k < 7; k++)
              Offset.lerp(input[i - 1], input[i], k / 7)!,
          input.last,
        ];
        for (final dense in [false, true]) {
          final a = rotate(dense ? densify(regular) : regular),
              b = rotate(dense ? densify(irregular) : irregular);
          expect(
            extractCoherentScribbleSweep(a, extractScribbleFeatures(a)!),
            isNull,
          );
          expect(
            extractCoherentScribbleSweep(b, extractScribbleFeatures(b)!),
            isNotNull,
          );
        }
      }
    },
  );
  test(
    'flat turnaround platforms stay regular across transforms and sampling',
    () {
      final path = [
        for (var i = 0; i < 17; i++) ...[
          Offset(i * 1.05, i.isEven ? 0 : 16),
          Offset(i * 1.05, i.isEven ? 16 : 0),
        ],
      ];
      for (final angle in [0.0, .1, .7, math.pi / 2]) {
        for (final divisions in [1, 7]) {
          for (final shift in [Offset.zero, const Offset(100, 100)]) {
            Offset transform(Offset p) =>
                Offset(
                  p.dx * math.cos(angle) - p.dy * math.sin(angle),
                  p.dx * math.sin(angle) + p.dy * math.cos(angle),
                ) +
                shift;
            final points = [
              for (var i = 1; i < path.length; i++)
                for (var j = 0; j < divisions; j++)
                  transform(Offset.lerp(path[i - 1], path[i], j / divisions)!),
              transform(path.last),
            ];
            final center = transform(const Offset(8, 8));
            final dot = _line('dot', [center]);
            final result = model.classify(
              points,
              hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([
                ScribbleContactPage(
                  clip: const Rect.fromLTWH(-100, -100, 500, 500),
                  fragments: [points],
                  objects: [dot],
                ),
              ], axis),
            );
            expect(
              result.isErase,
              isFalse,
              reason: 'angle=$angle divisions=$divisions shift=$shift',
            );
          }
        }
      }
    },
  );
}

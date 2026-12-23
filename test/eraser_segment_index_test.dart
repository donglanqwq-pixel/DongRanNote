import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/eraser_segment_index.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'support/erase_reference.dart' as old;

List<int> exhaustive(List<Offset> path, Rect region) => [
  for (var i = 0; i < path.length; i++)
    if (region.overlaps(Rect.fromPoints(
        path[i], path[math.min(i + 1, path.length - 1)])
        .inflate(0.0001))) i,
];

void main() {
  test('long indexed eraser preserves exact reference clipping', () {
    final random = math.Random(637);
    for (var trial = 0; trial < 12; trial++) {
      final object = createInkStroke([
        for (var i = 0; i < 60; i++)
          InkPoint(i.toDouble(), math.sin(i * 0.3) * 10,
              pressure: 0.3 + (i % 6) * 0.1, time: i.toDouble()),
      ], const BrushPreset(), id: 'source').copyWith(
        rotation: trial * 0.2,
        scaleX: trial.isEven ? -1.4 : 1.2,
        scaleY: 0.7,
        locked: trial == 0,
      );
      final path = List.generate(100, (_) => Offset(
          random.nextDouble() * 100 - 20,
          random.nextDouble() * 60 - 30));
      for (final whole in [false, true]) {
        final actual = eraseInkObjects([object], path,
            radius: 0.5, wholeStroke: whole);
        final expected = old.eraseReference([object], path,
            radius: 0.5, wholeStroke: whole);
        expect(actual.changed, expected.changed);
        expect(actual.affectedStrokes, expected.affectedStrokes);
        expect([for (final o in actual.objects) o.toJson()..remove('id')],
            [for (final o in expected.objects) o.toJson()..remove('id')]);
      }
    }
  });

  test('non-finite path falls back to the exact scan predicate', () {
    final path = [
      for (var i = 0; i < 40; i++) Offset(i.toDouble(), 0),
      const Offset(double.infinity, 0),
      const Offset(double.nan, 0),
    ];
    final region = const Rect.fromLTWH(10, -1, 1, 2);
    expect(EraserSegmentIndex(path).query(region), exhaustive(path, region));
  });
  test('broad phase exactly matches scan including original ordinal order', () {
    final random = math.Random(534);
    for (final count in [0, 1, 2, 31, 32, 100, 1000]) {
      final path = List.generate(count, (_) => Offset(
          random.nextDouble() * 400 - 200,
          random.nextDouble() * 400 - 200));
      final index = EraserSegmentIndex(path);
      for (var i = 0; i < 100; i++) {
        final region = Rect.fromLTWH(random.nextDouble() * 500 - 250,
            random.nextDouble() * 500 - 250,
            random.nextDouble() * 50, random.nextDouble() * 50);
        expect(index.query(region), exhaustive(path, region));
      }
    }
  });

  test('degenerate points, negative coordinates, strict tangent and broad query', () {
    final path = [
      for (var i = 0; i < 100; i++) Offset(-100 + i.toDouble(), 0),
      const Offset(-1, 0), const Offset(-1, 0),
    ];
    final index = EraserSegmentIndex(path);
    for (final region in [
      const Rect.fromLTRB(-2, -1, 0, 1),
      const Rect.fromLTRB(-100.0001, 0.0001, 0, 1),
      const Rect.fromLTRB(-100.0001, -1, 0, -0.0001),
      const Rect.fromLTRB(-1000, -1000, 1000, 1000),
      const Rect.fromLTRB(0, 0, 0, 0),
    ]) {
      expect(index.query(region), exhaustive(path, region));
    }
  });

  test('huge finite degenerate boxes do not bypass strict overlap', () {
    final path = List.filled(40, const Offset(1e100, 1e100));
    final index = EraserSegmentIndex(path);
    for (final region in [
      const Rect.fromLTRB(1e100, 1e100, 1e100, 1e100),
      const Rect.fromLTRB(0, 0, 2e100, 2e100),
      const Rect.fromLTRB(0, 0, 1e100, 1e100),
    ]) {
      expect(index.query(region), exhaustive(path, region));
    }
  });

  test('dense budget fallback preserves ordinals', () {
    final path = [
      for (var i = 0; i < 1000; i++)
        Offset(i.isEven ? -100 : 100, i.toDouble() % 11),
    ];
    final region = const Rect.fromLTRB(-1, 0, 1, 10);
    expect(EraserSegmentIndex(path).query(region), exhaustive(path, region));
  });

  test('long spatially separated path yields only nearby segments', () {
    final path = List.generate(10000, (i) => Offset(i * 10.0, 0));
    final region = const Rect.fromLTWH(500, -1, 1, 2);
    final selected = EraserSegmentIndex(path).query(region);
    expect(selected, exhaustive(path, region));
    expect(selected.length, lessThan(4));
  });
}

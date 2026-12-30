import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_ink_preview.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

import 'support/ink_pixels.dart';

List<InkPoint> samples(int n) => [
  for (var i = 0; i < n; i++)
    InkPoint(
      30 + i * 2,
      65 + math.sin(i * .6) * 24,
      time: i * 8,
      pressure: .15 + (i % 8) * .1,
      tilt: (i % 7) * .2,
      orientation: i * .35,
    ),
];

Future<Uint8List> raster(InkOutlineBuilder outline) async {
  final recorder = PictureRecorder();
  paintInkOutline(Canvas(recorder), outline, outline.brush);
  final picture = recorder.endRecording();
  final image = await picture.toImage(240, 130);
  try {
    final bytes = await image.toByteData(format: ImageByteFormat.rawRgba);
    return Uint8List.fromList(bytes!.buffer.asUint8List());
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a burst builds only the visible tip, including an unread prefix',
    () async {
      const brush = BrushPreset(
        kind: BrushKind.pencil,
        width: 5,
        smoothing: .8,
      );
      final source = InkOutlineBuilder(brush);
      final direct = InkOutlineBuilder(brush);
      final points = samples(40);
      for (final point in points) {
        source.add(point);
        direct.add(point);
        direct.path;
      }
      final edges = source.geometryEdges;
      final next = source.previewContinuation();
      final expected = await raster(direct);
      expectSameRgba(
        await raster(next),
        expected,
        'pending tip on a borrowed prefix',
      );
      expectSameRgba(await raster(source), expected, 'deferred tip');
      expect(source.geometryEdges, edges + 1);
      expect(direct.geometryEdges - source.geometryEdges, points.length - 2);
    },
  );

  test(
    'provisional continuation preserves all brush geometry and alpha',
    () async {
      for (final kind in BrushKind.values) {
        for (final smoothing in [0.0, .8]) {
          final brush = BrushPreset(
            kind: kind,
            inkVersion: currentInkVersion,
            width: 12,
            opacity: .6,
            smoothing: smoothing,
          );
          final points = samples(40);
          final source = InkOutlineBuilder(brush);
          for (var count = 0; count < points.length; count++) {
            source.add(points[count]);
            if (![0, 3, 16, 31].contains(count)) continue;
            final before = await raster(source);
            final sourceEdges = source.totalGeometryEdges;
            final continuation = source.previewContinuation();
            // Reading a fresh continuation, including repeated path reads,
            // preserves the old replaceable tail until an actual move arrives.
            final sample = '$kind / smoothing $smoothing / point $count';
            expectSameRgba(await raster(continuation), before, '$sample first');
            expectSameRgba(await raster(continuation), before, '$sample again');
            final expected = InkOutlineBuilder(brush);
            for (final point in points.take(count + 5)) {
              expected.add(point);
            }
            for (final point in points.skip(count + 1).take(4)) {
              continuation.add(point);
            }
            expectSameRgba(
              await raster(continuation),
              await raster(expected),
              '$sample extended',
            );
            expectSameRgba(await raster(source), before, '$sample original');
            expect(source.totalGeometryEdges, sourceEdges);
            expect(continuation.sampleCount, expected.sampleCount);
          }
        }
      }
    },
  );

  test('legacy pencil grain continuation only regenerates the new tail', () {
    const brush = BrushPreset(
      kind: BrushKind.pencil,
      inkVersion: 1,
      width: 8,
      smoothing: .8,
    );
    final points = samples(1010);
    final source = InkGrainBuilder(brush);
    final outline = InkOutlineBuilder(brush);
    for (final point in points.take(1000)) {
      source.add(point);
      outline.add(point);
    }
    final dots = source.dots.toList();
    final grainTail = source.previewContinuation();
    final outlineTail = outline.previewContinuation();
    final expected = InkGrainBuilder(brush);
    for (final point in points) {
      expected.add(point);
    }
    for (final point in points.skip(1000)) {
      grainTail.add(point);
      outlineTail.add(point);
    }
    expect(grainTail.dots, expected.dots);
    expect(source.dots, dots);
    expect(grainTail.generatedDots, lessThan(10));
    expect(outlineTail.geometryEdges, lessThan(100));
    expect(outline.sampleCount, 1000);
    expect(outlineTail.sampleCount, 1010);
    grainTail.clear();
    outlineTail.clear();
    expect(source.dots, dots);
    expect(outline.sampleCount, 1000);
  });

  test(
    'continuation clips new tail across page gaps without changing prefix',
    () {
      final layout = ContinuousPageLayout([
        NotePage(id: 'a', width: 160, height: 120),
        NotePage(id: 'b', width: 120, height: 110),
        NotePage(id: 'c', width: 160, height: 120),
      ]);
      const brush = BrushPreset(
        kind: BrushKind.pencil,
        width: 8,
        smoothing: .8,
      );
      final points = [
        for (var i = 0; i < 60; i++)
          InkPoint(65 + math.sin(i * .4) * 50, i * 7, time: i * 8),
      ];
      final source = ContinuousInkPreview(layout, brush);
      for (var count = 0; count < points.length; count++) {
        source.add(points[count]);
        if (![0, 1, 15, 18, 36].contains(count)) continue;
        final originalCounts = [
          for (final page in source.fragments.values)
            for (final fragment in page) fragment.pointCount,
        ];
        final tail = source.previewContinuation();
        final expected = ContinuousInkPreview(layout, brush);
        for (final point in points.take(count + 15)) {
          expected.add(point);
        }
        for (final point in points.skip(count + 1).take(14)) {
          tail.add(point);
        }
        expect(tail.fragments.keys.toSet(), expected.fragments.keys.toSet());
        for (final entry in expected.fragments.entries) {
          final actual = tail.fragments[entry.key]!;
          expect(actual.length, entry.value.length);
          for (var i = 0; i < actual.length; i++) {
            final a = actual[i].last;
            final b = entry.value[i].last;
            expect(
              [a.x, a.y, a.time, a.pressure, a.tilt, a.orientation],
              [b.x, b.y, b.time, b.pressure, b.tilt, b.orientation],
            );
            expect(actual[i].pointCount, entry.value[i].pointCount);
            expect(
              actual[i].outline.path.getBounds(),
              entry.value[i].outline.path.getBounds(),
            );
            expect(actual[i].grain.dots, entry.value[i].grain.dots);
          }
        }
        expect([
          for (final page in source.fragments.values)
            for (final fragment in page) fragment.pointCount,
        ], originalCounts);
      }
    },
  );
}

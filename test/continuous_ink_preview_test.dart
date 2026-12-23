import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/continuous_ink_preview.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

ContinuousPageLayout layout() => ContinuousPageLayout([
  NotePage(id: 'a', width: 180, height: 120),
  NotePage(id: 'b', width: 140, height: 110),
  NotePage(id: 'c', width: 170, height: 130),
]);

List<InkPoint> samples(int n) => [
  for (var i = 0; i < n; i++)
    InkPoint(
      90 + math.sin(i * .39) * 110,
      160 + math.sin(i * .19) * 190,
      time: i * 8,
      pressure: .1 + (i % 9) / 10,
      tilt: (i % 12) * .12,
      orientation: i * .8,
    ),
];

void compare(ContinuousInkPreview preview, List<InkPoint> points) {
  final expected = preview.layout.splitInk(points);
  expect(preview.fragments.keys.toSet(), expected.keys.toSet());
  for (final entry in expected.entries) {
    final actual = preview.fragments[entry.key]!;
    expect(actual.length, entry.value.length);
    for (var i = 0; i < actual.length; i++) {
      final fragment = actual[i];
      final raw = entry.value[i];
      expect(fragment.pointCount, raw.length);
      expect(fragment.last.offset, raw.last.offset);
      final object = createInkStroke(raw, preview.brush);
      final dots = inkGrainDots(object).toList();
      expect(fragment.grain.dots.length, dots.length);
      for (var d = 0; d < dots.length; d++) {
        expect(
          (fragment.grain.dots[d].$1 - dots[d].$1 - object.position).distance,
          lessThan(1e-8),
        );
        expect(fragment.grain.dots[d].$2, closeTo(dots[d].$2, 1e-8));
      }
      final expectedBounds = buildInkOutline(object)
          .getBounds()
          .shift(object.position);
      final bounds = fragment.outline.path.getBounds();
      expect(bounds.left, closeTo(expectedBounds.left, 0.001));
      expect(bounds.top, closeTo(expectedBounds.top, 0.001));
      expect(bounds.right, closeTo(expectedBounds.right, 0.001));
      expect(bounds.bottom, closeTo(expectedBounds.bottom, 0.001));
    }
  }
}

Future<Uint8List> raster(
  ContinuousInkPreview preview,
  List<InkPoint> points, {
  required bool incremental,
}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()..color = const Color(0x66333333);
  final grainPaint = Paint()..color = const Color(0x14333333);
  for (var index = 0; index < preview.layout.pages.length; index++) {
    canvas.save();
    final offset = preview.layout.offsetOf(index);
    canvas.translate(offset.dx, offset.dy);
    canvas.clipRect(Offset.zero & preview.layout.pages[index].size);
    if (incremental) {
      for (final fragment
          in preview.fragments[index] ?? <ContinuousInkFragment>[]) {
        canvas.drawPath(fragment.outline.path, paint);
        for (final dot in fragment.grain.dots) {
          canvas.drawCircle(dot.$1, dot.$2, grainPaint);
        }
      }
    } else {
      for (final part
          in preview.layout.splitInk(points)[index] ?? <List<InkPoint>>[]) {
        final object = createInkStroke(part, preview.brush);
        canvas.save();
        canvas.translate(object.position.dx, object.position.dy);
        canvas.drawPath(buildInkOutline(object), paint);
        for (final dot in inkGrainDots(object)) {
          canvas.drawCircle(dot.$1, dot.$2, grainPaint);
        }
        canvas.restore();
      }
    }
    canvas.restore();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(180, 410);
  final data = await image.toByteData(format: ImageByteFormat.rawRgba);
  final result = Uint8List.fromList(data!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'inside-paper fractional and stationary Pencil samples stay one stroke',
    () {
      final doc = ContinuousPageLayout([
        NotePage(id: 'p', width: 200, height: 200),
      ]);
      const input = [
        InkPoint(100.1, 50, time: 1),
        InkPoint(.12, 50, time: 2),
        InkPoint(.12, 50, time: 3, tilt: .7, orientation: .9),
        InkPoint(14, 54, time: 4),
      ];
      final preview = ContinuousInkPreview(doc, const BrushPreset());
      for (final point in input) {
        preview.add(point);
      }
      final fragments = doc.splitInk(input)[0]!;
      expect(fragments, hasLength(1));
      expect(
        fragments.single.map((p) => p.toJson()),
        input.map((p) => p.toJson()),
      );
      expect(preview.fragments[0]!.single.pointCount, input.length);
    },
  );

  test(
    'every prefix matches batch across gaps, exits and mixed-size pages',
    () {
      for (final kind in [
        BrushKind.pencil,
        BrushKind.highlighter,
        BrushKind.brush,
      ]) {
        final preview = ContinuousInkPreview(
          layout(),
          BrushPreset(kind: kind, width: 7),
        );
        final prefix = <InkPoint>[];
        for (final point in samples(130)) {
          prefix.add(point);
          preview.add(point);
          compare(preview, prefix);
          final up = point.copyWith(time: point.time + 1);
          prefix.add(up);
          preview.add(up);
          compare(preview, prefix);
        }
      }
    },
  );
  test('stationary/boundary input and sparse jump preserve fragment rules', () {
    final preview = ContinuousInkPreview(layout(), const BrushPreset(width: 7));
    final prefix = <InkPoint>[];
    for (final p in [
      const InkPoint(0, 0),
      const InkPoint(0, 0, time: 2),
      const InkPoint(180, 120, time: 4),
      const InkPoint(180, 130, time: 6),
      const InkPoint(20, 144, time: 8),
      const InkPoint(20, 144, time: 10, pressure: .8),
      const InkPoint(100, 400, time: 12),
      const InkPoint(90, -10, time: 14),
    ]) {
      prefix.add(p);
      preview.add(p);
      compare(preview, prefix);
    }
  });
  test('completed fragments are retained and geometry work is linear', () {
    final preview = ContinuousInkPreview(
      layout(),
      const BrushPreset(kind: BrushKind.pencil, width: 7),
    );
    for (final p in samples(10000)) {
      preview.add(p);
    }
    expect(preview.clippedSegments, lessThan(20000));
    expect(preview.appendedPoints, lessThan(30000));
    final old = preview.fragments[0]!.first;
    final path = old.outline.path;
    final count = old.pointCount;
    preview.add(const InkPoint(90, 350, time: 90000));
    expect(identical(preview.fragments[0]!.first, old), isTrue);
    expect(identical(old.outline.path, path), isTrue);
    expect(old.pointCount, count);
  });
  test(
    'cross-page raster preserves appearance including translucent overlap',
    () async {
      for (final kind in [BrushKind.pencil, BrushKind.highlighter]) {
        final preview = ContinuousInkPreview(
          layout(),
          BrushPreset(kind: kind, width: 7),
        );
        final points = samples(90);
        for (final p in points) {
          preview.add(p);
        }
        final a = await raster(preview, points, incremental: true);
        final b = await raster(preview, points, incremental: false);
        var maxDifference = 0, changed = 0;
        for (var i = 0; i < a.length; i++) {
          final difference = (a[i] - b[i]).abs();
          maxDifference = math.max(maxDifference, difference);
          if (difference != 0) changed++;
        }
        // Equivalent paths in page-local vs normalized object coordinates can
        // differ at antialiased boundaries due to Skia float32 rounding.
        expect(maxDifference, lessThanOrEqualTo(3));
        expect(changed, lessThan(a.length * .005));
      }
    },
  );
}

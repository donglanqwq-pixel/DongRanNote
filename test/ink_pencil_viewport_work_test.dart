import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

import 'support/ink_pixels.dart';

const output = 'artifacts/reports/verification/pencil-refinement';

NoteObject stroke(int version, int shape) => NoteObject(
  id: 'pencil-$version-$shape',
  type: ObjectType.ink,
  brush: BrushKind.pencil,
  color: 0xff344556,
  strokeWidth: shape == 0 ? 28 : 8,
  opacity: .67,
  pressureEnabled: true,
  tiltEnabled: true,
  smoothing: .7,
  inkVersion: version,
  points: [
    for (var i = 0; i < 15; i++)
      InkPoint(
        shape == 2 && i > 7 ? 325 - (i - 7) * 38 : 35 + i * 38,
        48 + (i % 4) * 19.0,
        pressure: .3 + (i % 5) * .13,
        tilt: shape == 0 ? .3 : 1.47,
        orientation: .2 + i * .13,
        time: i * 9.0,
      ),
  ],
);

Future<Uint8List> render(
  NoteObject object,
  Rect view, {
  bool local = false,
  bool cooperative = false,
  bool live = false,
  Duration workBudget = const Duration(milliseconds: 2),
  void Function(int)? onWorkSlice,
  Rect? materialViewport,
  double viewportPadding = 2,
  double scale = 1,
  InkRenderCache? geometryCache,
  String? pageId,
  bool shareGeometry = false,
}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder)
    ..scale(scale)
    ..translate(-view.left, -view.top)
    ..clipRect(view);
  if (live) {
    final builder = InkOutlineBuilder(object.brushPreset);
    for (final point in object.points) {
      builder.add(point);
    }
    paintInkOutline(canvas, builder, builder.brush);
  } else if (cooperative) {
    await paintInkCooperatively(
      canvas,
      object,
      workBudget: workBudget,
      onWorkSlice: onWorkSlice,
      viewport: local ? materialViewport ?? view : null,
      viewportPadding: viewportPadding,
      geometryCache: geometryCache,
      pageId: pageId,
      shareGeometry: shareGeometry,
    );
  } else {
    paintInk(
      canvas,
      object,
      viewport: local ? materialViewport ?? view : null,
      viewportPadding: viewportPadding,
      geometryCache: geometryCache,
      pageId: pageId,
      shareGeometry: shareGeometry,
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (view.width * scale).ceil(),
    (view.height * scale).ceil(),
  );
  final data = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
  final bytes = Uint8List.fromList(data.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return bytes;
}

void expectLocalPixels(
  Uint8List actual,
  Uint8List expected, {
  required int version,
  required String reason,
}) {
  if (version != 3) {
    expect(actual, orderedEquals(expected), reason: reason);
    return;
  }
  // Reducing legacy v3 native Paths can change 8-bit RGB quantization by one
  // unit. Coverage/alpha must remain byte-exact. This allowance applies only
  // to local v3 material, not other versions, whole strokes or padded cores.
  expect(actual.length, expected.length, reason: reason);
  int? firstAlphaMismatch;
  var maxRgbDifference = 0;
  for (var i = 0; i < actual.length; i++) {
    final difference = (actual[i] - expected[i]).abs();
    if (i % 4 == 3) {
      if (difference != 0) firstAlphaMismatch ??= i;
    } else if (difference > maxRgbDifference) {
      maxRgbDifference = difference;
    }
  }
  expect(firstAlphaMismatch, isNull, reason: '$reason alpha byte mismatch');
  expect(
    maxRgbDifference,
    lessThanOrEqualTo(1),
    reason: '$reason RGB quantization',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('padding2 v3 pixel difference diagnostic', () async {
    final differences = <Map<String, Object>>[];
    for (final shape in [1, 2]) {
      final object = stroke(3, shape);
      for (final view in [
        const Rect.fromLTWH(20.25, 29.5, 105, 96),
        const Rect.fromLTWH(197.5, 41.25, 112, 84),
        const Rect.fromLTWH(302.75, 60.5, 94, 82),
      ]) {
        final full = await render(object, view);
        for (final cooperative in [false, true]) {
          final local = await render(
            object,
            view,
            local: true,
            cooperative: cooperative,
          );
          var channels = 0, maxRgb = 0, maxAlpha = 0;
          final pixels = <int>{};
          for (var i = 0; i < full.length; i++) {
            final delta = (full[i] - local[i]).abs();
            if (delta == 0) continue;
            channels++;
            pixels.add(i ~/ 4);
            if (i % 4 == 3) {
              if (delta > maxAlpha) maxAlpha = delta;
            } else if (delta > maxRgb) {
              maxRgb = delta;
            }
          }
          differences.add({
            'version': 3,
            'shape': shape,
            'viewport': view.toString(),
            'cooperative': cooperative,
            'viewportPadding': 2,
            'differentChannels': channels,
            'differentPixels': pixels.length,
            'maxRgbDifference': maxRgb,
            'maxAlphaDifference': maxAlpha,
          });
        }
      }
    }
    Directory(output).createSync(recursive: true);
    File('$output/padding2-v3-pixel-differences.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(differences),
    );
  });
  final evidence = <Map<String, Object>>[];
  for (final version in [3, 10]) {
    for (final shape in [0, 1, 2]) {
      test(
        'local material retains pencil pixels v$version shape$shape',
        () async {
          final object = stroke(version, shape);
          final geometryCache = InkRenderCache();
          for (final view in [
            const Rect.fromLTWH(20.25, 29.5, 105, 96),
            const Rect.fromLTWH(197.5, 41.25, 112, 84),
            const Rect.fromLTWH(302.75, 60.5, 94, 82),
          ]) {
            final full = await render(object, view);
            final local = await render(object, view, local: true);
            final cooperative = await render(
              object,
              view,
              local: true,
              cooperative: true,
            );
            expectLocalPixels(
              local,
              full,
              version: version,
              reason: 'local v$version shape$shape view$view',
            );
            expectLocalPixels(
              cooperative,
              full,
              version: version,
              reason: 'cooperative v$version shape$shape view$view',
            );
            expect(
              cooperative,
              orderedEquals(local),
              reason: 'sync/coop local v$version shape$shape',
            );
            expect(
              await render(
                object,
                view,
                local: true,
                geometryCache: geometryCache,
                pageId: 'page',
              ),
              orderedEquals(local),
            );
            expect(
              await render(
                object,
                view,
                local: true,
                cooperative: true,
                geometryCache: geometryCache,
                pageId: 'page',
              ),
              orderedEquals(local),
            );
          }
          final full = InkOutlineBuilder(object.brushPreset);
          final local = InkOutlineBuilder(
            object.brushPreset,
            viewport: const Rect.fromLTWH(197.5, 41.25, 112, 84),
          );
          for (final point in object.points) {
            full.add(point);
            local.add(point);
          }
          expect(full.paperOrigin, const Offset(35, 48));
          expect(local.paperGrainCount, lessThan(full.paperGrainCount));
          evidence.add({
            'version': version,
            'shape': shape,
            'fullGrains': full.paperGrainCount,
            'localGrains': local.paperGrainCount,
            'viewportPixelComparisons': 3,
          });
          // Also compare an entire stroke, including the replaced provisional tail.
          const whole = Rect.fromLTWH(-100, -100, 800, 400);
          expect(
            await render(object, whole, cooperative: true),
            orderedEquals(await render(object, whole)),
          );
          Directory(output).createSync(recursive: true);
          File('$output/viewport-work.json').writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert(evidence),
          );
          geometryCache.dispose();
        },
      );
    }
  }

  test('viewport preserves crossing grain rectangles and original order', () {
    const brush = BrushPreset(
      kind: BrushKind.pencil,
      width: 22,
      inkVersion: 10,
    );
    const a = InkDisplaySample(InkPoint(31, 44, pressure: .7, tilt: 1.4), 80);
    const b = InkDisplaySample(InkPoint(420, 180, pressure: .8, tilt: 1.3), 92);
    const origin = Offset(17, 23);
    const view = Rect.fromLTWH(151.17, 60.31, 89.4, 69.2);
    final all = inkPaperGrains(b, a, brush, origin).toList();
    final local = inkPaperGrains(b, a, brush, origin, viewport: view).toList();
    expect(local, orderedEquals(all.where((r) => r.overlaps(view))));
    expect(local.length, lessThan(all.length));
    expect(
      all.any((r) => r.overlaps(view) && !view.contains(r.topLeft)),
      isTrue,
    );
  });

  for (final version in [3, 10]) {
    test('fractional core keeps caller-padded material v$version', () async {
      final object = stroke(version, 2);
      const core = Rect.fromLTWH(197.375, 41.625, 111.25, 83.5);
      for (final scale in [1.0, .5]) {
        final full = await render(object, core, scale: scale);
        final padded = core.inflate(2 / scale);
        for (final cooperative in [false, true]) {
          expect(
            await render(
              object,
              core,
              local: true,
              cooperative: cooperative,
              materialViewport: padded,
              viewportPadding: 0,
              scale: scale,
            ),
            orderedEquals(full),
            reason: 'two target texels outside core, scale=$scale',
          );
        }
      }
      final builder = InkOutlineBuilder(
        object.brushPreset,
        viewport: core,
        viewportPadding: 1,
      );
      builder.add(object.points.first);
      final continued = builder.previewContinuation();
      expect(continued.viewport, core);
      expect(continued.viewportPadding, 1);
      for (final point in object.points.skip(1)) {
        continued.add(point);
      }
      final direct = InkOutlineBuilder(
        object.brushPreset,
        viewport: core,
        viewportPadding: 1,
      );
      for (final point in object.points) {
        direct.add(point);
      }
      expect(
        continued.paperGrainCount,
        direct.paperGrainCount - builder.paperGrainCount,
      );
    });
  }

  test('thin newly exposed strip only materializes intersecting grains', () {
    final object = stroke(10, 1);
    final all = InkOutlineBuilder(object.brushPreset);
    final strip = InkOutlineBuilder(
      object.brushPreset,
      viewport: const Rect.fromLTWH(197.375, 41.625, .03, 84),
      viewportPadding: 0,
    );
    final watch = Stopwatch()..start();
    for (final point in object.points) {
      all.add(point);
    }
    final fullMicros = watch.elapsedMicroseconds;
    watch.reset();
    for (final point in object.points) {
      strip.add(point);
    }
    final stripMicros = watch.elapsedMicroseconds;
    expect(strip.paperGrainCount, lessThan(all.paperGrainCount));
    Directory(output).createSync(recursive: true);
    File('$output/thin-strip-work.json').writeAsStringSync(
      jsonEncode({
        'fullGrains': all.paperGrainCount,
        'stripGrains': strip.paperGrainCount,
        'fullMicros': fullMicros,
        'stripMicros': stripMicros,
        'viewportWidth': .03,
        'viewportPadding': 0,
      }),
    );
  });

  test('one material path reuses only exactly identical accepted ellipses', () {
    const brush = BrushPreset(kind: BrushKind.pencil, width: 8, inkVersion: 10);
    const view = Rect.fromLTWH(-5, -8, 40, 16);
    final all = <Rect>[], unique = <Rect>[];
    final included = <Rect>{};
    for (var i = 1; i <= 80; i++) {
      final a = InkDisplaySample(
        InkPoint((i - 1) * .25, 0, pressure: .7, tilt: 1.4),
        80,
      );
      final b = InkDisplaySample(
        InkPoint(i * .25, 0, pressure: .7, tilt: 1.4),
        80,
      );
      all.addAll(inkPaperGrains(b, a, brush, Offset.zero, viewport: view));
      unique.addAll(
        inkPaperGrains(
          b,
          a,
          brush,
          Offset.zero,
          viewport: view,
          includedGrains: included,
        ),
      );
    }
    expect(unique, orderedEquals(all.toSet()));
    expect(unique.length, lessThan(all.length));
    Directory(output).createSync(recursive: true);
    File('$output/duplicate-ellipse-work.json').writeAsStringSync(
      jsonEncode({
        'acceptedEllipsesWithoutSet': all.length,
        'acceptedEllipsesWithSet': unique.length,
        'adjacentEdges': 80,
      }),
    );
  });

  test('static local preparation excludes replaced tails', () async {
    final object = stroke(10, 1).copyWith(
      points: [
        for (var i = 0; i < 500; i++)
          InkPoint(
            35 + i * 1.0,
            70,
            pressure: .7,
            tilt: 1.47,
            orientation: .4,
            time: i * 9.0,
          ),
      ],
    );
    const view = Rect.fromLTWH(250.375, 20, .03, 100);
    final watch = Stopwatch()..start();
    final live = InkOutlineBuilder(object.brushPreset, viewport: view);
    for (final point in object.points) {
      live.add(point);
    }
    final liveRecorder = PictureRecorder();
    paintInkOutline(Canvas(liveRecorder), live, object.brushPreset);
    liveRecorder.endRecording().dispose();
    final liveMicros = watch.elapsedMicroseconds;
    watch.reset();
    final syncRecorder = PictureRecorder();
    paintInk(Canvas(syncRecorder), object, viewport: view);
    syncRecorder.endRecording().dispose();
    final syncMicros = watch.elapsedMicroseconds;
    watch.reset();
    final coopRecorder = PictureRecorder();
    final slices = <int>[];
    await paintInkCooperatively(
      Canvas(coopRecorder),
      object,
      viewport: view,
      onWorkSlice: slices.add,
    );
    coopRecorder.endRecording().dispose();
    final coopMicros = watch.elapsedMicroseconds;
    Directory(output).createSync(recursive: true);
    File('$output/deferred-static-work.json').writeAsStringSync(
      jsonEncode({
        'rawPoints': 500,
        'liveIncludingReplacedTailGrains': live.paperGrainCount,
        'liveMicros': liveMicros,
        'deferredSyncMicros': syncMicros,
        'deferredCoopElapsedMicros': coopMicros,
        'deferredCoopWorkMicros': slices.fold<int>(0, (a, b) => a + b),
      }),
    );
  });

  test(
    'local edges outside a 500 point stroke retain only spline traversal',
    () async {
      final object = stroke(10, 1).copyWith(
        points: [
          for (var i = 0; i < 500; i++)
            InkPoint(
              35 + i * 2.0,
              70,
              pressure: .7,
              tilt: .3,
              orientation: .4,
              time: i * 9.0,
            ),
        ],
      );
      const view = Rect.fromLTWH(510.375, 20, 3.5, 100);
      final full = InkOutlineBuilder(object.brushPreset);
      final local = InkOutlineBuilder(object.brushPreset, viewport: view);
      for (final point in object.points) {
        full.add(point);
        local.add(point);
      }
      expect(local.sampleCount, full.sampleCount);
      expect(local.paperOrigin, full.paperOrigin);
      expect(local.viewportCulledEdges, greaterThan(0));
      expect(local.densityGeometryEdges, lessThan(full.densityGeometryEdges));
      final watch = Stopwatch()..start();
      final recorder = PictureRecorder();
      paintInk(Canvas(recorder), object, viewport: view);
      recorder.endRecording().dispose();
      final syncMicros = watch.elapsedMicroseconds;
      final sync = await render(object, view, local: true);
      expect(
        await render(object, view, local: true, cooperative: true),
        orderedEquals(sync),
      );
      expect(sync, orderedEquals(await render(object, view)));
      Directory(output).createSync(recursive: true);
      File('$output/edge-culling-work.json').writeAsStringSync(
        jsonEncode({
          'rawPoints': object.points.length,
          'samplesTraversed': local.sampleCount,
          'culledDisplayEdges': local.viewportCulledEdges,
          'fullDensityEdges': full.densityGeometryEdges,
          'localDensityEdges': local.densityGeometryEdges,
          'fullGrains': full.paperGrainCount,
          'localGrains': local.paperGrainCount,
          'localSyncPreparationMicros': syncMicros,
          'viewportWidth': view.width,
        }),
      );
    },
  );

  test('cooperative generation yields inside a single paper segment', () async {
    final object = stroke(10, 0).copyWith(
      strokeWidth: 240,
      points: [const InkPoint(130, 120, pressure: .8, tilt: .1)],
    );
    final recorder = PictureRecorder();
    var completed = false;
    var callbacksBeforeCompletion = 0;
    final timer = Timer.periodic(Duration.zero, (_) {
      if (!completed) callbacksBeforeCompletion++;
    });
    final watch = Stopwatch()..start();
    final slices = <int>[];
    await paintInkCooperatively(
      Canvas(recorder),
      object,
      workBudget: Duration.zero,
      onWorkSlice: slices.add,
    );
    completed = true;
    timer.cancel();
    recorder.endRecording().dispose();
    // One sample checkpoint is insufficient: later callbacks require paper work.
    expect(callbacksBeforeCompletion, greaterThan(2));
    Directory(output).createSync(recursive: true);
    File('$output/cooperative-yield.json').writeAsStringSync(
      jsonEncode({
        'callbacksBeforeCompletion': callbacksBeforeCompletion,
        'elapsedMicroseconds': watch.elapsedMicroseconds,
        'points': 1,
        'workBudgetMicroseconds': 0,
        'slices': slices.length,
        'maxSliceMicroseconds': slices.reduce((a, b) => a > b ? a : b),
      }),
    );
  });

  test('recorded lookup never generates or replaces a complete picture', () {
    final cache = InkRenderCache();
    final object = stroke(10, 0);
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    expect(cache.paintRecorded(canvas, object), isFalse);
    expect(cache.entryCount, 0);
    expect(cache.misses, 0);
    cache.paint(canvas, object, pageId: 'page');
    expect(cache.paintRecorded(canvas, object, pageId: 'other-page'), isTrue);
    expect(
      cache.paintRecorded(canvas, object.copyWith(strokeWidth: 9)),
      isFalse,
    );
    expect(cache.entryCount, 1);
    expect(cache.misses, 1);
    expect(cache.paintRecorded(canvas, object), isTrue);
    expect(cache.hits, 2);
    recorder.endRecording().dispose();
    cache.dispose();
  });

  test(
    'viewport can interrupt plain ink and historical grain between slices',
    () async {
      const view = Rect.fromLTWH(0, 0, 600, 160);
      for (final kind in [
        BrushKind.ballpoint,
        BrushKind.fountain,
        BrushKind.highlighter,
        BrushKind.pencil,
      ]) {
        final base = stroke(1, 1);
        final object = base.copyWith(
          brush: kind,
          points: [...base.points, base.points.last],
        );
        final slices = <int>[];
        final pixels = await render(
          object,
          view,
          local: true,
          cooperative: true,
          workBudget: Duration.zero,
          onWorkSlice: slices.add,
        );
        expect(slices.length, greaterThan(1), reason: kind.name);
        expect(pixels, orderedEquals(await render(object, view, local: true)));
      }
    },
  );

  test(
    'recorded strokes build the same final tip as live pointer input',
    () async {
      const view = Rect.fromLTWH(0, 0, 600, 160);
      final base = stroke(currentInkVersion, 1);
      for (final kind in BrushKind.values) {
        for (final count in [1, 2, base.points.length]) {
          final object = base.copyWith(
            brush: kind,
            points: [...base.points.take(count), base.points[count - 1]],
          );
          final live = await render(object, view, live: true);
          for (final cooperative in [false, true]) {
            final recorded = await render(
              object,
              view,
              cooperative: cooperative,
            );
            expectSameRgba(recorded, live, '$kind / $count / $cooperative');
          }
        }
      }
    },
  );

  test('normal cooperative work reports synchronous slices', () async {
    final recorder = PictureRecorder();
    final slices = <int>[];
    await paintInkCooperatively(
      Canvas(recorder),
      stroke(10, 1),
      onWorkSlice: slices.add,
    );
    expect(slices.length, greaterThan(1));
    expect(slices.every((value) => value >= 0), isTrue);
    recorder.endRecording().dispose();
    Directory(output).createSync(recursive: true);
    File('$output/cooperative-budget.json').writeAsStringSync(
      jsonEncode({
        'workBudgetMicroseconds': 2000,
        'slices': slices,
        'maxSliceMicroseconds': slices.reduce((a, b) => a > b ? a : b),
      }),
    );
  });
}

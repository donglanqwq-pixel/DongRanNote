import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';
import 'package:material_ui/material_ui.dart';

import 'canvas_pencil_history_test.dart' as f;
import 'retained_paper_paint_test.dart' show runPictures;
import 'support/test_view.dart';

// Copy this file unchanged into both trees. Run serially with the same Flutter
// engine, host and flags; these are widget-host timings, not physical pen latency.
// Two strokes warm the input path; 24 strokes provide independent down/up samples.
const _warmup = 2;
const _measured = 24;
const _moves = 12;

Offset _position(int sample) =>
    Offset(100 + sample * 6.0, 350 + math.sin(sample * .55) * 9);

Float64List _samples(int token) => Float64List.fromList([
  for (var sample = 0; sample <= _moves + 1; sample++) ...[
    _position(sample).dx * 2,
    _position(sample).dy * 2,
    token * 100000.0 + sample * 1000,
    .35 + sample % 4 * .08,
    .6,
    .2,
  ],
]);

Map<String, Object> _summary(List<int> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return {
    'n': sorted.length,
    'median_us': sorted.length.isOdd
        ? sorted[middle].toDouble()
        : (sorted[middle - 1] + sorted[middle]) / 2,
    'p95_us': sorted[(sorted.length * .95).ceil() - 1],
  };
}

Future<Uint8List> _pixels(
  WidgetTester tester,
  f.Harness harness,
) async => (await tester.runAsync(() async {
  final boundary =
      harness.boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    // A blank strip below the synthetic history, containing the live stroke.
    final patch = BytesBuilder();
    for (var y = 330; y < 380; y++) {
      for (var x = 90; x < 190; x++) {
        final offset = 4 * (y * image.width + x);
        patch.add(bytes!.buffer.asUint8List(offset, 4));
      }
    }
    return patch.takeBytes();
  } finally {
    image.dispose();
  }
}))!;

Future<void> _drainRasters(WidgetTester tester) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    final cache = tester
        .widget<RetainedPaperPaint>(find.byType(RetainedPaperPaint))
        .rasterCache!;
    if (cache.pendingCount == 0 && cache.unfinishedVisibleCount == 0) {
      expect(cache.failures, 0);
      return;
    }
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  fail('Visible historical ink did not finish raster preparation');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [120, 2000]) {
    testWidgets('paper writing host benchmark history=$count', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.useView(const Size(1600, 1600), pixelRatio: 2);
      final previews = <int, Completer<Map<String, Object>>>{};
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(f.channel, (call) async {
        final arguments = call.arguments is Map
            ? call.arguments as Map
            : const {};
        if (call.method == 'claimStroke') {
          return {
            'status': 'ok',
            'epoch': 1,
            'token': (arguments['device'] as int) - 100,
            'liveSamples': true,
          };
        }
        if (call.method == 'previewStroke') {
          return previews[arguments['token']]!.future;
        }
        if (call.method == 'takeStroke') {
          final token = arguments['token'] as int;
          return {
            ...f.history(token),
            'endMicros': token * 100000 + (_moves + 1) * 1000,
            'sampleCount': _moves + 2,
            'samples': _samples(token),
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(f.channel, null));
      final repo = (await tester.runAsync(
        () => LibraryRepository.open(store: MemoryKeyValueStore()),
      ))!;
      final original = Notebook(
        id: 'paper-writing-$count',
        title: 'Synthetic writing benchmark',
        pages: [
          NotePage(
            id: 'page',
            width: 400,
            height: 400,
            objects: [
              for (var i = 0; i < count; i++)
                createInkStroke(
                  [
                    for (var p = 0; p < 12; p++)
                      InkPoint(
                        p * .8,
                        math.sin(p * .5 + i * .13) * 2,
                        pressure: .3 + p % 4 * .1,
                        tilt: .6,
                        time: p.toDouble(),
                      ),
                  ],
                  const BrushPreset(kind: BrushKind.pencil, width: 1.2),
                  id: 'history-$i',
                ).copyWith(
                  position: Offset(12 + i % 40 * 9.0, 12 + i ~/ 40 * 5.0),
                ),
            ],
          ),
        ],
      );
      final harness = f.Harness(
        repo,
        notebook: original,
        brush: const BrushPreset(kind: BrushKind.pencil, width: 1.8),
      );
      final times = <String, List<int>>{
        'down_event_and_frame': [],
        'move_event_and_frame': [],
        'up_event_history_commit_and_frame': [],
      };
      try {
        await harness.pump(tester);
        await tester.pump(const Duration(milliseconds: 200));
        await _drainRasters(tester);
        for (var token = 1; token <= _warmup + _measured; token++) {
          // Preparation and assertions are outside all measured intervals.
          await _drainRasters(tester);
          final paper = tester.widget<RetainedPaperPaint>(
            find.byType(RetainedPaperPaint),
          );
          final cache = paper.painter.inkCache!;
          final recordings = cache.batches.recordings;
          final pictures = runPictures(tester);
          expect(pictures, isNotEmpty);
          void checkRetained() {
            expect(cache.batches.recordings, recordings);
            final current = runPictures(tester);
            expect(current.keys, pictures.keys);
            for (final key in pictures.keys) {
              expect(current[key], same(pictures[key]));
            }
          }

          final preview = Completer<Map<String, Object>>();
          previews[token] = preview;
          final before = token == 1 ? await _pixels(tester, harness) : null;
          final watch = Stopwatch()..start();
          await tester.sendEventToBinding(
            PointerDownEvent(
              pointer: token,
              device: 100 + token,
              kind: PointerDeviceKind.stylus,
              position: _position(0),
              timeStamp: Duration(microseconds: token * 100000),
              pressure: .35,
              tilt: .6,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
          watch.stop();
          if (token > _warmup) {
            times['down_event_and_frame']!.add(watch.elapsedMicroseconds);
          }
          checkRetained();
          for (var sample = 1; sample <= _moves; sample++) {
            watch
              ..reset()
              ..start();
            await tester.sendEventToBinding(
              PointerMoveEvent(
                pointer: token,
                device: 100 + token,
                kind: PointerDeviceKind.stylus,
                position: _position(sample),
                timeStamp: Duration(
                  microseconds: token * 100000 + sample * 1000,
                ),
                pressure: .35 + sample % 4 * .08,
                tilt: .6,
              ),
            );
            await tester.pump(const Duration(milliseconds: 16));
            watch.stop();
            if (token > _warmup) {
              times['move_event_and_frame']!.add(watch.elapsedMicroseconds);
            }
            checkRetained();
          }
          expect(harness.key.currentState!.previewSampleCount, _moves + 1);
          expect(
            harness.key.currentState!.previewGeometrySampleCount,
            _moves + 1,
          );
          expect(harness.editor.page.objects, hasLength(count + token - 1));
          if (before != null) {
            final after = await _pixels(tester, harness);
            var changed = 0;
            for (var i = 0; i < before.length; i += 4) {
              if (after[i] < before[i] - 20) changed++;
            }
            expect(
              changed,
              greaterThan(10),
              reason: 'live ink must be painted',
            );
          }
          watch
            ..reset()
            ..start();
          preview.complete({'status': 'cancelled'});
          await tester.sendEventToBinding(
            PointerUpEvent(
              pointer: token,
              device: 100 + token,
              kind: PointerDeviceKind.stylus,
              position: _position(_moves + 1),
              timeStamp: Duration(
                microseconds: token * 100000 + (_moves + 1) * 1000,
              ),
            ),
          );
          await tester.pump();
          await harness.key.currentState!.settleInput();
          await tester.pump();
          watch.stop();
          if (token > _warmup) {
            times['up_event_history_commit_and_frame']!.add(
              watch.elapsedMicroseconds,
            );
          }
          expect(harness.editor.page.objects, hasLength(count + token));
          final added = harness.editor.page.objects.last;
          expect(added.points, hasLength(_moves + 2));
          expect(added.points.first.time, token * 100.0);
          expect(
            added.position + added.points.first.offset,
            const Offset(80, 320),
          );
          for (var i = 0; i < count; i++) {
            expect(
              harness.editor.page.objects[i],
              same(original.pages[0].objects[i]),
            );
          }
        }
        await tester.runAsync(() async {
          await harness.autosave.flush();
          final reopened = await LibraryRepository.open(store: repo.store);
          try {
            final saved = reopened.notebook(original.id)!.pages.first.objects;
            expect(saved, hasLength(count + _warmup + _measured));
            expect(saved.last.points, hasLength(_moves + 2));
            expect(saved.last.points.first.time, (_warmup + _measured) * 100.0);
          } finally {
            await reopened.close();
          }
        });
        // One machine-readable line per density. No fake-clock durations are
        // reported: Stopwatch measures host execution of events and frame work.
        // ignore: avoid_print
        print(
          'PAPER_WRITING_BENCHMARK ${jsonEncode({'fixture': 1, 'scope': 'widget-host/mock-native-history; not device latency or GPU frame time', 'history_strokes': count, 'history_points_per_stroke': 12, 'warmup_strokes': _warmup, 'measured_strokes': _measured, 'moves_per_stroke': _moves, 'timings': times.map((key, value) => MapEntry(key, _summary(value))), 'live_pixels_verified': true, 'static_runs_retained_while_down': true, 'persisted_and_reopened': true})}',
        );
        expect(tester.takeException(), isNull);
      } finally {
        for (final preview in previews.values) {
          if (!preview.isCompleted) preview.complete({'status': 'cancelled'});
        }
        await tester.pumpWidget(const SizedBox());
        harness.coordinator.dispose();
        harness.viewport.dispose();
        harness.editor.dispose();
        harness.media.dispose();
        await tester.runAsync(() async {
          await harness.autosave.flush();
          await repo.close();
        });
      }
    });
  }
}

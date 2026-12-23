import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/core/models.dart';

import 'canvas_pencil_history_test.dart' as f;

void main() {
  for (final smoothing in [0.0, .8]) {
    for (final rotation in [0.0, math.pi / 2]) {
      testWidgets(
        'actual event paints before delayed native reply: $smoothing / $rotation',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.physicalSize = const ui.Size(1600, 1600);
          tester.view.devicePixelRatio = 2;
          addTearDown(tester.view.reset);
          final pending = Completer<Map<String, Object>>();
          final initial = Completer<Map<String, Object>>();
          final delayInitial = smoothing == .8 && rotation == 0;
          final raw = Float64List.fromList([
            200, 260, 100000, .3, .1, .2,
            280, 270, 150000, .35, .1, .2,
            // Native corrects the sparse actual Flutter endpoint by 10 px.
            360, 280, 200000, .4, .1, .2,
            360, 280, 210000, .4, .1, .2,
          ]);
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(f.channel, (call) async {
            if (call.method == 'claimStroke') {
              return {
                'status': 'ok',
                'epoch': 1,
                'token': 1,
                'liveSamples': true,
              };
            }
            if (call.method == 'previewStroke') {
              final offset = call.arguments['offset'] as int;
              if (offset == 0) {
                if (delayInitial) return initial.future;
                return {
                  'status': 'ok',
                  'epoch': 1,
                  'token': 1,
                  'offset': 0,
                  'more': false,
                  'samples': Float64List.fromList(raw.sublist(0, 6)),
                };
              }
              return pending.future;
            }
            if (call.method == 'takeStroke') {
              return {
                ...f.history(1),
                'endMicros': 210000,
                'sampleCount': 4,
                'samples': raw,
              };
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(f.channel, null),
          );
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final h = f.Harness(
            repo,
            brush: BrushPreset(
              kind: BrushKind.ballpoint,
              width: 4,
              smoothing: smoothing,
            ),
          );
          await h.pump(tester);
          h.viewport.setTransform(
            rotation: rotation,
            translation: rotation == 0
                ? ui.Offset.zero
                : const ui.Offset(300, 0),
          );
          await tester.pump();
          final frozen = h.viewport.snapshot;
          final name =
              'tail-${smoothing.toStringAsFixed(1)}-${rotation == 0 ? 'normal' : 'rotated'}';
          Future<Uint8List> pixels(String phase) async =>
              (await tester.runAsync(() async {
                final image =
                    await (h.boundary.currentContext!.findRenderObject()!
                            as RenderRepaintBoundary)
                        .toImage();
                try {
                  final bytes = (await image.toByteData(
                    format: ui.ImageByteFormat.rawRgba,
                  ))!;
                  final result = BytesBuilder();
                  for (var y = 125; y < 136; y++) {
                    result.add(
                      bytes.buffer.asUint8List(
                        (y * image.width + 175) * 4,
                        11 * 4,
                      ),
                    );
                  }
                  final dir = await Directory(
                    'artifacts/reports/verification/pencil-follow-20261122',
                  ).create(recursive: true);
                  final png = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  await File('${dir.path}/$name-$phase.png')
                      .writeAsBytes(png!.buffer.asUint8List());
                  return result.takeBytes();
                } finally {
                  image.dispose();
                }
              }))!;
          await tester.sendEventToBinding(f.down(1));
          await tester.pump();
          await tester.pump();
          expect(h.key.currentState!.previewSampleCount, 1);
          final before = await pixels('before');
          await tester.sendEventToBinding(
            const PointerMoveEvent(
              pointer: 1,
              device: 101,
              kind: PointerDeviceKind.stylus,
              position: ui.Offset(180, 130),
              timeStamp: Duration(microseconds: 200000),
              pressure: .4,
            ),
          );
          // A normal frame suffices. The native preview future is unresolved.
          await tester.pump(const Duration(milliseconds: 16));
          final immediate = await pixels('immediate');
          expect(pending.isCompleted, isFalse);
          expect(h.key.currentState!.previewSampleCount, 2);
          var changed = 0;
          for (var i = 0; i < before.length; i += 4) {
            if ((before[i] - immediate[i]).abs() > 8) changed++;
          }
          expect(changed, greaterThan(8));
          if (delayInitial) {
            initial.complete({
              'status': 'ok',
              'epoch': 1,
              'token': 1,
              'offset': 0,
              'more': false,
              'samples': Float64List.fromList(raw.sublist(0, 12)),
            });
            await tester.pump();
            await tester.pump();
            // First native batch replaces the old sparse prefix but retains
            // the newer actual event while the next native packet is waiting.
            expect(h.key.currentState!.previewSampleCount, 3);
          }
          pending.complete({
            'status': 'ok',
            'epoch': 1,
            'token': 1,
            'offset': delayInitial ? 2 : 1,
            'more': false,
            'samples': Float64List.fromList(
              raw.sublist(delayInitial ? 12 : 6, 18),
            ),
          });
          await tester.pump();
          await tester.pump();
          // Equal-time native samples supersede, rather than append to, the tail.
          expect(h.key.currentState!.previewSampleCount, 3);
          await pixels('corrected');
          await tester.sendEventToBinding(
            const PointerUpEvent(
              pointer: 1,
              device: 101,
              kind: PointerDeviceKind.stylus,
              position: ui.Offset(180, 140),
              timeStamp: Duration(microseconds: 210000),
            ),
          );
          await tester.pump();
          await h.key.currentState!.settleInput();
          await tester.pump();
          await pixels('sealed');
          final ink = h.editor.page.objects.single;
          expect(ink.points.length, 4);
          for (var i = 0; i < 4; i++) {
            final expected = frozen.screenToDocument(
              ui.Offset(raw[i * 6] / 2 - 20, raw[i * 6 + 1] / 2 - 30),
            );
            expect(
              (ink.points[i].offset + ink.position - expected).distance,
              lessThan(1e-8),
            );
            expect(
              [
                ink.points[i].time,
                ink.points[i].pressure,
                ink.points[i].tilt,
                ink.points[i].orientation,
              ],
              [
                raw[i * 6 + 2] / 1000,
                raw[i * 6 + 3],
                raw[i * 6 + 4],
                raw[i * 6 + 5] - rotation,
              ],
            );
          }
          h.editor.undo();
          expect(h.editor.page.objects, isEmpty);
          h.editor.redo();
          expect(h.editor.page.objects.single.points.length, 4);
          await h.close(tester);
        },
      );
    }
  }
  for (final rotation in [0.0, math.pi / 2]) {
    testWidgets(
      'live Pencil preview uses sealed geometry at viewport rotation $rotation',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(1600, 1600);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);
        final raw = Float64List.fromList([
          200, 260, 100000, .3, .1, .2,
          212, 304, 103000, .9, .025, .3,
          235, 318, 107000, .8, .4, .5,
          252, 279, 110000, .35, .2, .1,
          // Sealed lift is a later sample at the same place, with the same nib.
          252, 279, 120000, .35, .2, .1,
        ]);
        var available = 1;
        final offsets = <int>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(f.channel, (call) async {
          if (call.method == 'claimStroke') {
            return {
              'status': 'ok',
              'epoch': 1,
              'token': 1,
              'liveSamples': true,
            };
          }
          if (call.method == 'previewStroke') {
            final offset = call.arguments['offset'] as int;
            offsets.add(offset);
            return {
              'status': 'ok',
              'epoch': 1,
              'token': 1,
              'offset': offset,
              'more': false,
              'samples': Float64List.fromList(
                raw.sublist(offset * 6, available * 6),
              ),
            };
          }
          if (call.method == 'takeStroke') {
            return {...f.history(1), 'samples': raw};
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(f.channel, null));
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final h = f.Harness(
          repo,
          brush: const BrushPreset(kind: BrushKind.pencil, width: 8),
        );
        await h.pump(tester);
        h.viewport.setTransform(
          rotation: rotation,
          translation: rotation == 0 ? ui.Offset.zero : const ui.Offset(300, 0),
        );
        await tester.pump();
        final frozen = h.viewport.snapshot;
        Future<Uint8List> pixels(String phase) async =>
            (await tester.runAsync(() async {
              final im =
                  await (h.boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              try {
                final bytes = (await im.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                ))!;
                final area = BytesBuilder();
                for (var y = 122; y < 168; y++) {
                  area.add(
                    bytes.buffer.asUint8List((y * im.width + 92) * 4, 56 * 4),
                  );
                }
                final dir = await Directory('artifacts/reports/verification/pencil-live')
                    .create(recursive: true);
                final png = await im.toByteData(format: ui.ImageByteFormat.png);
                await File('${dir.path}/$phase.png')
                    .writeAsBytes(png!.buffer.asUint8List());
                return area.takeBytes();
              } finally {
                im.dispose();
              }
            }))!;
        await tester.sendEventToBinding(f.down(1));
        await tester.pump();
        available = 4;
        await tester.sendEventToBinding(f.move(1));
        await tester.pump();
        await tester.pump();
        expect(offsets, containsAllInOrder([0, 1]));
        expect(h.key.currentState!.previewSampleCount, 4);
        final live = await pixels('before-lift');
        expect(h.editor.page.objects, isEmpty);
        await tester.sendEventToBinding(f.up(1));
        await tester.pump();
        await h.key.currentState!.settleInput();
        await tester.pump();
        final after = await pixels('after-lift');
        final ink = h.editor.page.objects.single;
        expect(ink.points.length, 5);
        for (var i = 0; i < 5; i++) {
          final p = ink.points[i];
          final doc = frozen.screenToDocument(
            ui.Offset(raw[i * 6] / 2 - 20, raw[i * 6 + 1] / 2 - 30),
          );
          expect((p.offset + ink.position - doc).distance, lessThan(1e-8));
          expect(
            [p.time, p.pressure, p.tilt, p.orientation],
            [
              raw[i * 6 + 2] / 1000,
              raw[i * 6 + 3],
              raw[i * 6 + 4],
              raw[i * 6 + 5] - rotation,
            ],
          );
        }
        var dark = 0, changed = 0;
        for (var i = 0; i < live.length; i += 4) {
          if (live[i] < 140) dark++;
          if ((live[i] - after[i]).abs() > 12) changed++;
        }
        print('live dark pixels=$dark, changed after lift=$changed');
        expect(dark, greaterThan(15));
        expect(changed, lessThanOrEqualTo(4));
        await h.close(tester);
      },
    );
  }
  testWidgets(
    'queued physical stroke follows actual moves while native read waits',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const ui.Size(1600, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final firstEnd = Completer<Map<String, Object>>();
      final secondPreview = Completer<Map<String, Object>>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(f.channel, (call) async {
        if (call.method == 'claimStroke') {
          return {
            'status': 'ok',
            'epoch': 1,
            'token': call.arguments['device'] - 100,
            'liveSamples': true,
          };
        }
        final token = call.arguments['token'] as int;
        if (call.method == 'previewStroke') {
          final offset = call.arguments['offset'] as int;
          if (token == 2 && offset > 0) return secondPreview.future;
          final raw = f.history(token)['samples'] as Float64List;
          return {
            'status': 'ok',
            'epoch': 1,
            'token': token,
            'offset': offset,
            'more': false,
            'samples': offset == 0
                ? Float64List.fromList(raw.sublist(0, 6))
                : Float64List(0),
          };
        }
        if (call.method == 'takeStroke') {
          return token == 1 ? firstEnd.future : f.history(token);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(f.channel, null));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = f.Harness(repo);
      await h.pump(tester);
      await tester.sendEventToBinding(f.down(1));
      await tester.pump();
      await tester.sendEventToBinding(f.up(1));
      await tester.pump();
      await tester.sendEventToBinding(f.down(2));
      await tester.pump();
      await tester.pump();
      expect(h.editor.page.objects, isEmpty);
      expect(await h.inspectSecondInk(tester, 'native-waiting-before'), 0);
      await tester.sendEventToBinding(f.move(2));
      await tester.pump(const Duration(milliseconds: 16));
      expect(secondPreview.isCompleted, isFalse);
      expect(
        await h.inspectSecondInk(tester, 'native-waiting-immediate'),
        greaterThan(10),
      );
      firstEnd.complete(f.history(1));
      await tester.pump();
      await tester.sendEventToBinding(f.up(2));
      await tester.pump();
      await h.key.currentState!.settleInput();
      secondPreview.complete({
        'status': 'ok',
        'epoch': 1,
        'token': 2,
        'offset': 1,
        'more': false,
        'samples': Float64List(0),
      });
      await tester.pump();
      expect(h.editor.page.objects.map((o) => o.points.first.time), [100, 200]);
      expect(h.editor.page.objects.map((o) => o.points.length), [5, 5]);
      await h.close(tester);
    },
  );

  testWidgets('pending native preview cannot paint on the next stroke', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final stale = Completer<Map<String, Object>>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(f.channel, (call) async {
      if (call.method == 'claimStroke') {
        return {
          'status': 'ok',
          'epoch': 1,
          'token': call.arguments['device'] - 100,
          'liveSamples': true,
        };
      }
      final token = call.arguments['token'] as int;
      if (call.method == 'previewStroke') {
        if (token == 1) return stale.future;
        return {
          'status': 'ok',
          'epoch': 1,
          'token': token,
          'offset': call.arguments['offset'],
          'samples': Float64List(0),
          'more': false,
        };
      }
      if (call.method == 'takeStroke') return f.history(token);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(f.channel, null));
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final h = f.Harness(repo);
    await h.pump(tester);
    await tester.sendEventToBinding(f.down(1));
    await tester.pump();
    await tester.sendEventToBinding(f.up(1));
    await tester.pump();
    await h.key.currentState!.settleInput();
    await tester.sendEventToBinding(f.down(2));
    await tester.pump();
    final count = h.key.currentState!.previewSampleCount;
    stale.complete({
      'status': 'ok',
      'epoch': 1,
      'token': 1,
      'offset': 0,
      'more': false,
      'samples': f.history(1)['samples']!,
    });
    await tester.pump();
    expect(h.key.currentState!.previewSampleCount, count);
    await tester.sendEventToBinding(f.up(2));
    await tester.pump();
    await h.key.currentState!.settleInput();
    expect(h.editor.page.objects.map((o) => o.points.first.time), [100, 200]);
    expect(h.editor.page.objects.map((o) => o.points.length), [5, 5]);
    await h.close(tester);
  });
}

import 'support/test_view.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/notebook_autosave.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

const channel = MethodChannel('lightweight_notes/pencil_samples');

class Harness {
  Harness(this.repo, {Notebook? notebook, this.brush = const BrushPreset()}) {
    autosave = NotebookAutosave(
      save: repo.saveNotebook,
      onErrorChanged: (_) {},
    );
    editor = EditorController(
      notebook ?? Notebook.blank(width: 400, height: 400),
      onChanged: autosave.schedule,
    );
    media = MediaService(repo);
    coordinator = InteractionCoordinator(
      viewport: viewport,
      onAction: (action) => key.currentState!.handleAction(action),
    );
  }
  final LibraryRepository repo;
  final BrushPreset brush;
  late final EditorController editor;
  late final NotebookAutosave autosave;
  late final MediaService media;
  final viewport = ViewportController();
  late final InteractionCoordinator coordinator;
  final key = GlobalKey<NoteCanvasState>();
  final boundary = GlobalKey();
  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.only(left: 20, top: 30),
              child: NoteCanvas(
                key: key,
                editor: editor,
                media: media,
                viewport: viewport,
                coordinator: coordinator,
                brush: brush,
                settings: const {
                  'shapeAssist': false,
                  'smartErase': false,
                  'gestureAuditEnabled': false,
                },
                recognizer: null,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
  }

  Future<int> inspectSecondInk(WidgetTester tester, String name) async {
    return (await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        var pixels = 0;
        // Only the second stroke enters this patch, away from panel/page edges.
        for (var y = 134; y < 162; y++) {
          for (var x = 125; x < 144; x++) {
            if (rgba!.getUint8(4 * (y * image.width + x)) < 140) pixels++;
          }
        }
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        final out = await Directory(
          'artifacts/reports/verification/ipad-inking-20261117/ordered-preview',
        ).create(recursive: true);
        await File('${out.path}/$name.png')
            .writeAsBytes(png!.buffer.asUint8List());
        return pixels;
      } finally {
        image.dispose();
      }
    }))!;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose();
    viewport.dispose();
    editor.dispose();
    media.dispose();
    await autosave.flush();
    await repo.close();
  }
}

PointerDownEvent down(int pointer, [double dy = 0]) => PointerDownEvent(
  pointer: pointer,
  device: pointer + 100,
  kind: PointerDeviceKind.stylus,
  position: Offset(80 + pointer * 20, 130 + dy),
  timeStamp: Duration(microseconds: pointer * 100000),
  pressure: .3,
);
PointerMoveEvent move(int pointer, [double dy = 0]) => PointerMoveEvent(
  pointer: pointer,
  device: pointer + 100,
  kind: PointerDeviceKind.stylus,
  position: Offset(100 + pointer * 20, 160 + dy),
  timeStamp: Duration(microseconds: pointer * 100000 + 10000),
  pressure: .4,
);
PointerUpEvent up(int pointer, [double dy = 0]) => PointerUpEvent(
  pointer: pointer,
  device: pointer + 100,
  kind: PointerDeviceKind.stylus,
  position: Offset(120 + pointer * 20, 150 + dy),
  timeStamp: Duration(microseconds: pointer * 100000 + 20000),
);
Map<String, Object> history(int token, {bool cancelled = false}) => {
  'status': 'ok',
  'epoch': 1,
  'token': token,
  'downMicros': token * 100000,
  'endMicros': token * 100000 + 20000,
  'terminal': cancelled ? 'cancelled' : 'ended',
  'estimatedPropertiesPresent': false,
  'sampleCount': 5,
  'samples': Float64List.fromList([
    (80 + token * 20) * 2,
    260,
    token * 100000,
    .3,
    .1,
    .2,
    (90 + token * 20) * 2,
    280,
    token * 100000 + 5000,
    .35,
    .15,
    .25,
    (100 + token * 20) * 2,
    320,
    token * 100000 + 10000,
    .4,
    .2,
    .3,
    (110 + token * 20) * 2,
    310,
    token * 100000 + 15000,
    .45,
    .25,
    .35,
    (120 + token * 20) * 2,
    300,
    token * 100000 + 20000,
    .2,
    .3,
    .4,
  ]),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });
  for (final nativeSecond in [true, false]) {
    testWidgets(
      'queued history keeps captured document azimuth after view rotation native=$nativeSecond',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.useView(const Size(1600, 1600), pixelRatio: 2);
        final gate = Completer<Map<String, Object>>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'claimStroke') {
            return {
              'status': 'ok',
              'epoch': 1,
              'token': call.arguments['device'] - 100,
            };
          }
          if (call.method == 'takeStroke') {
            return call.arguments['token'] == 1
                ? gate.future
                : nativeSecond
                ? history(2)
                : {'status': 'unavailable', 'reason': 'test-unavailable'};
          }
          return null;
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final h = Harness(repo);
        await h.pump(tester);
        h.viewport.setTransform(
          rotation: math.pi / 2,
          translation: const Offset(300, 0),
        );
        await tester.pump();
        final frozen = h.viewport.snapshot;
        for (var i = 1; i <= 2; i++) {
          await tester.sendEventToBinding(down(i));
          await tester.sendEventToBinding(move(i));
          await tester.sendEventToBinding(up(i));
          await tester.pump();
        }
        h.viewport.setTransform(rotation: 0, translation: Offset.zero);
        gate.complete(history(1));
        await tester.pump();
        await h.key.currentState!.settleInput();
        expect(h.editor.page.objects, hasLength(2));
        for (var i = 0; i < 2; i++) {
          final o = h.editor.page.objects[i];
          final raw = history(i + 1)['samples'] as Float64List;
          if (i == 1 && !nativeSecond) {
            final events = [down(2), move(2), up(2)];
            expect(o.points.length, events.length);
            for (var j = 0; j < events.length; j++) {
              final expected = frozen.screenToDocument(
                events[j].position - const Offset(20, 30),
              );
              expect(
                (o.points[j].offset + o.position - expected).distance,
                lessThan(1e-8),
              );
              expect(o.points[j].orientation, closeTo(-math.pi / 2, 1e-8));
            }
            continue;
          }
          for (var j = 0; j < o.points.length; j++) {
            final point = o.points[j];
            final doc = frozen.screenToDocument(
              Offset(raw[j * 6] / 2 - 20, raw[j * 6 + 1] / 2 - 30),
            );
            expect((point.offset + o.position - doc).distance, lessThan(1e-8));
            expect(
              point.orientation,
              closeTo(raw[j * 6 + 5] - math.pi / 2, 1e-8),
            );
          }
        }
        await h.close(tester);
      },
    );
  }
  testWidgets(
    'queued down can focus another page without invalidating later strokes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.useView(const Size(1600, 1600), pixelRatio: 2);
      final gate = Completer<Map<String, Object>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'claimStroke') {
          return {
            'status': 'ok',
            'epoch': 1,
            'token': (call.arguments['device'] as int) - 100,
          };
        }
        if (call.method == 'takeStroke') {
          final t = call.arguments['token'] as int;
          if (t == 1) return gate.future;
          final payload = history(t);
          if (t == 2) {
            final samples = payload['samples'] as Float64List;
            for (int j = 1; j < samples.length; j += 6) {
              samples[j] += 848;
            }
          }
          return payload;
        }
        return null;
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final h = Harness(
        repo,
        notebook: Notebook(
          id: 'cross',
          title: 'cross',
          pages: [
            for (final id in ['a', 'b'])
              NotePage(id: id, width: 400, height: 400),
          ],
        ),
      );
      await h.pump(tester);
      for (var i = 1; i <= 3; i++) {
        final shift = i == 2 ? 424.0 : 0.0;
        await tester.sendEventToBinding(down(i, shift));
        await tester.sendEventToBinding(move(i, shift));
        await tester.sendEventToBinding(up(i, shift));
        await tester.pump();
      }
      expect(h.editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      gate.complete(history(1));
      await tester.pump();
      await h.key.currentState!.settleInput();
      expect(
        h.editor.notebook.pages[0].objects.map((o) => o.points.first.time),
        [100, 300],
      );
      expect(h.editor.notebook.pages[1].objects.single.points.first.time, 200);
      expect(
        h.editor.notebook.pages
            .expand((p) => p.objects)
            .every((o) => o.points.length == 5),
        isTrue,
      );
      await h.close(tester);
    },
  );

  for (final scenario in [
    'success',
    'cancel',
    'dispose',
    'native-cancel',
    'second-still-down',
    'cancel-second',
    'eraser-switch',
    'cancel-pending-all',
    'failure',
  ]) {
    testWidgets(
      'native end barrier $scenario preserves input ownership and ordering',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.useView(const Size(1600, 1200), pixelRatio: 2);
        final first = Completer<Map<String, Object>>();
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'claimStroke') {
            return {
              'status': 'ok',
              'epoch': 1,
              'token': (call.arguments['device'] as int) - 100,
            };
          }
          if (call.method == 'takeStroke') {
            final token = call.arguments['token'] as int;
            return token == 1 ? first.future : history(token);
          }
          return null;
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final h = Harness(repo);
        await h.pump(tester);
        await tester.sendEventToBinding(down(1));
        await tester.sendEventToBinding(move(1));
        await tester.sendEventToBinding(up(1));
        await tester.pump();
        expect(h.key.currentState!.hasPendingPencilInput, isTrue);
        expect(h.coordinator.hasActiveTransaction, isFalse);
        // The pointer has been released even though its native history has
        // not arrived. A duplicate terminal cannot trigger a second commit.
        h.coordinator.handleUp(h.key.currentState!.sample(up(1)));
        expect(calls.where((c) => c.method == 'takeStroke'), hasLength(1));
        expect(h.editor.page.objects, isEmpty);
        // A whole next hardware sequence can arrive before the previous platform
        // request completes. It must not cancel or merge the first transaction.
        final secondStarted = {
          'success',
          'native-cancel',
          'second-still-down',
          'cancel-second',
          'cancel-pending-all',
        }.contains(scenario);
        if (secondStarted) {
          if (scenario == 'success') {
            expect(await h.inspectSecondInk(tester, 'before'), 0);
          }
          await tester.sendEventToBinding(down(2));
          await tester.sendEventToBinding(move(2));
          await tester.pump();
          expect(h.coordinator.ownsPointer(2), isTrue);
          expect(h.coordinator.ownsPointer(1), isFalse);
          if (scenario == 'success') {
            expect(
              await h.inspectSecondInk(tester, 'while-first-pending'),
              greaterThan(10),
            );
          }
          if (scenario == 'cancel-second') {
            await tester.sendEventToBinding(
              const PointerCancelEvent(
                pointer: 2,
                device: 102,
                kind: PointerDeviceKind.stylus,
                timeStamp: Duration(microseconds: 220000),
              ),
            );
            await tester.pump();
            expect(await h.inspectSecondInk(tester, 'cancelled'), 0);
            await tester.sendEventToBinding(down(3));
            await tester.sendEventToBinding(move(3));
            await tester.sendEventToBinding(up(3));
          } else if (scenario != 'second-still-down') {
            await tester.sendEventToBinding(up(2));
            await tester.pump();
            expect(
              calls.where(
                (c) => c.method == 'takeStroke' && c.arguments['token'] == 2,
              ),
              hasLength(1),
            );
            if (scenario == 'success') {
              expect(
                await h.inspectSecondInk(tester, 'second-up'),
                greaterThan(10),
              );
            }
          }
          expect(h.editor.page.objects, isEmpty);
        }
        if (scenario == 'eraser-switch') {
          // Erase in the blank margin, switch back and start writing again,
          // all before the first history read completes.
          h.key.currentState!.handlePencilDoubleTap();
          await tester.sendEventToBinding(down(2, 90));
          await tester.sendEventToBinding(move(2, 90));
          await tester.sendEventToBinding(up(2, 90));
          h.key.currentState!.handlePencilDoubleTap();
          await tester.sendEventToBinding(down(3));
          await tester.sendEventToBinding(move(3));
          await tester.sendEventToBinding(up(3));
        }
        if (scenario == 'cancel' || scenario == 'cancel-pending-all') {
          h.key.currentState!.cancel();
          expect(h.key.currentState!.hasPendingPencilInput, isFalse);
        }
        if (scenario == 'dispose') await tester.pumpWidget(const SizedBox());
        first.complete(
          scenario == 'failure'
              ? {'status': 'unavailable', 'reason': 'sample_limit_exceeded'}
              : history(1, cancelled: scenario == 'native-cancel'),
        );
        await tester.pump();
        await tester.pump();
        if (scenario != 'dispose') await h.key.currentState!.settleInput();
        await tester.pump();
        if (scenario == 'second-still-down') {
          expect(h.editor.page.objects, hasLength(1));
          expect(
            await h.inspectSecondInk(tester, 'handed-over'),
            greaterThan(10),
          );
          await tester.sendEventToBinding(up(2));
          await tester.pump();
          await h.key.currentState!.settleInput();
          expect(h.editor.page.objects.map((o) => o.points.length), [5, 5]);
        }
        final objects = h.editor.page.objects;
        if (scenario == 'success' || scenario == 'second-still-down') {
          expect(objects.length, 2);
          expect(objects.map((s) => s.points.length), [5, 5]);
          final p = objects.first.points[1];
          expect(p.offset + objects.first.position, const Offset(90, 110));
          expect(p.time, 105);
          expect(p.pressure, .35);
          expect(p.tilt, .15);
          expect(p.orientation, .25);
          await h.autosave.flush();
          final reopened = await LibraryRepository.open(store: repo.store);
          final stored = reopened
              .notebook(h.editor.notebook.id)!
              .pages
              .first
              .objects;
          expect(stored.length, 2);
          for (var i = 0; i < 2; i++) {
            final obj = stored[i];
            final raw = history(i + 1)['samples']! as Float64List;
            expect(obj.points.length, 5);
            for (var j = 0; j < 5; j++) {
              final pt = obj.points[j];
              expect(
                pt.offset + obj.position,
                Offset(raw[j * 6] / 2 - 20, raw[j * 6 + 1] / 2 - 30),
              );
              expect(
                [pt.time, pt.pressure, pt.tilt, pt.orientation],
                [
                  raw[j * 6 + 2] / 1000,
                  raw[j * 6 + 3],
                  raw[j * 6 + 4],
                  raw[j * 6 + 5],
                ],
              );
            }
          }
          await reopened.close();
          h.editor.undo();
          expect(h.editor.page.objects.length, 1);
        } else if (scenario == 'cancel-second' || scenario == 'eraser-switch') {
          expect(h.coordinator.pencilTool, InputTool.pen);
          expect(objects.map((o) => o.points.first.time), [100, 300]);
          expect(
            calls
                .where((c) => c.method == 'takeStroke')
                .map((c) => c.arguments['token']),
            [1, 3],
          );
        } else if (scenario == 'native-cancel') {
          expect(objects.length, 1);
          expect(objects.single.points.length, 5);
          expect(objects.single.points.first.time, 200);
        } else if (scenario == 'failure') {
          expect(objects.length, 1);
          expect(objects.single.points.length, 3);
          expect(find.text('部分触控笔历史采样读取失败，已保留当前笔画。'), findsOneWidget);
        } else {
          expect(objects, isEmpty);
        }
        expect(calls.where((c) => c.method == 'discardStroke'), isNotEmpty);
        expect(tester.takeException(), isNull);
        await h.close(tester);
      },
    );
  }
}

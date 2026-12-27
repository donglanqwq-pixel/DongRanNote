import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'iPad library offer requires hold then motion, not stationary lift',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          NativeDragRegistry.channel,
          null,
        ),
      );
      var exports = 0, starts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: NativeDragSource(
            moveAfterHold: const Duration(milliseconds: 225),
            dragSlop: 12,
            filename: 'fixture.dlnote',
            prepareFile: () async {
              exports++;
              return Uint8List.fromList([1]);
            },
            onStarted: (_) => starts++,
            child: const SizedBox.expand(),
          ),
        ),
      );
      final touch = await tester.startGesture(const Offset(200, 200));
      await tester.pump(const Duration(seconds: 1));
      expect(calls.map((call) => call.method), ['armDrag']);
      final args = calls.single.arguments as Map;
      expect(args['moveAfterHoldMs'], 225);
      expect(args['dragSlop'], 12);
      expect(args['holdMs'], 0);
      expect(starts, 0);
      expect(exports, 0);
      await touch.moveBy(const Offset(10, 0));
      await tester.pump();
      expect(calls.map((call) => call.method), ['armDrag']);
      await touch.up();
      await tester.pump();
      expect(calls.last.method, 'disarmDrag');
      NativeDragRegistry.release(args['id'] as String);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    testWidgets('Windows $kind library drag keeps the 12px menu dead zone', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          NativeDragRegistry.channel,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: NativeDragSource(
            filename: 'fixture.dlnote',
            prepareFile: () async => Uint8List.fromList([1]),
            dragSlop: 12,
            child: const SizedBox.expand(),
          ),
        ),
      );
      final pointer = await tester.startGesture(
        const Offset(200, 200),
        kind: kind,
      );
      await tester.pump();
      final id = (calls.first.arguments as Map)['id'] as String;
      if (kind == PointerDeviceKind.touch) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 510)),
        );
      }
      await pointer.moveBy(const Offset(9, 0));
      await tester.pump();
      expect(calls.map((call) => call.method), ['armDrag']);
      await pointer.moveBy(const Offset(5, 0));
      await tester.pump();
      expect(calls.last.method, 'beginArmDrag');
      await pointer.up();
      NativeDragRegistry.release(id);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Windows mouse drag keeps clicks and shares the local target', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
    );
    var taps = 0, exports = 0, committed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDragSource(
          filename: 'fixture.dlnote',
          prepareFile: () async {
            exports++;
            return Uint8List.fromList([1]);
          },
          localTarget: (origin, point, commit) {
            committed = commit;
            return point != null;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.tapAt(const Offset(200, 200), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(taps, 1);
    expect(calls.map((call) => call.method), ['armDrag', 'disarmDrag']);
    calls.clear();
    final pointer = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final id = (calls.first.arguments as Map)['id'] as String;
    await pointer.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(calls.map((call) => call.method), ['armDrag']);
    await pointer.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(calls.last.method, 'beginArmDrag');
    expect(exports, 0);
    expect(NativeDragRegistry.target(id, const Offset(300, 250), true), true);
    expect(committed, true);
    await pointer.up();
    NativeDragRegistry.release(id);
    expect(taps, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows object export requires the full stationary hold', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDragSource(
          text: 'drag text',
          hold: const Duration(seconds: 2),
          child: const SizedBox.expand(),
        ),
      ),
    );
    final early = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
    );
    await early.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(calls.map((call) => call.method), ['armDrag', 'disarmDrag']);
    await early.up();
    calls.clear();
    final held = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final id = (calls.first.arguments as Map)['id'] as String;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2050)),
    );
    await held.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(calls.map((call) => call.method), ['armDrag', 'beginArmDrag']);
    await held.up();
    NativeDragRegistry.release(id);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('native drag shares an in-flight file read and can retry later', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
    );
    var reads = 0;
    final reading = Completer<Uint8List?>();
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDragSource(
          filename: 'figure.png',
          mimeType: 'image/png',
          prepareFile: () {
            reads++;
            if (reads == 1) return reading.future;
            if (reads == 2) return Future.error(StateError('receiver retry'));
            return Future.value(Uint8List.fromList([4]));
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
    final gesture = await tester.startGesture(const Offset(240, 240));
    await tester.pump();
    final id = (calls.single.arguments as Map)['id'] as String;
    NativeDragRegistry.retain(id);
    expect(reads, 0);

    final file = NativeDragRegistry.prepare(id);
    final image = NativeDragRegistry.prepare(id);
    expect(reads, 1);
    final bytes = Uint8List.fromList([1, 2, 3]);
    reading.complete(bytes);
    expect(await file, same(bytes));
    expect(await image, same(bytes));
    await expectLater(NativeDragRegistry.prepare(id), throwsStateError);
    expect(await NativeDragRegistry.prepare(id), [4]);
    expect(reads, 3, reason: 'Completed buffers are not retained by the drag');
    await gesture.up();
    NativeDragRegistry.release(id);
    expect(await NativeDragRegistry.prepare(id), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'selected object arms only at its body and early motion cancels export',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          NativeDragRegistry.channel,
          null,
        ),
      );
      var taps = 0;
      const body = Rect.fromLTRB(200, 200, 500, 450);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NativeDragSource(
              text: '可编辑文字',
              hold: const Duration(seconds: 2),
              hitTest: (point) => body.contains(point) ? body : null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.tapAt(const Offset(150, 150));
      expect(calls, isEmpty);
      await tester.tapAt(body.center);
      expect(taps, 2);
      expect(calls.last.method, 'disarmDrag');

      calls.clear();
      final gesture = await tester.startGesture(
        body.center,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(calls.single.method, 'armDrag');
      expect(calls.single.arguments['holdMs'], 2000);
      expect(calls.single.arguments['text'], '可编辑文字');
      await gesture.moveBy(const Offset(3, 0));
      await tester.pump();
      expect(calls.single.method, 'armDrag');
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump();
      expect(calls.last.method, 'disarmDrag');
      await tester.pump(const Duration(seconds: 3));
      await gesture.moveBy(const Offset(20, 0));
      await gesture.up();
      expect(calls.map((call) => call.method), ['armDrag', 'disarmDrag']);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'retained native session starts and ends once after source disposal; export stays lazy',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          NativeDragRegistry.channel,
          null,
        ),
      );
      var starts = 0, ends = 0, reads = 0;
      final bytes = Uint8List.fromList([1, 2, 3]);
      await tester.pumpWidget(
        MaterialApp(
          home: NativeDragSource(
            filename: 'original.dlnote',
            prepareFile: () async {
              reads++;
              return bytes;
            },
            onStarted: (_) => starts++,
            onEnded: () => ends++,
            localTarget: (_, _, _) => true,
            child: const SizedBox.expand(),
          ),
        ),
      );
      final press = await tester.startGesture(const Offset(200, 200));
      await tester.pump();
      final id = (calls.single.arguments as Map)['id'] as String;
      NativeDragRegistry.retain(id);
      NativeDragRegistry.started(id);
      NativeDragRegistry.started(id);
      expect(starts, 1);
      expect(reads, 0);
      await tester.pumpWidget(const SizedBox());
      expect(ends, 0);
      expect(NativeDragRegistry.target(id, Offset.zero, false), true);
      expect(await NativeDragRegistry.prepare(id), same(bytes));
      expect(reads, 1);
      NativeDragRegistry.ended(id);
      NativeDragRegistry.ended(id);
      expect(ends, 1);
      expect(NativeDragRegistry.target(id, Offset.zero, true), false);
      NativeDragRegistry.started(id);
      expect(starts, 1);
      NativeDragRegistry.release(id);
      await press.up();
    },
  );
  testWidgets(
    'native session accepts one commit but keeps rejected drops retryable',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          NativeDragRegistry.channel,
          null,
        ),
      );
      var accepts = false, commits = 0, starts = 0, ends = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: NativeDragSource(
            filename: 'single.dlnote',
            prepareFile: () async => Uint8List.fromList([1]),
            onStarted: (_) => starts++,
            onEnded: () => ends++,
            localTarget: (_, point, commit) {
              if (commit && accepts) commits++;
              return accepts && point != null;
            },
            child: const SizedBox.expand(),
          ),
        ),
      );
      final press = await tester.startGesture(
        const Offset(240, 240),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      final id = (calls.single.arguments as Map)['id'] as String;
      NativeDragRegistry.retain(id);
      NativeDragRegistry.started(id);
      expect(NativeDragRegistry.target(id, Offset.zero, true), false);
      accepts = true;
      expect(NativeDragRegistry.target(id, null, false), false);
      expect(NativeDragRegistry.target(id, Offset.zero, false), true);
      expect(NativeDragRegistry.target(id, Offset.zero, true), true);
      expect(NativeDragRegistry.target(id, Offset.zero, true), false);
      expect(commits, 1);
      expect(starts, 1);
      NativeDragRegistry.ended(id);
      NativeDragRegistry.ended(id);
      expect(ends, 1);
      NativeDragRegistry.release(id);
      await press.up();
      await tester.pumpWidget(const SizedBox());
    },
  );
}

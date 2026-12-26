import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/external_drop_native.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';

class _DropChannel {
  _DropChannel(this.binding, String name) : channel = MethodChannel(name) {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      if (call.method == 'enable') {
        receiver = (call.arguments as Map)['receiver'] as int;
      }
      return null;
    });
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
  }

  final TestWidgetsFlutterBinding binding;
  final MethodChannel channel;
  final calls = <String>[];
  int? receiver;

  Future<Object?> call(String method, Object arguments) async {
    const codec = StandardMethodCodec();
    Object? reply;
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (data) => reply = data == null ? null : codec.decodeEnvelope(data),
    );
    return reply;
  }

  Future<Object?> begin({int? receiverId}) =>
      call('dropBegin', {'receiver': receiverId ?? receiver, 'x': 20, 'y': 20});

  Future<Object?> drop(String text) => call('dropBatch', {
    'receiver': receiver,
    'items': [
      {'x': 20, 'y': 20, 'text': text},
    ],
  });
}

// Mirrors Flutter's multi-view test fixture without creating a native window.
class _WindowView extends TestFlutterView {
  _WindowView(ui.FlutterView view, this.viewId)
    : super(
        view: view,
        platformDispatcher: view.platformDispatcher as TestPlatformDispatcher,
        display: view.display as TestDisplay,
      );

  @override
  final int viewId;

  @override
  void render(ui.Scene scene, {ui.Size? size}) {}

  @override
  void updateSemantics(ui.SemanticsUpdate update) {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows receiver stacks restore only their own window', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final primary = _DropChannel(binding, 'lightweight_notes/drop');
    final child = _DropChannel(binding, 'lightweight_notes/drop/7');
    final deliveries = <String>[];
    ExternalDropReceiver receiver(int viewId, String label) {
      final value = ExternalDropReceiver(
        viewId: viewId,
        accept: (_) => true,
        onBegin: (_) => true,
        onError: (message) => fail(message),
        onDrop: (items, _) async =>
            deliveries.add('$label:${items.single.text}'),
      );
      addTearDown(value.dispose);
      return value;
    }

    final main = receiver(0, 'main');
    final mainId = primary.receiver;
    receiver(7, 'child');
    final childId = child.receiver;
    final overlay = receiver(7, 'overlay');
    expect(primary.receiver, mainId);
    expect(await child.begin(receiverId: childId), false);
    expect(await primary.begin(), true);
    expect(await primary.drop('one'), true);
    expect(await child.begin(), true);
    expect(await child.drop('two'), true);
    overlay.dispose();
    expect(child.receiver, childId);
    expect(primary.calls, ['enable']);
    expect(await child.begin(), true);
    expect(await child.drop('three'), true);
    main.dispose();
    expect(primary.calls.last, 'disable');
    expect(child.calls, ['enable', 'enable', 'enable']);
    expect(await child.begin(), true);
    expect(await child.drop('four'), true);
    expect(deliveries, [
      'main:one',
      'overlay:two',
      'child:three',
      'child:four',
    ]);
  });

  test('non-Windows receivers retain the original shared channel', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final primary = _DropChannel(binding, 'lightweight_notes/drop');
    final receiver = ExternalDropReceiver(
      viewId: 7,
      accept: (_) => true,
      onBegin: (_) => true,
      onError: (message) => fail(message),
      onDrop: (_, _) async {},
    );
    addTearDown(receiver.dispose);
    expect(primary.calls, ['enable']);
    expect(await primary.begin(), true);
    expect(await primary.drop('same channel'), true);
  });

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.iOS,
    TargetPlatform.android,
  ]) {
    testWidgets('$platform drag uses its view channel through disposal', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const primary = MethodChannel('lightweight_notes/drop');
      const child = MethodChannel('lightweight_notes/drop/37');
      final primaryCalls = <MethodCall>[];
      final childCalls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        primary,
        (call) async => primaryCalls.add(call),
      );
      messenger.setMockMethodCallHandler(
        child,
        (call) async => childCalls.add(call),
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(primary, null);
        messenger.setMockMethodCallHandler(child, null);
      });
      final view = _WindowView(tester.view, 37);
      await tester.pumpWidget(
        View(
          view: view,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: NativeDragSource(
              text: 'window text',
              child: SizedBox.expand(),
            ),
          ),
        ),
        wrapWithView: false,
      );
      final pointer = await tester.startGesture(
        const Offset(100, 100),
        kind: PointerDeviceKind.mouse,
        view: view,
      );
      await tester.pump();
      await pointer.moveBy(const Offset(30, 0));
      await tester.pump();
      final expected = platform == TargetPlatform.windows
          ? childCalls
          : primaryCalls;
      final other = platform == TargetPlatform.windows
          ? primaryCalls
          : childCalls;
      expect(expected.first.method, 'armDrag');
      if (platform != TargetPlatform.iOS) {
        expect(expected.last.method, 'beginArmDrag');
      }
      final id = (expected.first.arguments as Map)['id'] as String;
      await tester.pumpWidget(const SizedBox());
      expect(expected.last.method, 'disarmDrag');
      expect(other, isEmpty);
      NativeDragRegistry.release(id);
      await pointer.up();
      expect(tester.takeException(), isNull);
    });
  }
}

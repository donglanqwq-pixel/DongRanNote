import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/pencil_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/pencil');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'native tool switch forwards the Lucide glyph, label and theme',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'showToolSwitch' ? true : null;
      });
      final bridge = PencilBridge(channel: channel);
      expect(
        await bridge.showToolSwitch(codePoint: 0xe123, label: '橡皮', dark: true),
        isTrue,
      );
      expect(calls.single.method, 'showToolSwitch');
      expect(calls.single.arguments, {
        'codePoint': 0xe123,
        'label': '橡皮',
        'dark': true,
      });
      await bridge.hideToolSwitch();
      expect(calls.last.method, 'hideToolSwitch');
      await bridge.dispose();
    },
  );

  test(
    'unavailable and failed native presentation return false safely',
    () async {
      final bridge = PencilBridge(channel: channel);
      for (final failure in <Object?>[
        null,
        MissingPluginException(),
        PlatformException(code: 'view_unavailable'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          if (failure != null) throw failure;
          return null;
        });
        expect(
          await bridge.showToolSwitch(
            codePoint: 0xe123,
            label: '笔',
            dark: false,
          ),
          isFalse,
        );
        await bridge.hideToolSwitch();
      }
      await bridge.dispose();
    },
  );

  test('dispose hides once and prevents later presentation', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return true;
    });
    final bridge = PencilBridge(channel: channel);
    await bridge.dispose();
    await bridge.dispose();
    expect(
      await bridge.showToolSwitch(codePoint: 0xe123, label: '笔', dark: false),
      isFalse,
    );
    expect(calls, ['hideToolSwitch']);
  });

  test('delayed disposal cannot clear the next editor event handler', () async {
    final hideStarted = Completer<void>();
    final finishHide = Completer<void>();
    var hides = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capabilities') return <String, Object>{};
      if (call.method == 'hideToolSwitch' && hides++ == 0) {
        hideStarted.complete();
        await finishHide.future;
      }
      return null;
    });
    final first = PencilBridge(channel: channel);
    final next = PencilBridge(channel: channel);
    var firstEvents = 0;
    var nextEvents = 0;
    final firstSubscription = first.doubleTaps.listen((_) => firstEvents++);
    final nextSubscription = next.doubleTaps.listen((_) => nextEvents++);
    await first.initialize();
    final disposing = first.dispose();
    await hideStarted.future;
    await next.initialize();
    finishHide.complete();
    await disposing;

    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('doubleTap'),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(nextEvents, 1);
    expect(firstEvents, 0);

    await firstSubscription.cancel();
    await nextSubscription.cancel();
    await next.dispose();
  });
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_apple_engine_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/sync_engine');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'borrows the original host scope and releases the exact scope once',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'acquire' ? 0x454f000000000001 : null;
      });
      final bridge = NoteSyncAppleEngineBridge();
      expect(await bridge.acquire(), 0x454f000000000001);
      expect(await bridge.acquire(), bridge.scope);
      expect(calls.length, 1);
      await bridge.releaseAfterRuntimeExit();
      await bridge.releaseAfterRuntimeExit();
      expect(calls.length, 2);
      expect(calls.last.method, 'releaseDrained');
      expect(calls.last.arguments, {'scope': 0x454f000000000001});
      expect(() => bridge.scope, throwsStateError);
    },
  );

  test('BUSY keeps the original scope for an explicit close retry', () async {
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'acquire') return 123;
      if (attempts++ == 0) throw PlatformException(code: 'scope_close_failed');
      expect(call.arguments, {'scope': 123});
      return null;
    });
    final bridge = NoteSyncAppleEngineBridge();
    await bridge.acquire();
    await expectLater(
      bridge.releaseAfterRuntimeExit(),
      throwsA(isA<PlatformException>()),
    );
    expect(bridge.scope, 123);
    await bridge.releaseAfterRuntimeExit();
    expect(attempts, 2);
  });

  test(
    'missing SDK and rejected host scope never manufacture an owner',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => 0);
      final invalid = NoteSyncAppleEngineBridge();
      await expectLater(invalid.acquire(), throwsStateError);
      expect(() => invalid.scope, throwsStateError);
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'sdk_unavailable');
      });
      await expectLater(
        NoteSyncAppleEngineBridge().acquire(),
        throwsA(isA<PlatformException>()),
      );
    },
  );
}

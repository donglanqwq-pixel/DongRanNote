import 'dart:async';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_apple_transfer_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/transfer_execution');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late NoteSyncAppleTransferBridge bridge;
  late ReceivePort requests;
  late StreamSubscription<dynamic> subscription;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'attach' ? <String>[] : null;
    });
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async {},
      resume: () async {},
    );
    requests = ReceivePort();
    subscription = requests.listen(
      (request) => unawaited(bridge.forward(request as Map)),
    );
  });
  tearDown(() async {
    await bridge.detachAfterRuntimeExit();
    await subscription.cancel();
    requests.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'original task begins once and only explicit drained finish releases it',
    () async {
      await bridge.attach();
      final client = NoteSyncAppleTransferClient(requests.sendPort);
      await client.begin('note-export_original', 4096);
      await client.begin('note-export_original', 4096);
      expect(client.identifiers, {'note-export_original'});
      expect(calls.where((c) => c.method == 'begin').length, 1);
      expect(calls.last.arguments, {
        'identifier': 'note-export_original',
        'totalBytes': 4096,
      });
      // A queued/RECEIVE or NEED_ATTACHMENTS result makes no finish call.
      expect(calls.any((c) => c.method == 'finish'), false);
      await client.finish('note-export_original', success: true);
      expect(calls.last.arguments, {
        'identifier': 'note-export_original',
        'success': true,
        'drained': true,
      });
      expect(client.identifiers, isEmpty);
      await client.finish('note-export_original', success: true);
      expect(calls.where((c) => c.method == 'finish').length, 1);
    },
  );

  test(
    'native denial does not fabricate a lease or replace the original ID',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'transfer_not_started');
      });
      final client = NoteSyncAppleTransferClient(requests.sendPort);
      await expectLater(client.begin('original', 42), throwsStateError);
      expect(client.identifiers, isEmpty);
    },
  );

  test(
    'normal drain ends execution protection without cancelling SDK tasks',
    () async {
      final client = NoteSyncAppleTransferClient(requests.sendPort);
      await client.begin('first-original', 42);
      await client.begin('second-original', 43);
      await client.finishAfterDrain();
      expect(calls.map((c) => c.method), [
        'begin',
        'begin',
        'finish',
        'finish',
      ]);
      expect(client.identifiers, isEmpty);
      expect(calls.last.arguments, {
        'identifier': 'second-original',
        'success': false,
        'drained': true,
      });
    },
  );

  test(
    'only real unique bytes from every original target are reported',
    () async {
      final client = NoteSyncAppleTransferClient(requests.sendPort);
      await client.begin('original', 0);
      await client.reportObservedBytes('original', [null]);
      await client.reportObservedBytes('original', [
        (totalBytes: 10, sentUniqueBytes: 4, sentWireBytes: 40),
        null,
      ]);
      expect(calls.where((c) => c.method == 'progress'), isEmpty);
      await client.reportObservedBytes('original', [
        (totalBytes: 10, sentUniqueBytes: 4, sentWireBytes: 40),
        (totalBytes: 10, sentUniqueBytes: 6, sentWireBytes: 60),
      ]);
      expect(calls.last.arguments, {
        'identifier': 'original',
        'completedBytes': 10,
        'totalBytes': 20,
      });
      await client.reportObservedBytes('original', [
        (totalBytes: 10, sentUniqueBytes: 10, sentWireBytes: 100),
      ]);
      expect(client.identifiers, {'original'});
      expect(calls.any((c) => c.method == 'finish'), false);
      await client.finish('original', success: true);
    },
  );

  test(
    'expiration returns promptly and serializes checkpoint before resume',
    () async {
      final drained = Completer<void>();
      final events = <String>[];
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async {
          events.add('checkpoint');
          await drained.future;
        },
        resume: () async {
          events.add('resume');
        },
      );
      await bridge.attach();
      Future<void> event(String method) async {
        final acknowledged = Completer<void>();
        // Deliver an actual platform-to-Dart channel event, not a direct callback.
        // ignore: deprecated_member_use
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, ['original']),
          ),
          (_) => acknowledged.complete(),
        );
        await acknowledged.future;
      }

      await event('checkpointRequired').timeout(const Duration(seconds: 1));
      await event('resumeAvailable');
      expect(events, ['checkpoint']);
      var detached = false;
      final detach = bridge.detachAfterRuntimeExit().then(
        (_) => detached = true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(detached, false);
      drained.complete();
      await detach;
      expect(events, ['checkpoint', 'resume']);
    },
  );

  test('an outstanding native checkpoint is applied on attach', () async {
    var checkpointed = false;
    messenger.setMockMethodCallHandler(channel, (_) async => ['original']);
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async => checkpointed = true,
      resume: () async => fail('attach is not a new foreground send'),
    );
    await bridge.attach();
    expect(checkpointed, true);
  });
}

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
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

  test(
    'resume during attach cannot be overwritten by the old checkpoint',
    () async {
      final attaching = Completer<void>();
      final snapshot = Completer<List<String>>();
      final events = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'attach');
        attaching.complete();
        return snapshot.future;
      });
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async => events.add('checkpoint'),
        resume: () async => events.add('resume'),
      );
      final started = bridge.attach();
      await attaching.future;
      // The native attach already read a checkpoint. The foreground event
      // reaches the isolate while the method reply is still in flight.
      await event('resumeAvailable').timeout(const Duration(seconds: 1));
      snapshot.complete(['original']);
      await started;
      await bridge.detachAfterRuntimeExit();
      expect(events, ['checkpoint', 'resume']);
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

  // Keep the bridge's Future chain and its disposal in the same fake-async
  // zone. The outer package:test tearDown only owns the real-zone bridge.
  void executionTest(
    String name,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(name, (tester) async {
      final outerBridge = bridge;
      try {
        await body(tester);
      } finally {
        try {
          await bridge.detachAfterRuntimeExit();
        } finally {
          bridge = outerBridge;
        }
      }
    });
  }

  executionTest(
    'failed resume retries without another unlock and deduplicates',
    (tester) async {
      var attempts = 0;
      var paused = false;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async => paused = true,
        resume: () async {
          attempts++;
          if (attempts == 1) throw StateError('temporary SDK busy');
          paused = false;
        },
      );
      await bridge.attach();
      await event('checkpointRequired');
      await tester.pump();
      await expectLater(bridge.resumeExecution(), throwsStateError);
      await event('resumeAvailable');
      await bridge.resumeExecution();
      expect(attempts, 1);
      expect(paused, true);
      await tester.pump(const Duration(milliseconds: 499));
      expect(attempts, 1);
      await tester.pump(const Duration(milliseconds: 1));
      expect(attempts, 2);
      expect(paused, false);
      await event('resumeAvailable');
      await bridge.resumeExecution();
      expect(attempts, 2);
    },
  );

  executionTest('new checkpoint cancels the old retry until a new resume', (
    tester,
  ) async {
    var attempts = 0;
    final events = <String>[];
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async => events.add('checkpoint'),
      resume: () async {
        events.add('resume');
        if (++attempts == 1) throw StateError('temporary SDK busy');
      },
    );
    await bridge.attach();
    await event('checkpointRequired');
    await tester.pump();
    await expectLater(bridge.resumeExecution(), throwsStateError);
    await event('checkpointRequired');
    await tester.pump(const Duration(seconds: 10));
    expect(events, ['checkpoint', 'resume', 'checkpoint']);
    await event('resumeAvailable');
    await tester.pump();
    expect(attempts, 2);
  });

  for (final stop in ['detach', 'drain', 'leave foreground']) {
    executionTest('$stop invalidates a failed resume retry', (tester) async {
      var attempts = 0;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async {},
        resume: () async {
          attempts++;
          throw StateError('temporary SDK busy');
        },
      );
      await bridge.attach();
      await event('checkpointRequired');
      await tester.pump();
      await expectLater(bridge.resumeExecution(), throwsStateError);
      if (stop == 'detach') {
        await bridge.detachAfterRuntimeExit();
      } else if (stop == 'drain') {
        bridge.beginDrain();
      } else {
        bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
      }
      await tester.pump(const Duration(seconds: 10));
      expect(attempts, 1);
    });
  }

  executionTest('resume retries are bounded at 500ms, 2s and 5s', (
    tester,
  ) async {
    var attempts = 0;
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async {},
      resume: () async {
        attempts++;
        throw StateError('SDK unavailable');
      },
    );
    await bridge.attach();
    await event('checkpointRequired');
    await tester.pump();
    await expectLater(bridge.resumeExecution(), throwsStateError);
    for (final delay in [
      const Duration(milliseconds: 500),
      const Duration(seconds: 2),
      const Duration(seconds: 5),
    ]) {
      final previous = attempts;
      await tester.pump(delay);
      expect(attempts, previous + 1);
    }
    await tester.pump(const Duration(minutes: 1));
    expect(attempts, 4);
  });

  executionTest(
    'known BUSY keeps retrying in foreground until the sixth attempt',
    (tester) async {
      final busy = StateError('known SDK busy');
      var attempts = 0;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async {},
        resume: () async {
          if (++attempts < 6) throw busy;
        },
        isBusy: (error) => identical(error, busy),
      );
      await bridge.attach();
      bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await event('checkpointRequired');
      await tester.pump();
      await expectLater(bridge.resumeExecution(), throwsStateError);
      for (final delay in [
        const Duration(milliseconds: 500),
        const Duration(seconds: 2),
        const Duration(seconds: 5),
        const Duration(seconds: 15),
        const Duration(seconds: 15),
      ]) {
        final previous = attempts;
        await tester.pump(delay - const Duration(milliseconds: 1));
        expect(attempts, previous);
        await event('resumeAvailable');
        await bridge.resumeExecution();
        expect(attempts, previous);
        await tester.pump(const Duration(milliseconds: 1));
        expect(attempts, previous + 1);
      }
      expect(attempts, 6);
      expect(bridge.checkpointRequestedRebind, true);
      await event('resumeAvailable');
      await bridge.resumeExecution();
      await tester.pump(const Duration(minutes: 1));
      expect(attempts, 6);
    },
  );

  for (final stop in ['checkpoint', 'leave foreground', 'drain', 'detach']) {
    executionTest('$stop cancels the slow known-BUSY retry', (tester) async {
      final busy = StateError('known SDK busy');
      var attempts = 0;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async {},
        resume: () async {
          attempts++;
          throw busy;
        },
        isBusy: (error) => identical(error, busy),
      );
      await bridge.attach();
      bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await event('checkpointRequired');
      await tester.pump();
      await expectLater(bridge.resumeExecution(), throwsStateError);
      for (final delay in [
        const Duration(milliseconds: 500),
        const Duration(seconds: 2),
        const Duration(seconds: 5),
      ]) {
        await tester.pump(delay);
      }
      expect(attempts, 4);
      await tester.pump(const Duration(seconds: 14));
      if (stop == 'checkpoint') {
        await event('checkpointRequired');
      } else if (stop == 'leave foreground') {
        bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
        bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
      } else if (stop == 'drain') {
        bridge.beginDrain();
      } else {
        await bridge.detachAfterRuntimeExit();
      }
      await tester.pump(const Duration(minutes: 1));
      expect(attempts, 4);
      expect(bridge.checkpointRequestedRebind, false);
    });
  }

  executionTest('non-BUSY failure retains its retry limit with a classifier', (
    tester,
  ) async {
    var attempts = 0;
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async {},
      resume: () async {
        attempts++;
        throw StateError('unavailable, not classified as BUSY');
      },
      isBusy: (_) => false,
    );
    await bridge.attach();
    bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await event('checkpointRequired');
    await tester.pump();
    await expectLater(bridge.resumeExecution(), throwsStateError);
    for (final delay in [
      const Duration(milliseconds: 500),
      const Duration(seconds: 2),
      const Duration(seconds: 5),
    ]) {
      await tester.pump(delay);
    }
    await tester.pump(const Duration(minutes: 1));
    expect(attempts, 4);
    expect(bridge.checkpointRequestedRebind, false);
  });

  executionTest(
    'late Flutter foreground preserves the native checkpoint rebind',
    (tester) async {
      var attempts = 0;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async {},
        resume: () async => attempts++,
      );
      await bridge.attach();
      bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
      bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
      await event('checkpointRequired');
      await tester.pump();
      expect(bridge.checkpointRequestedRebind, false);
      await event('resumeAvailable');
      await tester.pump();
      expect(attempts, 1);
      expect(bridge.checkpointRequestedRebind, true);
      await tester.pump(const Duration(seconds: 3));
      bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
      bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
      bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await bridge.resumeExecution();
      expect(bridge.checkpointRequestedRebind, true);
      expect(attempts, 1);

      // A genuine later suspension has no native checkpoint: the runtime must
      // perform its ordinary foreground rebind rather than reuse the old flag.
      bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
      bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
      bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(bridge.checkpointRequestedRebind, false);
      bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
      bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
      bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await bridge.resumeExecution();
      expect(bridge.checkpointRequestedRebind, false);
      expect(attempts, 1);
    },
  );

  executionTest(
    'old in-flight resume cannot consume a later suspension checkpoint',
    (tester) async {
      final oldResume = Completer<void>();
      var attempts = 0;
      var checkpoints = 0;
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async => checkpoints++,
        resume: () async {
          if (++attempts == 1) await oldResume.future;
        },
      );
      try {
        await bridge.attach();
        bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
        bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
        await event('checkpointRequired');
        await tester.pump();
        await event('resumeAvailable');
        await tester.pump();
        expect(attempts, 1);
        expect(bridge.checkpointRequestedRebind, false);
        bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
        bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
        bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);

        bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
        bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
        bridge.didChangeAppLifecycleState(AppLifecycleState.paused);
        await event('checkpointRequired');
        oldResume.complete();
        await tester.pump();
        expect(checkpoints, 2);
        expect(bridge.checkpointRequestedRebind, false);
        await event('resumeAvailable');
        await tester.pump();
        expect(attempts, 2);
        expect(bridge.checkpointRequestedRebind, true);
        bridge.didChangeAppLifecycleState(AppLifecycleState.hidden);
        bridge.didChangeAppLifecycleState(AppLifecycleState.inactive);
        bridge.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await bridge.resumeExecution();
        expect(attempts, 2);
        expect(bridge.checkpointRequestedRebind, true);
      } finally {
        if (!oldResume.isCompleted) oldResume.complete();
      }
    },
  );

  test('Flutter and native resume share attach and checkpoint order', () async {
    final attaching = Completer<void>();
    final snapshot = Completer<List<String>>();
    final resuming = Completer<void>();
    final events = <String>[];
    messenger.setMockMethodCallHandler(channel, (_) async {
      attaching.complete();
      return snapshot.future;
    });
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async => events.add('checkpoint'),
      resume: () async {
        events.add('resume');
        await resuming.future;
      },
    );
    final attached = bridge.attach();
    await attaching.future;
    final flutterResume = bridge.resumeExecution();
    await event('resumeAvailable');
    snapshot.complete(['original']);
    await attached;
    await Future<void>.delayed(Duration.zero);
    expect(events, ['checkpoint', 'resume']);
    await event('checkpointRequired');
    resuming.complete();
    await flutterResume;
    // A later checkpoint remains the final state; no old retry can revive it.
    await bridge.detachAfterRuntimeExit();
    expect(events, ['checkpoint', 'resume', 'checkpoint']);
  });

  test('foreground before attach waits for its checkpoint snapshot', () async {
    final events = <String>[];
    messenger.setMockMethodCallHandler(channel, (_) async => ['original']);
    bridge = NoteSyncAppleTransferBridge(
      checkpoint: () async => events.add('checkpoint'),
      resume: () async => events.add('resume'),
    );
    final foreground = bridge.resumeExecution();
    final duplicate = bridge.resumeExecution();
    expect(identical(foreground, duplicate), true);
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
    await bridge.attach();
    await foreground;
    expect(events, ['checkpoint', 'resume']);
  });

  test(
    'startup failure detaches without an attach or a pending retry',
    () async {
      bridge = NoteSyncAppleTransferBridge(
        checkpoint: () async => fail('startup never attached'),
        resume: () async => fail('startup never attached'),
      );
      final foreground = bridge.resumeExecution();
      bridge.beginDrain();
      await bridge.detachAfterRuntimeExit().timeout(const Duration(seconds: 1));
      await foreground;
    },
  );
}

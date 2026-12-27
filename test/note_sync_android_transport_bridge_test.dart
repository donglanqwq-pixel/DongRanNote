import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_android_attachments.dart';
import 'package:lightweight_notes/platform/note_sync_android_transport_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/sync_transport');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const work = (centerId: 9007199254740993, storeId: 9007199254740995);
  const scope = <String, Object?>{
    'spaceId': nativeFileInboxSpace,
    'batchId': 'original-file',
    'deviceId': 'device',
    'applicationId': 'app',
    'installationId': 'install',
  };
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'borrows exact 64-bit work and preserves native dispatch decisions',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {
          'attempted': false,
          'transportStatus': 6,
          'peerStatus': -1,
          'directoryCacheStatus': 0,
          'retryAfterMs': 0,
          'waitingAuthorization': 2,
          'waitingRecovery': 3,
          'unplanned': 4,
          'moreToScan': true,
        };
      });
      final bridge = NoteSyncAndroidTransportBridge();
      final report = await bridge.pump(
        (centerId: 9007199254740993, storeId: 9007199254740995),
        'group',
        53180,
      );
      expect(calls.single.arguments, {
        'centerId': 9007199254740993,
        'storeId': 9007199254740995,
        'groupId': 'group',
        'attachmentPort': 53180,
      });
      expect(report.attempted, isFalse);
      expect(report.retryAfterMs, 0); // scanning need not attempt a send
      expect(report.waitingRecovery, 3);
      expect(report.waitingAuthorization, 2);
      expect(report.moreToScan, isTrue);
    },
  );

  test('single source binding has no control listener and preserves original request', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'openBinding') {
        return {'bindingId': 7, 'attachmentPort': 51882};
      }
      if (call.method == 'pumpFile') {
        return {
          'attempted': true,
          'transportStatus': 0,
          'peerStatus': 0,
          'directoryCacheStatus': 0,
          'retryAfterMs': 100,
          'waitingAuthorization': 0,
          'waitingRecovery': 0,
          'unplanned': 0,
          'moreToScan': false,
        };
      }
      return null;
    });
    final bridge = NoteSyncAndroidTransportBridge();
    final binding = await bridge.openBinding(
      work: work,
      group: 'group',
      address: '192.0.2.1',
      attachmentPort: 0,
    );
    expect(binding.bindingId, 7);
    expect(binding.attachmentPort, 51882);
    expect((calls.single.arguments as Map).containsKey('controlPort'), isFalse);
    final report = await bridge.pumpFile(
      work,
      'group',
      binding.attachmentPort,
      'original-file',
    );
    expect(report.retryAfterMs, 100);
    expect(calls.last.arguments, {
      'centerId': work.centerId,
      'storeId': work.storeId,
      'groupId': 'group',
      'attachmentPort': 51882,
      'requestId': 'original-file',
    });
    await bridge.closeBinding(binding.bindingId);
    expect(() => bridge.updateAttachmentScopes(7, [scope]), throwsStateError);
  });

  test(
    'attachment source rejects notebook grants and every incomplete target',
    () async {
      var nativeCalls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        nativeCalls++;
        return null;
      });
      final sources = NoteAndroidAttachments(
        NoteSyncAndroidTransportBridge(),
        7,
        (_) {},
      );
      for (final invalid in [
        {...scope, 'spaceId': 'library'},
        for (final field in [
          'batchId',
          'deviceId',
          'applicationId',
          'installationId',
        ])
          {...scope, field: ''},
      ]) {
        await expectLater(sources.update([invalid]), throwsArgumentError);
      }
      expect(nativeCalls, 0);
      await sources.close();
    },
  );

  test(
    'one file source revokes grants without waiting for an active download',
    () async {
      final listener = Completer<void>();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'serveAttachment') await listener.future;
        return null;
      });
      final sources = NoteAndroidAttachments(
        NoteSyncAndroidTransportBridge(),
        7,
        (e) => fail('$e'),
      );
      await sources.update([scope]);
      await sources.update([]);
      expect(calls.map((c) => c.method), [
        'updateAttachmentScopes',
        'serveAttachment',
        'updateAttachmentScopes',
      ]);
      expect(calls[1].arguments, {'bindingId': 7});
      expect(calls.last.arguments, {
        'bindingId': 7,
        'revision': 2,
        'allowed': [],
      });
      var closed = false;
      final closing = sources.close().then((_) => closed = true);
      expect(closed, isFalse);
      listener.complete();
      await closing;
      expect(closed, isTrue);
      expect(sources.failed, isFalse);
    },
  );

  test('late scope reply cannot reactivate revoked files', () async {
    final previous = Completer<void>();
    var serves = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'serveAttachment') {
        serves++;
        return null;
      }
      if ((call.arguments as Map)['revision'] == 1) await previous.future;
      return null;
    });
    final sources = NoteAndroidAttachments(
      NoteSyncAndroidTransportBridge(),
      7,
      (e) => fail('$e'),
    );
    final adding = sources.update([scope]);
    await sources.update([]);
    previous.complete();
    await adding;
    await sources.close();
    expect(serves, 0);
  });

  test('native failures retain status and closure waits for drain', () async {
    final drain = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'drain') return drain.future;
      throw PlatformException(
        code: 'transport_failed',
        details: {'status': 20},
      );
    });
    final bridge = NoteSyncAndroidTransportBridge();
    await expectLater(
      bridge.pump(work, 'group', 0),
      throwsA(
        isA<GlobalSendNativeException>().having((e) => e.status, 'status', 20),
      ),
    );
    var closed = false;
    final closing = bridge.close().then((_) => closed = true);
    await expectLater(
      bridge.pumpFile(work, 'group', 0, 'original-file'),
      throwsStateError,
    );
    expect(closed, isFalse);
    drain.complete();
    await closing;
    expect(closed, isTrue);
    await bridge.close();
  });
}

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_android_transport_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/sync_transport');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'default startup asks Android for a network with a map payload',
    () async {
      final bridge = NoteSyncAndroidTransportBridge();
      final modes = <NativeSyncMode>[];
      var androidNetwork = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'mobileNetwork');
        // Kotlin wraps all ordinary requests in NotesSyncTransportValues.
        if (call.arguments is! Map) {
          throw PlatformException(code: 'invalid_arguments');
        }
        expect(call.arguments, isEmpty);
        return androidNetwork;
      });

      expect(
        bridge.mobile.updateNetwork(await bridge.mobileNetwork(), modes.add),
        isTrue,
      );
      expect(bridge.mobile.allowDirect, isTrue);
      androidNetwork = 0x100000001;
      expect(
        bridge.mobile.updateNetwork(await bridge.mobileNetwork(), modes.add),
        isTrue,
      );
      expect(bridge.mobile.allowDirect, isFalse);
      expect(bridge.mobile.permittedNetwork, androidNetwork);
      expect(modes, [NativeSyncMode.auto, NativeSyncMode.paused]);
    },
  );

  test('cellular sync grants only the tapped queue and one receipt sweep', () {
    final policy = NoteMobileSyncPolicy();
    final modes = <NativeSyncMode>[];
    policy.updateNetwork(71, modes.add);
    expect(policy.allowDirect, isFalse);
    expect(policy.allowRelayPoll, isFalse);
    expect(policy.allowAttachment({'spaceId': nativeFileInboxSpace}), isTrue);
    expect(
      policy.allowAttachment({'spaceId': 'library', 'batchId': 'a'}),
      isFalse,
    );
    policy.beginManual(['a'], modes.add);
    final round = policy.round;
    expect(policy.allowDirect, isTrue);
    expect(
      policy.allowAttachment({'spaceId': 'library', 'batchId': 'a'}),
      isTrue,
    );
    policy.updateNetwork(71, modes.add);
    expect(
      policy.allowAttachment({'spaceId': 'library', 'batchId': 'b'}),
      isFalse,
    );
    policy.finishPage(round, hasMore: true, needsProof: false);
    expect(policy.allowRelayPoll, isTrue);
    policy.gotPage(round, hasMore: false, transferStatus: 0);
    policy.finishPage(round, hasMore: false, needsProof: true);
    expect(policy.allowRelayPoll, isTrue);
    policy.finishPage(round, hasMore: false, needsProof: true);
    expect(policy.allowRelayPoll, isFalse);
    policy.retainPending(['b']);
    expect(policy.awaitingTap, isTrue);
    policy.beginManual(['b'], modes.add);
    policy.finishPage(round, hasMore: false, needsProof: false);
    expect(policy.allowRelayPoll, isTrue);
    policy.updateNetwork(72, modes.add);
    expect(policy.allowDirect, isFalse);
    expect(policy.allowRelayPoll, isFalse);
    policy.updateNetwork(0, modes.add);
    expect(policy.allowDirect, isTrue);
    policy.updateNetwork(72, modes.add);
    policy.updateNetwork(-1, modes.add);
    expect(policy.allowRelayPoll, isTrue);
    expect(modes, [
      NativeSyncMode.paused,
      NativeSyncMode.current,
      NativeSyncMode.current,
      NativeSyncMode.paused,
      NativeSyncMode.auto,
      NativeSyncMode.paused,
      NativeSyncMode.auto,
    ]);
  });

  test('shared receive window changes once per phase and retries BUSY without opening admission', () async {
    final bridge = NoteSyncAndroidTransportBridge();
    const work = (centerId: 41, storeId: 42);
    final windows = <String>[];
    var busy = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'receiveWindow');
      final args = call.arguments as Map;
      expect(args['storeId'], 42);
      expect(args['centerId'], 41);
      if (busy) {
        busy = false;
        throw PlatformException(
          code: 'busy',
          details: {'status': NativeCallStatus.busy.index},
        );
      }
      windows.add(args['mode'] as String);
      return null;
    });
    bridge.mobile.updateNetwork(12, (_) {});
    bridge.mobile.beginManual([], (_) {});
    expect(await bridge.prepareReceiveWindow(work), isFalse);
    expect(bridge.windowReady, isFalse);
    final install = bridge.prepareReceiveWindow(work);
    expect(await bridge.prepareReceiveWindow(work), isFalse);
    expect(await install, isTrue);
    final round = bridge.mobile.round;
    bridge.mobile.finishPage(round, hasMore: true, needsProof: true);
    expect(await bridge.prepareReceiveWindow(work), isTrue);
    bridge.mobile.gotPage(
      round,
      hasMore: false,
      transferStatus: NativeCallStatus.notReady.index,
    );
    bridge.mobile.finishPage(round, hasMore: false, needsProof: true);
    expect(bridge.windowReady, isFalse);
    expect(await bridge.serve(bindingId: 2, epoch: 'e', proofs: []), isNull);
    expect(await bridge.prepareReceiveWindow(work), isTrue);
    bridge.mobile.gotPage(round, hasMore: false, transferStatus: 0);
    bridge.mobile.finishPage(round, hasMore: false, needsProof: true);
    expect(bridge.mobile.allowRelayPoll, isTrue);
    bridge.mobile.gotPage(
      round,
      hasMore: true,
      transferStatus: NativeCallStatus.noContent.index,
    );
    bridge.mobile.finishPage(round, hasMore: true, needsProof: true);
    expect(bridge.mobile.allowRelayPoll, isTrue);
    bridge.mobile.finishPage(round, hasMore: false, needsProof: false);
    expect(await bridge.prepareReceiveWindow(work), isTrue);
    expect(bridge.mobile.allowRelayPoll, isFalse);
    bridge.mobile.beginManual([], (_) {});
    expect(await bridge.prepareReceiveWindow(work), isTrue);
    bridge.mobile.updateNetwork(0, (_) {});
    expect(await bridge.prepareReceiveWindow(work), isTrue);
    expect(windows, ['current', 'finish', 'receipts', 'current', 'open']);
  });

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

  test('file dispatch forwards exact request while sync is in flight without changing mode', () async {
    const work = (centerId: 9007199254740993, storeId: 9007199254740995);
    final sync = Completer<Map<String, Object>>();
    final calls = <MethodCall>[];
    final wire = <String, Object>{
      'attempted': true,
      'transportStatus': 6,
      'peerStatus': 12,
      'directoryCacheStatus': 17,
      'retryAfterMs': 321,
      'waitingAuthorization': 2,
      'waitingRecovery': 3,
      'unplanned': 4,
      'moreToScan': true,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'pump') return sync.future;
      expect(call.method, 'pumpFile');
      return wire;
    });
    final bridge = NoteSyncAndroidTransportBridge();
    final modes = <NativeSyncMode>[];
    bridge.mobile.updateNetwork(71, modes.add);
    bridge.mobile.beginManual(['original-sync'], modes.add);
    final round = bridge.mobile.round;
    final pendingSync = bridge.pump(work, 'group', 53180);
    final report = await bridge.pumpFile(work, 'group', 53180, 'original-file');
    expect(sync.isCompleted, isFalse);
    expect(calls.map((call) => call.method), ['pump', 'pumpFile']);
    expect(calls.last.arguments, {
      'centerId': work.centerId,
      'storeId': work.storeId,
      'groupId': 'group',
      'attachmentPort': 53180,
      'requestId': 'original-file',
    });
    expect(report.attempted, isTrue);
    expect(report.transportStatus, 6);
    expect(report.peerStatus, 12);
    expect(report.directoryCacheStatus, 17);
    expect(report.retryAfterMs, 321);
    expect(report.waitingAuthorization, 2);
    expect(report.waitingRecovery, 3);
    expect(report.unplanned, 4);
    expect(report.moreToScan, isTrue);
    expect(bridge.mobile.round, round);
    expect(bridge.mobile.allowsBatch('original-sync'), isTrue);
    expect(modes, [NativeSyncMode.paused, NativeSyncMode.current]);
    sync.complete(wire);
    await pendingSync;
  });

  test(
    'serve retains partial received work, download jobs and native error',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'received': [
            {'sourceReplicaId': 'source', 'batchId': 'original'},
          ],
          'lookups': [],
          'jobs': [9007199254740993],
          'error': {'status': 6, 'message': 'connection ended'},
        },
      );
      final served = (await NoteSyncAndroidTransportBridge().serve(
        bindingId: 7,
        epoch: 'business-epoch',
        proofs: [],
      ))!;
      expect(served['jobs'], [9007199254740993]);
      expect((served['received'] as List).single['batchId'], 'original');
      expect((served['error'] as Map)['status'], 6);
    },
  );

  test('business keys use raw owned digest and actual receipt epoch', () {
    final digest = Uint8List(32)..[31] = 255;
    final key = NoteSyncCommitKey(
      applicationId: 'app',
      spaceId: 'library',
      replicaId: 'local',
      businessEpoch: 'actual-old-epoch',
      sourceReplicaId: 'source',
      batchId: 'original',
      contentDigest: digest,
    );
    final wire = androidSyncCommitKey(key);
    digest[31] = 0;
    expect((wire['contentDigest'] as Uint8List)[31], 255);
    final read = androidSyncReadCommitKey(wire);
    expect(read.businessEpoch, 'actual-old-epoch');
    expect(read.contentDigest[31], 255);
  });

  test(
    'discovery uses the SDK actual source and copies packet bytes',
    () async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'actualSourceIp': '192.0.2.9', 'bytes': bytes},
      );
      final result = await NoteSyncAndroidTransportBridge().receiveDiscovery(2);
      expect(result!.actualSourceIp, '192.0.2.9');
      expect(result.bytes, [1, 2, 3]);
    },
  );

  test(
    'close rejects new work, awaits drain and retains a failed drain for retry',
    () async {
      final first = Completer<void>();
      var drains = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'drain');
        if (++drains == 1) {
          await first.future;
          throw PlatformException(code: 'busy');
        }
        return null;
      });
      final bridge = NoteSyncAndroidTransportBridge();
      final closing = bridge.close();
      expect(identical(closing, bridge.close()), isTrue);
      await expectLater(bridge.openDiscovery(['192.0.2.1']), throwsStateError);
      first.complete();
      await expectLater(closing, throwsA(isA<PlatformException>()));
      await bridge.close();
      await bridge.close();
      expect(drains, 2);
    },
  );

  test(
    'one native inbox across bindings and metadata waits only for native serve',
    () async {
      final native = Completer<Map>();
      final business = Completer<void>();
      final calls = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'serve');
        final id = (call.arguments as Map)['bindingId'] as int;
        calls.add(id);
        return id == 1 ? native.future : <String, dynamic>{};
      });
      final bridge = NoteSyncAndroidTransportBridge();
      final first = bridge.serve(bindingId: 1, epoch: 'epoch', proofs: []);
      final continuation = first.then((_) => business.future);
      await Future<void>.delayed(Duration.zero);
      final second = bridge.serve(bindingId: 2, epoch: 'epoch', proofs: []);
      expect(await second, isNull);
      var paused = false;
      final pause = bridge.pauseReceives().then((_) => paused = true);
      await Future<void>.delayed(Duration.zero);
      expect(calls, [1]);
      expect(paused, isFalse);
      native.complete(<String, dynamic>{});
      await pause;
      expect(business.isCompleted, isFalse);
      await bridge.withReceivesPaused(() async {
        expect(calls, [1]);
      });
      expect(calls, [1]);
      bridge.resumeReceives();
      // An interface that just served cannot repeatedly steal the next turn.
      expect(
        await bridge.serve(bindingId: 1, epoch: 'epoch', proofs: []),
        isNull,
      );
      await bridge.serve(bindingId: 2, epoch: 'epoch', proofs: []);
      expect(calls, [1, 2]);
      business.complete();
      await continuation;
    },
  );

  test(
    'failed metadata releases admission and close rejects paused receives',
    () async {
      final methods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        return call.method == 'serve' ? <String, dynamic>{} : null;
      });
      final bridge = NoteSyncAndroidTransportBridge();
      await expectLater(
        bridge.withReceivesPaused(() => throw StateError('metadata failed')),
        throwsStateError,
      );
      await bridge.serve(bindingId: 1, epoch: 'epoch', proofs: []);
      await bridge.pauseReceives();
      expect(
        await bridge.serve(bindingId: 2, epoch: 'epoch', proofs: []),
        isNull,
      );
      await bridge.close();
      await expectLater(
        bridge.serve(bindingId: 2, epoch: 'epoch', proofs: []),
        throwsStateError,
      );
      bridge.resumeReceives();
      expect(methods, ['serve', 'drain']);
    },
  );

  test(
    'retiring a waiting binding releases the next interface without admission',
    () async {
      final calls = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add((call.arguments as Map)['bindingId'] as int);
        return <String, dynamic>{};
      });
      final bridge = NoteSyncAndroidTransportBridge();
      await bridge.pauseReceives();
      expect(bridge.canReceiveBinding(1), isFalse);
      expect(bridge.canReceiveBinding(2), isFalse);
      bridge.retireReceiveBinding(1);
      bridge.resumeReceives();
      expect(
        await bridge.serve(bindingId: 1, epoch: 'epoch', proofs: []),
        isNull,
      );
      await bridge.serve(bindingId: 2, epoch: 'epoch', proofs: []);
      expect(calls, [2]);
    },
  );

  test(
    'file scopes update independently of an accepting attachment listener',
    () async {
      final listener = Completer<void>();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'serveAttachment') await listener.future;
        return null;
      });
      final bridge = NoteSyncAndroidTransportBridge();
      final file = <String, Object?>{
        'spaceId': nativeFileInboxSpace,
        'batchId': 'file',
      };
      final sync = <String, Object?>{'spaceId': 'library', 'batchId': 'sync'};
      bridge.mobile.updateNetwork(71, (_) {});
      bridge.mobile.beginManual(['sync'], (_) {});
      final serving = bridge.serveAttachment(7, [file, sync]);
      await bridge.updateFileScopes(7, [file, sync]);
      await bridge.updateFileScopes(7, []);
      await bridge.updateFileScopes(8, [file]);
      expect(listener.isCompleted, isFalse);
      expect((calls.first.arguments as Map)['allowed'], [sync]);
      expect(
        calls.skip(1).map((call) => call.method),
        everyElement('updateFileScopes'),
      );
      expect(calls[1].arguments, {
        'bindingId': 7,
        'revision': 1,
        'allowed': [file],
      });
      expect(calls[2].arguments, {
        'bindingId': 7,
        'revision': 2,
        'allowed': [],
      });
      expect(calls[3].arguments, {
        'bindingId': 8,
        'revision': 3,
        'allowed': [file],
      });
      listener.complete();
      await serving;
      bridge.retireReceiveBinding(7);
      expect(() => bridge.updateFileScopes(7, [file]), throwsStateError);
      await bridge.close();
      await expectLater(bridge.updateFileScopes(8, [file]), throwsStateError);
    },
  );

  test(
    'SDK error status stays a native failure rather than absent content',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'sdk_batch', details: {'status': 20});
      });
      await expectLater(
        NoteSyncAndroidTransportBridge().closeDownload(7),
        throwsA(
          isA<GlobalSendNativeException>().having(
            (e) => e.status,
            'status',
            20,
          ),
        ),
      );
    },
  );
}

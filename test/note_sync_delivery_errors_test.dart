import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_delivery_errors.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';

NativeDispatchReport _success({bool attempted = true}) => NativeDispatchReport(
  attempted: attempted,
  transportStatus: 0,
  peerStatus: 0,
  directoryCacheStatus: 0,
  retryAfterMs: -1,
  waitingAuthorization: 0,
  waitingRecovery: 0,
  unplanned: 0,
  moreToScan: false,
);

NoteSyncInboundResult _applied(String source, String batch) =>
    NoteSyncInboundResult(
      source,
      batch,
      NativeBatchBusinessReceipt(
        key: NativeBatchApplicationKey(
          applicationId: 'note',
          spaceId: 'library',
          replicaId: 'local',
          businessEpoch: 'before',
          sourceReplicaId: source,
          batchId: batch,
          contentDigest: Uint8List(32),
        ),
        receipt: Uint8List.fromList([1]),
      ),
      null,
    );

void main() {
  test('Apple rebinds a stuck listener, not individual failed transfers', () {
    final health = AppleListenerHealth();
    for (final reset in [
      NativeCallStatus.ok,
      NativeCallStatus.tlsError,
      NativeCallStatus.protocolError,
      NativeCallStatus.deadlineExceeded,
    ]) {
      expect(health.needsRebind(NativeCallStatus.networkError), isFalse);
      expect(health.needsRebind(NativeCallStatus.networkError), isFalse);
      expect(health.needsRebind(reset), isFalse);
    }
    expect(health.needsRebind(NativeCallStatus.networkError), isFalse);
    expect(health.needsRebind(NativeCallStatus.networkError), isFalse);
    expect(health.needsRebind(NativeCallStatus.networkError), isTrue);
  });

  const queued = NativeBatchStage.queued;
  const a = ('notes', 'a', queued);
  const b = ('notes', 'b', queued);
  const file = ('file', 'a', queued);
  const added = ('new', 'a', queued);
  late Map<String, String> errors;
  late NoteSyncDeliveryErrors delivery;
  setUp(() {
    errors = {};
    delivery = NoteSyncDeliveryErrors(errors);
  });

  test(
    'a peer closing before a batch does not mark a healthy listener offline',
    () {
      for (final status in [
        NativeCallStatus.networkError,
        NativeCallStatus.deadlineExceeded,
        NativeCallStatus.protocolError,
        NativeCallStatus.tlsError,
      ]) {
        expect(delivery.listenerTurn('lan', status), isFalse);
        expect(delivery.listenerTurn('lan', NativeCallStatus.ok), isFalse);
        expect(errors, isEmpty);
      }
    },
  );

  test('only the same listener recovers its warning, not business errors', () {
    delivery.dispatchFailed();
    delivery.observeInbound(
      'lan',
      NoteSyncInboundResult('a', '1', null, StateError('write')),
    );
    errors['receive:lan'] = 'attachment download';
    expect(
      delivery.listenerTurn('lan', NativeCallStatus.networkError),
      isFalse,
    );
    expect(delivery.listenerTurn('lan', NativeCallStatus.networkError), isTrue);
    expect(
      delivery.listenerTurn('lan', NativeCallStatus.networkError),
      isFalse,
    );
    expect(delivery.listenerTurn('other', NativeCallStatus.ok), isFalse);
    expect(errors, contains('listener:lan'));
    expect(delivery.listenerTurn('lan', NativeCallStatus.ok), isTrue);
    expect(errors.keys, unorderedEquals(['send', 'apply', 'receive:lan']));
  });

  test('an idle pump, another target or a file cannot hide a stuck step', () {
    delivery.dispatchFailed();
    delivery.dispatched(_success(attempted: false));
    delivery.reconcileDispatch({a, b, file});
    delivery.dispatched(_success());
    delivery.reconcileDispatch({a, added});
    expect(errors, contains('send'));
    delivery.reconcileDispatch({
      ('notes', 'a', NativeBatchStage.received),
      added,
    });
    expect(errors, isEmpty);
  });

  test(
    'a paused sync is neither attempted nor proof of an earlier success',
    () {
      delivery.dispatchFailed();
      delivery.reconcileDispatch({a, file}, paused: {'notes'});
      delivery.reconcileDispatch({a});
      expect(errors, isEmpty);
      delivery.dispatchFailed();
      delivery.reconcileDispatch({a});
      delivery.reconcileDispatch({a}, paused: {'notes'});
      expect(errors, contains('send'));
      delivery.reconcileDispatch({added});
      expect(errors, isEmpty);
    },
  );

  test(
    'only a receipt for the same source and batch retires an apply error',
    () {
      final failure = StateError('write failed');
      delivery.observeInbound(
        'lan',
        NoteSyncInboundResult('a', '1', null, failure),
      );
      delivery.observeInbound(
        'lan',
        const NoteSyncInboundResult('a', '1', null, null),
      );
      delivery.observeInbound('lan', _applied('b', '1'));
      delivery.observeInbound('lan', _applied('a', '2'));
      expect(errors, contains('apply'));
      delivery.observeInbound(
        'lan',
        NoteSyncInboundResult('b', '1', null, failure),
      );
      delivery.observeInbound('relay', _applied('a', '1'));
      expect(errors, contains('apply'));
      delivery.observeInbound('relay', _applied('b', '1'));
      expect(errors, isEmpty);
    },
  );

  test('deferred editing and transport failures have separate lifetimes', () {
    errors['receive:lan'] = 'connection failed';
    delivery.observeInbound(
      'lan',
      const NoteSyncInboundResult(
        'a',
        '1',
        null,
        NoteSyncEditorBusyException(),
      ),
    );
    delivery.observeInbound('relay', _applied('a', '1'));
    expect(errors.keys, ['receive:lan']);
    delivery.observeInbound('lan', _applied('a', '1'));
    expect(errors, isEmpty);
  });
}

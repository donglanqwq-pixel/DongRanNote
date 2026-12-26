import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';

class ReceiveTurn {
  final events = <String>[];
  final pending = <String>{};
  final missing = <String>{};
  final downloads = <int>{};
  final confirmed = <String>{};
  Object? serveError, lookupError, downloadError, closeError;
  StackTrace stack = StackTrace.fromString('original native serve stack');
  bool admitted = true, pinHeld = false;
  int closes = 0;

  Future<List<NoteSyncInboundResult>> run() => completeNoteSyncReceiveTurn(
    serve: () async {
      pinHeld = true;
      try {
        events.add('serve');
        if (!admitted) return false;
        if (serveError case final error?) {
          Error.throwWithStackTrace(error, stack);
        }
        return true; // An idle accept is also a completed listener turn.
      } finally {
        pinHeld = false;
        events.add('release');
      }
    },
    hasWork: () =>
        pending.isNotEmpty || missing.isNotEmpty || downloads.isNotEmpty,
    recordDisconnect: (_) {
      events.add('disconnect');
      return true;
    },
    onServed: () => events.add('listening'),
    prepare: () async {
      expect(pinHeld, isFalse);
      events.add('prepare');
      if (lookupError case final error?) throw error;
      pending.addAll(missing);
      for (final id in downloads) {
        events.add('download:$id');
        if (downloadError case final error?) throw error;
      }
    },
    closeDownloads: () {
      expect(pinHeld, isFalse);
      closes++;
      events.add('close');
      if (closeError case final error?) throw error;
    },
    applyPending: () async {
      expect(pinHeld, isFalse);
      expect(closes, 1);
      return [
        for (final batch in pending)
          NoteSyncInboundResult(
            'source',
            batch,
            confirmed.contains(batch) ? receipt(batch) : null,
            null,
          ),
      ];
    },
  );
}

NativeBatchBusinessReceipt receipt(String batch) => NativeBatchBusinessReceipt(
  key: NativeBatchApplicationKey(
    applicationId: 'note',
    spaceId: 'library',
    replicaId: 'local',
    businessEpoch: 'epoch',
    sourceReplicaId: 'source',
    batchId: batch,
    contentDigest: Uint8List(32),
  ),
  receipt: Uint8List.fromList([1]),
);

Future<NoteSyncReceiveFailure> partial(ReceiveTurn turn) async {
  try {
    await turn.run();
    fail('expected original failure with owned results');
  } on NoteSyncReceiveFailure catch (failure) {
    return failure;
  }
}

void main() {
  test('interfaces join only an in-flight application in the same store', () async {
    final turns = NoteSyncInboundTurns();
    final gate = Completer<NativeBatchBusinessReceipt?>();
    var count = 0;
    Future<NativeBatchBusinessReceipt?> apply() {
      count++;
      return gate.future;
    }

    final first = turns.run('source', 'batch', apply);
    expect(turns.run('source', 'batch', apply), same(first));
    final other = turns.run('other', 'batch', apply);
    expect(count, 2);
    gate.complete(null);
    await Future.wait([first, other]);
    await expectLater(
      turns.run('source', 'batch', () async => throw StateError('busy')),
      throwsStateError,
    );
    await turns.run('source', 'batch', apply);
    expect(count, 3);
  });

  for (final status in [
    NativeCallStatus.busy,
    NativeCallStatus.networkError,
    NativeCallStatus.tlsError,
    NativeCallStatus.protocolError,
    NativeCallStatus.deadlineExceeded,
  ]) {
    test(
      '$status after received preserves confirmed work and original error',
      () async {
        final error = GlobalSendNativeException(status.index);
        final turn = ReceiveTurn()
          ..serveError = error
          ..pending.add('received')
          ..confirmed.add('received');
        final failure = await partial(turn);
        expect(failure.error, same(error));
        expect(failure.stack.toString(), turn.stack.toString());
        expect(failure.results.single.receipt, isNotNull);
        expect(turn.events, ['serve', 'release', 'prepare', 'close']);
        expect(() => failure.results.clear(), throwsUnsupportedError);
      },
    );
  }

  test('empty SDK busy stays retryable without reporting disconnect or listening', () async {
    final busy = GlobalSendNativeException(NativeCallStatus.busy.index);
    final turn = ReceiveTurn()..serveError = busy;
    await expectLater(turn.run(), throwsA(same(busy)));
    expect(turn.events, ['serve', 'release', 'prepare', 'close']);
  });

  test('real cleanup failure takes precedence over SDK busy with admitted work', () async {
    final closeError = GlobalSendNativeException(NativeCallStatus.persistenceError.index);
    final turn = ReceiveTurn()
      ..serveError = GlobalSendNativeException(NativeCallStatus.busy.index)
      ..pending.add('received')
      ..confirmed.add('received')
      ..closeError = closeError;
    final failure = await partial(turn);
    expect(failure.error, same(closeError));
    expect(failure.results.single.receipt, isNotNull);
  });

  test(
    'lookup-only interrupted APPLY still gets an application opportunity',
    () async {
      final turn = ReceiveTurn()
        ..serveError = GlobalSendNativeException(
          NativeCallStatus.networkError.index,
        )
        ..missing.add('lookup');
      final failure = await partial(turn);
      expect(failure.results.single.batchId, 'lookup');
      expect(failure.results.single.receipt, isNull);
      expect(turn.events, contains('prepare'));
    },
  );

  test(
    'download-only interrupted offer runs and closes but is not a receipt',
    () async {
      final error = GlobalSendNativeException(
        NativeCallStatus.networkError.index,
      );
      final turn = ReceiveTurn()
        ..serveError = error
        ..downloads.add(7);
      await expectLater(turn.run(), throwsA(same(error)));
      expect(turn.events, [
        'serve',
        'release',
        'prepare',
        'download:7',
        'close',
      ]);
      expect(turn.closes, 1);
    },
  );

  test(
    'incomplete attachment keeps null business receipt and actual failure',
    () async {
      final downloadError = GlobalSendNativeException(
        NativeCallStatus.deadlineExceeded.index,
      );
      final turn = ReceiveTurn()
        ..pending.add('incomplete')
        ..downloads.add(7)
        ..downloadError = downloadError;
      final failure = await partial(turn);
      expect(failure.error, same(downloadError));
      expect(failure.results.single.receipt, isNull);
      expect(turn.closes, 1);
    },
  );

  test(
    'lookup failure is not cached as absence and does not discard other work',
    () async {
      final lookupError = StateError('business lookup failed');
      final turn = ReceiveTurn()
        ..serveError = GlobalSendNativeException(
          NativeCallStatus.networkError.index,
        )
        ..pending.add('received')
        ..confirmed.add('received')
        ..missing.add('failed-lookup')
        ..lookupError = lookupError;
      final failure = await partial(turn);
      expect(failure.error, same(lookupError));
      expect(failure.results.map((r) => r.batchId), ['received']);
      expect(failure.results.single.receipt, isNotNull);
      expect(turn.closes, 1);
    },
  );

  test(
    'fatal native failure closes offers without treating callbacks as admitted',
    () async {
      final error = StateError('invalid callback or storage failure');
      final turn = ReceiveTurn()
        ..serveError = error
        ..pending.add('untrusted')
        ..downloads.add(7);
      await expectLater(turn.run(), throwsA(same(error)));
      expect(turn.events, ['serve', 'release', 'close']);
    },
  );

  test(
    'cleanup failure remains fatal even after recoverable disconnect',
    () async {
      final closeError = StateError('close failed');
      final turn = ReceiveTurn()
        ..serveError = GlobalSendNativeException(
          NativeCallStatus.networkError.index,
        )
        ..pending.add('received')
        ..confirmed.add('received')
        ..closeError = closeError;
      final failure = await partial(turn);
      expect(failure.error, same(closeError));
      expect(failure.results.single.receipt, isNotNull);
    },
  );

  test('empty failed connection only reports disconnect, idle accept reports listening', () async {
    final failed = ReceiveTurn()
      ..serveError = GlobalSendNativeException(
        NativeCallStatus.networkError.index,
      );
    expect(await failed.run(), isEmpty);
    expect(failed.events, ['serve', 'release', 'disconnect', 'close']);
    final idle = ReceiveTurn();
    expect(await idle.run(), isEmpty);
    expect(idle.events, ['serve', 'release', 'listening', 'prepare', 'close']);
    final skipped = ReceiveTurn()..admitted = false;
    expect(await skipped.run(), isEmpty);
    expect(skipped.events, ['serve', 'release', 'close']);
  });
}

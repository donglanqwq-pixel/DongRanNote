import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/data/store_contract.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';
import 'package:lightweight_notes/platform/note_sync_receiver_execution.dart';

class ProbeReceiver implements NoteSyncWindowsReceiver {
  ProbeReceiver({
    this.failServe = false,
    this.initialBusy = false,
    this.failure = NativeCallStatus.networkError,
    this.serveFailure,
    this.partialResults,
    this.failureStack,
    this.alwaysFailServe = false,
  });
  final bool failServe, initialBusy, alwaysFailServe;
  final NativeCallStatus failure;
  final Object? serveFailure;
  final List<NoteSyncInboundResult>? partialResults;
  final StackTrace? failureStack;
  int serveCalls = 0, applyCalls = 0;
  @override
  Stream<NoteSyncInboundResult> recoverReceived() async* {
    if (initialBusy) {
      yield const NoteSyncInboundResult(
        'source',
        'batch',
        null,
        NoteSyncEditorBusyException(),
      );
    }
  }

  @override
  Future<NativeBatchBusinessReceipt?> apply(String source, String batch) async {
    applyCalls++;
    throw const FormatException('permanent batch failure');
  }

  @override
  Future<List<NoteSyncInboundResult>> serveOnce({
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required int downloadConnectTimeoutMs,
    required int downloadHeaderTimeoutMs,
    required int downloadIdleTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required Future<void> Function(NativeBatchDownloadWork work) runDownload,
  }) async {
    serveCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (alwaysFailServe || (failServe && serveCalls == 1)) {
      final error = serveFailure ?? GlobalSendNativeException(failure.index);
      final stack = failureStack ?? StackTrace.current;
      if (partialResults case final results?) {
        throw NoteSyncReceiveFailure(error, stack, results);
      }
      Error.throwWithStackTrace(error, stack);
    }
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class BusinessRetryReceiver extends ProbeReceiver {
  BusinessRetryReceiver(this.applyBatch, {this.batches = const ['batch']});

  final Future<NativeBatchBusinessReceipt?> Function(String batch) applyBatch;
  final List<String> batches;

  @override
  Stream<NoteSyncInboundResult> recoverReceived() async* {
    for (final batch in batches) {
      yield NoteSyncInboundResult(
        'source',
        batch,
        null,
        const NoteSyncEditorBusyException(),
      );
    }
  }

  @override
  Future<NativeBatchBusinessReceipt?> apply(String source, String batch) {
    applyCalls++;
    return applyBatch(batch);
  }
}

NoteSyncInboundResult appliedResult() => NoteSyncInboundResult(
  'source',
  'applied',
  NativeBatchBusinessReceipt(
    key: NativeBatchApplicationKey(
      applicationId: 'note',
      spaceId: 'library',
      replicaId: 'local',
      businessEpoch: 'epoch',
      sourceReplicaId: 'source',
      batchId: 'applied',
      contentDigest: Uint8List(32),
    ),
    receipt: Uint8List.fromList([1]),
  ),
  null,
);

void main() {
  for (final busy in <Object>[
    const NoteSyncEditorBusyException(),
    const StoreConflictException(),
  ]) {
    test(
      'slow $busy retries from completion with increasing intervals',
      () async {
        final clock = Stopwatch()..start();
        final starts = <int>[], ends = <int>[];
        final done = Completer<void>();
        final receiver = BusinessRetryReceiver((_) async {
          starts.add(clock.elapsedMilliseconds);
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          ends.add(clock.elapsedMilliseconds);
          if (starts.length == 3) return null;
          throw busy;
        });
        final execution = NoteSyncReceiverExecution(
          receiver: receiver,
          knownRevoked: (_) => false,
          runDownload: (_) async {},
          onResult: (result) {
            if (result.error == null) done.complete();
          },
          onError: (error, _) => fail('$error'),
        );
        try {
          execution.start();
          await done.future.timeout(const Duration(seconds: 12));
          await execution.pauseAtCheckpoint();
          expect(starts.length, 3);
          expect(
            starts.first,
            lessThan(500),
            reason: 'retain the first fast retry',
          );
          expect(starts[1] - ends[0], greaterThanOrEqualTo(1000));
          expect(starts[2] - ends[1], greaterThanOrEqualTo(2000));
        } finally {
          await execution.close();
        }
      },
    );
  }

  test('each batch gets its own interval measured after completion', () async {
    final clock = Stopwatch()..start();
    final secondStarts = <int>[];
    var secondEnd = 0;
    final done = Completer<void>();
    final receiver = BusinessRetryReceiver((batch) async {
      if (batch == 'first') {
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        return null;
      }
      secondStarts.add(clock.elapsedMilliseconds);
      if (secondStarts.length == 2) return null;
      secondEnd = clock.elapsedMilliseconds;
      throw const StoreConflictException();
    }, batches: const ['first', 'second']);
    final execution = NoteSyncReceiverExecution(
      receiver: receiver,
      knownRevoked: (_) => false,
      runDownload: (_) async {},
      onResult: (result) {
        if (result.batchId == 'second' && result.error == null) done.complete();
      },
      onError: (error, _) => fail('$error'),
    );
    try {
      execution.start();
      await done.future.timeout(const Duration(seconds: 5));
      await execution.pauseAtCheckpoint();
      expect(secondStarts[1] - secondEnd, greaterThanOrEqualTo(1000));
      expect(receiver.applyCalls, 3);
    } finally {
      await execution.close();
    }
  });

  for (final when in ['waiting', 'result', 'in-flight']) {
    test('real business opportunity bypasses backoff ($when)', () async {
      final entered = Completer<void>(), release = Completer<void>();
      final done = Completer<void>(), busyObserved = Completer<void>();
      late NoteSyncReceiverExecution execution;
      var requestedAt = 0, retriedAt = 0;
      final clock = Stopwatch()..start();
      final receiver = BusinessRetryReceiver((_) async {
        if (!entered.isCompleted) {
          entered.complete();
          await release.future;
          throw const NoteSyncEditorBusyException();
        }
        retriedAt = clock.elapsedMilliseconds;
        return null;
      });
      execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onResult: (result) {
          if (entered.isCompleted && result.error != null) {
            busyObserved.complete();
            if (when == 'result') {
              requestedAt = clock.elapsedMilliseconds;
              execution.requestBusinessOpportunity();
            }
          }
          if (result.error == null) done.complete();
        },
        onError: (error, _) => fail('$error'),
      );
      try {
        execution.start();
        await entered.future.timeout(const Duration(seconds: 2));
        if (when == 'in-flight') {
          requestedAt = clock.elapsedMilliseconds;
          execution.requestBusinessOpportunity();
        }
        release.complete();
        if (when == 'waiting') {
          await busyObserved.future.timeout(const Duration(seconds: 2));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          requestedAt = clock.elapsedMilliseconds;
          execution.requestBusinessOpportunity();
        }
        await done.future.timeout(const Duration(seconds: 2));
        await execution.pauseAtCheckpoint();
        expect(receiver.applyCalls, 2);
        expect(retriedAt - requestedAt, lessThan(500));
      } finally {
        if (!release.isCompleted) release.complete();
        await execution.close();
      }
    });
  }

  for (final partial in [false, true]) {
    test(
      'SDK busy resumes the same listener without refresh (partial=$partial)',
      () async {
        final applied = appliedResult();
        final receiver = ProbeReceiver(
          failServe: true,
          failure: NativeCallStatus.busy,
          partialResults: partial ? [applied] : null,
        );
        final results = <NoteSyncInboundResult>[];
        final execution = NoteSyncReceiverExecution(
          receiver: receiver,
          knownRevoked: (_) => false,
          runDownload: (_) async {},
          onResult: results.add,
          onError: (error, _) => fail('busy stopped the listener: $error'),
          onTransferError: (_) => fail('busy reported as a connection failure'),
        );
        try {
          execution.start();
          await Future<void>.delayed(const Duration(milliseconds: 160));
          await execution.pauseAtCheckpoint();
          expect(receiver.serveCalls, greaterThan(1));
          expect(results, partial ? [same(applied)] : isEmpty);
          expect(receiver.applyCalls, 0);
        } finally {
          await execution.close();
        }
      },
    );
  }

  test(
    'persistent SDK busy yields and respects pause, resume and close',
    () async {
      final receiver = ProbeReceiver(
        alwaysFailServe: true,
        failure: NativeCallStatus.busy,
      );
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onResult: (_) => fail('busy created business work'),
        onError: (error, _) => fail('busy stopped the listener: $error'),
      );
      try {
        execution.start();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await execution.pauseAtCheckpoint();
        final pausedAt = receiver.serveCalls;
        expect(
          pausedAt,
          1,
          reason: 'busy must not spin an immediate native loop',
        );
        execution.start();
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(receiver.serveCalls, pausedAt);
        execution.resumeFromCheckpoint();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await execution.close();
        final closedAt = receiver.serveCalls;
        expect(closedAt, greaterThan(pausedAt));
        execution.resumeFromCheckpoint();
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(receiver.serveCalls, closedAt);
      } finally {
        await execution.close();
      }
    },
  );

  test('SDK busy applying admitted work gets a business retry', () async {
    final busy = GlobalSendNativeException(NativeCallStatus.busy.index);
    final receiver = ProbeReceiver(
      failServe: true,
      failure: NativeCallStatus.busy,
      partialResults: [NoteSyncInboundResult('source', 'batch', null, busy)],
    );
    final results = <NoteSyncInboundResult>[];
    final retried = Completer<void>();
    late NoteSyncReceiverExecution execution;
    execution = NoteSyncReceiverExecution(
      receiver: receiver,
      knownRevoked: (_) => false,
      runDownload: (_) async {},
      onResult: (result) {
        results.add(result);
        if (result.error == busy) execution.requestBusinessOpportunity();
        if (result.error is FormatException) retried.complete();
      },
      onError: (error, _) => fail('busy stopped the listener: $error'),
    );
    try {
      execution.start();
      await retried.future.timeout(const Duration(seconds: 2));
      await execution.pauseAtCheckpoint();
      expect(receiver.applyCalls, 1);
      expect(results.map((result) => result.batchId), ['batch', 'batch']);
      expect(results.first.error, same(busy));
      expect(results.last.error, isFormatException);
    } finally {
      await execution.close();
    }
  });

  test(
    'partial connection failure reports before each completed result once',
    () async {
      final applied = appliedResult();
      const rejected = NoteSyncInboundResult(
        'source',
        'rejected',
        null,
        FormatException('invalid batch'),
      );
      final receiver = ProbeReceiver(
        failServe: true,
        partialResults: [applied, rejected],
      );
      final events = <String>[];
      final results = <NoteSyncInboundResult>[];
      final delivered = Completer<void>();
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onError: (error, _) => fail('listener stopped: $error'),
        onTransferError: (status) {
          expect(status, NativeCallStatus.networkError);
          events.add('transfer');
        },
        onResult: (result) {
          results.add(result);
          events.add(result.batchId);
          if (results.length == 2) delivered.complete();
        },
      );
      try {
        execution.start();
        await delivered.future.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await execution.pauseAtCheckpoint();
        expect(events, ['transfer', 'applied', 'rejected']);
        expect(results, [same(applied), same(rejected)]);
        expect(receiver.serveCalls, greaterThan(1));
        expect(receiver.applyCalls, 0);
      } finally {
        await execution.close();
      }
    },
  );

  for (final error in <Object>[
    GlobalSendNativeException(NativeCallStatus.persistenceError.index),
    StateError('download close failed'),
  ]) {
    test(
      'partial fatal failure preserves its error and results then stops: $error',
      () async {
        final originalStack = StackTrace.fromString('original receive failure');
        final applied = appliedResult();
        final receiver = ProbeReceiver(
          failServe: true,
          serveFailure: error,
          failureStack: originalStack,
          partialResults: [applied],
        );
        final events = <String>[];
        final execution = NoteSyncReceiverExecution(
          receiver: receiver,
          knownRevoked: (_) => false,
          runDownload: (_) async {},
          onError: (reported, stack) {
            expect(reported, same(error));
            expect(stack, same(originalStack));
            events.add('error');
          },
          onTransferError: (_) =>
              fail('fatal failure treated as connection failure'),
          onResult: (result) {
            expect(result, same(applied));
            events.add('applied');
          },
        );
        try {
          execution.start();
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(events, ['error', 'applied']);
          expect(receiver.serveCalls, 1);
          execution.start();
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(receiver.serveCalls, greaterThan(1));
          expect(events, ['error', 'applied']);
        } finally {
          await execution.close();
        }
      },
    );
  }

  test(
    'partial busy result uses the existing deferred business retry',
    () async {
      const busy = NoteSyncInboundResult(
        'source',
        'batch',
        null,
        NoteSyncEditorBusyException(),
      );
      final receiver = ProbeReceiver(failServe: true, partialResults: [busy]);
      final events = <String>[];
      final retry = Completer<void>();
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onError: (_, _) => events.add('transfer'),
        onResult: (result) {
          events.add(
            result.error is NoteSyncEditorBusyException ? 'busy' : 'permanent',
          );
          if (result.error is FormatException) retry.complete();
        },
      );
      try {
        execution.start();
        await retry.future.timeout(const Duration(seconds: 3));
        await execution.pauseAtCheckpoint();
        expect(events, ['transfer', 'busy', 'permanent']);
        expect(receiver.applyCalls, 1);
      } finally {
        await execution.close();
      }
    },
  );

  test('failed turn without received work emits no business result', () async {
    final receiver = ProbeReceiver(failServe: true);
    var errors = 0;
    final execution = NoteSyncReceiverExecution(
      receiver: receiver,
      knownRevoked: (_) => false,
      runDownload: (_) async {},
      onError: (_, _) => errors++,
      onResult: (_) => fail('unreceived work reported as a business result'),
    );
    try {
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await execution.pauseAtCheckpoint();
      expect(errors, 1);
      expect(receiver.applyCalls, 0);
    } finally {
      await execution.close();
    }
  });

  test(
    'checkpoint drains accept and retains the same receiver for resume',
    () async {
      final receiver = ProbeReceiver();
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onResult: (_) {},
        onError: (error, _) => fail('$error'),
      );
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await execution.pauseAtCheckpoint();
      final atCheckpoint = receiver.serveCalls;
      expect(atCheckpoint, greaterThan(0));
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(receiver.serveCalls, atCheckpoint);
      execution.resumeFromCheckpoint();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(receiver.serveCalls, greaterThan(atCheckpoint));
      await execution.close();
      final atClose = receiver.serveCalls;
      execution.resumeFromCheckpoint();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(receiver.serveCalls, atClose);
    },
  );
  test(
    'one connection network error must not permanently stop receiver',
    () async {
      final receiver = ProbeReceiver(failServe: true);
      var errors = 0;
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onResult: (_) {},
        onError: (error, _) => fail('listener stopped: $error'),
        onTransferError: (status) {
          expect(status, NativeCallStatus.networkError);
          errors++;
        },
      );
      try {
        execution.start();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        execution.start();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(errors, 1);
        expect(
          receiver.serveCalls,
          greaterThan(1),
          reason: 'The receiver must resume serving, including after explicit start().',
        );
      } finally {
        await execution.close();
      }
    },
  );
  test('busy then permanent error leaves deferred polling', () async {
    final receiver = ProbeReceiver(initialBusy: true);
    final results = <NoteSyncInboundResult>[];
    final execution = NoteSyncReceiverExecution(
      receiver: receiver,
      knownRevoked: (_) => false,
      runDownload: (_) async {},
      onResult: results.add,
      onError: (_, _) {},
    );
    try {
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(receiver.applyCalls, 1);
      expect(results.last.error, isFormatException);
      expect(receiver.serveCalls, greaterThan(1));
    } finally {
      await execution.close();
    }
  });
  test(
    'storage failure waits for explicit restart and close drains accept',
    () async {
      final receiver = ProbeReceiver(
        failServe: true,
        failure: NativeCallStatus.persistenceError,
      );
      var errors = 0;
      final execution = NoteSyncReceiverExecution(
        receiver: receiver,
        knownRevoked: (_) => false,
        runDownload: (_) async {},
        onResult: (_) {},
        onError: (_, _) => errors++,
      );
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(receiver.serveCalls, 1);
      expect(errors, 1);
      execution.start();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(receiver.serveCalls, greaterThan(1));
      await execution.close();
      final stoppedAt = receiver.serveCalls;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(receiver.serveCalls, stoppedAt);
      expect(execution.start, throwsStateError);
    },
  );
}

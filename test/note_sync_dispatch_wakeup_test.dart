import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_file_dispatch_wakeup.dart';
import 'package:lightweight_notes/platform/note_sync_dispatch_wakeup.dart';

NativeDispatchReport report(int delay, {bool attempted = true}) =>
    NativeDispatchReport(
      attempted: attempted,
      transportStatus: 0,
      peerStatus: 0,
      directoryCacheStatus: 0,
      retryAfterMs: delay,
      waitingAuthorization: 0,
      waitingRecovery: 0,
      unplanned: 0,
      moreToScan: false,
    );

void main() {
  testWidgets('file advances during sync and both drain before shutdown', (
    tester,
  ) async {
    final sync = Completer<NativeDispatchReport>();
    final file = Completer<NativeDispatchReport>();
    final calls = <String>[];
    final driver = NoteSyncDispatchWakeup(
      pump: () => sync.future,
      signalNative: (_) {},
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    )..start();
    final files =
        NoteFileDispatchWakeup(
            pending: (_) => true,
            pump: (id) {
              calls.add(id);
              return file.future;
            },
            release: () => fail('closed'),
          )
          ..admit('a')
          ..admit('a')
          ..admit('b');
    expect(calls, ['a']);
    var closed = false;
    final closing = Future.wait([files.close(), driver.close()])
        .then((_) => closed = true);
    sync.complete(report(-1));
    await tester.pump();
    expect(closed, isFalse);
    file.complete(report(0));
    await closing;
    expect(calls, ['a']);
  });

  testWidgets(
    'busy file yields to another request, respects pause and cancellation',
    (tester) async {
      final calls = <String>[];
      final pending = {'a', 'b', 'c'};
      var released = 0;
      final files =
          NoteFileDispatchWakeup(
              pending: pending.contains,
              pump: (id) async {
                calls.add(id);
                if (calls.length == 1) {
                  throw GlobalSendNativeException(NativeCallStatus.busy.index);
                }
                if (id == 'c') return report(200);
                pending.remove(id);
                return report(0);
              },
              release: () => released++,
            )
            ..admit('a')
            ..admit('a')
            ..admit('b')
            ..admit('c');
      await tester.pump();
      expect(calls, ['a', 'b', 'c']);
      await files.pause();
      pending.remove('c');
      await tester.pump(const Duration(milliseconds: 250));
      expect(calls, ['a', 'b', 'c']);
      files.resume();
      await tester.pump();
      expect(calls, ['a', 'b', 'c', 'a']);
      expect(released, 3);
      await files.close();
    },
  );

  testWidgets(
    'an offline or failed attempt leaves retries to the original queue',
    (tester) async {
      final calls = <String>[];
      var released = 0;
      final files =
          NoteFileDispatchWakeup(
              pending: (_) => true,
              pump: (id) async {
                calls.add(id);
                if (id == 'lost') throw StateError('no response');
                return report(5000);
              },
              release: () => released++,
            )
            ..admit('offline')
            ..admit('lost');
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(calls, ['offline', 'lost']);
      expect(released, 2);
      await files.close();
    },
  );

  testWidgets('selection yields only the next idle slot and expires', (
    tester,
  ) async {
    final active = Completer<NativeDispatchReport>();
    var calls = 0;
    final driver = NoteSyncDispatchWakeup(
      fileMode: (_) {},
      pump: () async => ++calls == 1 ? active.future : report(-1),
      signalNative: (_) {},
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    )..start();
    driver.selectingFileTarget(true);
    driver.signal(NativeDispatchSignal.networkChanged);
    active.complete(report(0));
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    expect(calls, 1);
    driver.selectingFileTarget(false);
    await tester.pump();
    expect(calls, 2);
    driver.selectingFileTarget(true);
    await tester.pump(const Duration(seconds: 10));
    expect(calls, 3);
    await driver.close();
  });

  testWidgets('early management wakes do not spend file opportunities', (
    tester,
  ) async {
    final modes = <NativeSyncMode>[];
    var mode = NativeSyncMode.auto;
    final driver =
        NoteSyncDispatchWakeup(
            fileMode: (value) => mode = value,
            pump: () async {
              modes.add(mode);
              return modes.length <= 3
                  ? report(500, attempted: false)
                  : report(-1);
            },
            signalNative: (_) {},
            onReport: (_) {},
            onError: (error, _) => fail('$error'),
          )
          ..selectingFileTarget(true)
          ..fileAdmitted();
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      driver.signal(NativeDispatchSignal.networkChanged);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(Duration.zero);
    expect(modes, [
      ...List.filled(4, NativeSyncMode.paused),
      NativeSyncMode.auto,
    ]);
    await driver.close();
  });

  testWidgets('short dial is restricted to the initial file offer', (
    tester,
  ) async {
    var mode = NativeSyncMode.auto;
    final turns = <String>[];
    final driver = NoteSyncDispatchWakeup(
      fileMode: (value) => mode = value,
      firstFilePump: () async {
        turns.add('probe:${mode.name}');
        return report(1000);
      },
      pump: () async {
        turns.add(mode.name);
        return report(-1);
      },
      signalNative: (_) {},
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    );
    await driver.pause();
    driver.fileAdmitted();
    driver.resume();
    await tester.pump(Duration.zero);
    expect(turns, ['probe:paused']);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(Duration.zero);
    expect(turns, ['probe:paused', 'paused', 'auto']);
    await driver.close();
  });

  testWidgets('file opportunity respects SDK delays then releases sync', (
    tester,
  ) async {
    var mode = NativeSyncMode.auto;
    final turns = <NativeSyncMode>[];
    final reports = <NativeDispatchReport>[];
    final driver = NoteSyncDispatchWakeup(
      fileMode: (value) => mode = value,
      pump: () async {
        turns.add(mode);
        return report(turns.length < 3 ? 250 : -1);
      },
      signalNative: (_) {},
      onReport: reports.add,
      onError: (error, _) => fail('$error'),
    )..fileAdmitted();
    await tester.pump();
    expect(mode, NativeSyncMode.auto);
    expect(turns, [NativeSyncMode.paused]);
    await tester.pump(const Duration(milliseconds: 249));
    expect(turns, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(Duration.zero);
    expect(turns, [
      ...List.filled(3, NativeSyncMode.paused),
      NativeSyncMode.auto,
    ]);
    expect(reports.single.retryAfterMs, -1);
    await driver.close();
  });

  testWidgets('offline files never impose their 30s backoff on notebooks', (
    tester,
  ) async {
    var mode = NativeSyncMode.auto;
    final turns = <NativeSyncMode>[];
    final driver = NoteSyncDispatchWakeup(
      fileMode: (value) => mode = value,
      pump: () async {
        turns.add(mode);
        return report(mode == NativeSyncMode.auto ? -1 : 30000);
      },
      signalNative: (_) {},
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    )..fileAdmitted();
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(turns, [NativeSyncMode.paused, NativeSyncMode.auto]);
    await driver.close();
  });

  testWidgets('queued management turns share one dispatch pause', (
    tester,
  ) async {
    var calls = 0;
    final driver = NoteSyncDispatchWakeup(
      pump: () async {
        calls++;
        return report(-1);
      },
      signalNative: (_) {},
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    )..start();
    await tester.pump();
    await driver.pause();
    driver.signal(NativeDispatchSignal.networkChanged);
    driver.resume();
    // Another already-enqueued operation (e.g. submitting the screenshot)
    // must not wait through a second large transfer before it can run.
    await Future<void>.value();
    await driver.pause();
    expect(calls, 1);
    driver.resume();
    await tester.pump(Duration.zero);
    expect(calls, 2);
    await driver.pause();
    driver.resume();
    await driver.close();
    await tester.pump(Duration.zero);
    expect(calls, 2);
  });

  testWidgets('a rejected pump does not strand the next queued target', (
    tester,
  ) async {
    var calls = 0;
    final reports = <NativeDispatchReport>[];
    final errors = <Object>[];
    final driver = NoteSyncDispatchWakeup(
      pump: () async {
        switch (++calls) {
          case 1:
            throw GlobalSendNativeException(NativeCallStatus.busy.index);
          case 2:
            throw GlobalSendNativeException(
              NativeCallStatus.networkError.index,
            );
          default:
            return report(-1);
        }
      },
      signalNative: (_) => fail('a local wakeup must not reset SDK routing'),
      onReport: reports.add,
      onError: (error, _) => errors.add(error),
    )..start();
    await tester.pump();
    expect(errors, isEmpty);
    await tester.pump(const Duration(milliseconds: 250));
    expect(calls, 2);
    expect(
      (errors.single as GlobalSendNativeException).callStatus,
      NativeCallStatus.networkError,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(reports.single.retryAfterMs, -1);
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 3);
    await driver.close();
  });

  testWidgets('pause cancels a busy wakeup and auth failures stay stopped', (
    tester,
  ) async {
    var calls = 0;
    final errors = <Object>[];
    final driver = NoteSyncDispatchWakeup(
      pump: () async {
        final status = ++calls == 1
            ? NativeCallStatus.busy
            : NativeCallStatus.authenticationFailed;
        throw GlobalSendNativeException(status.index);
      },
      signalNative: (_) => fail('unexpected change to native queue'),
      onReport: (_) => fail('no dispatch report returned'),
      onError: (error, _) => errors.add(error),
    )..start();
    await tester.pump();
    await driver.pause();
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 1);
    driver.resume();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 2);
    expect(
      (errors.single as GlobalSendNativeException).callStatus,
      NativeCallStatus.authenticationFailed,
    );
    await driver.close();
  });

  test(
    'center management pause drains native work and retains wake signals',
    () async {
      final first = Completer<NativeDispatchReport>();
      final resumed = Completer<void>();
      var calls = 0, paused = false;
      final signals = <NativeDispatchSignal>[];
      final driver = NoteSyncDispatchWakeup(
        pump: () async {
          if (++calls == 1) return first.future;
          resumed.complete();
          return report(-1);
        },
        signalNative: signals.add,
        onReport: (_) {},
        onError: (e, _) => fail('$e'),
      )..start();
      final pause = driver.pause().then((_) => paused = true);
      driver.signal(NativeDispatchSignal.authorizationChanged);
      await Future<void>.delayed(Duration.zero);
      expect(paused, false);
      first.complete(report(0));
      await pause;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(calls, 1);
      expect(signals, [NativeDispatchSignal.authorizationChanged]);
      driver.resume();
      await resumed.future;
      await driver.close();
      driver.resume();
      expect(calls, 2);
    },
  );

  test('host uses only SDK wake reports and preserves events arriving during a pump', () async {
    final first = Completer<NativeDispatchReport>();
    final next = Completer<void>();
    final signals = <NativeDispatchSignal>[];
    var calls = 0;
    final driver = NoteSyncDispatchWakeup(
      pump: () async {
        if (++calls == 1) return first.future;
        return report(-1);
      },
      signalNative: signals.add,
      onReport: (_) {
        if (calls == 2) next.complete();
      },
      onError: (e, _) => fail('$e'),
    );
    driver.start();
    driver.signal(NativeDispatchSignal.reconciled);
    driver.signal(NativeDispatchSignal.networkChanged);
    expect(calls, 1);
    first.complete(report(-1));
    await next.future.timeout(const Duration(seconds: 5));
    await driver.close();
    expect(calls, 2);
    expect(signals, [
      NativeDispatchSignal.reconciled,
      NativeDispatchSignal.networkChanged,
    ]);
  });

  test('zero and positive SDK delays advance once each and close waits for active native work', () async {
    final third = Completer<NativeDispatchReport>();
    final started = Completer<void>();
    var calls = 0;
    final driver = NoteSyncDispatchWakeup(
      pump: () async {
        calls++;
        if (calls == 1) return report(0);
        if (calls == 2) return report(10);
        started.complete();
        return third.future;
      },
      signalNative: (_) {},
      onReport: (_) {},
      onError: (e, _) => fail('$e'),
    );
    driver.start();
    await started.future.timeout(const Duration(seconds: 5));
    var closed = false;
    final closing = driver.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    third.complete(report(0));
    await closing;
    expect(calls, 3);
    expect(
      () => driver.signal(NativeDispatchSignal.networkChanged),
      throwsStateError,
    );
  });
}

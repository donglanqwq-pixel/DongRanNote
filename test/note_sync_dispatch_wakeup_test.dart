import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_dispatch_wakeup.dart';

NativeDispatchReport report(int delay) => NativeDispatchReport(
  attempted: true,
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

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_auto_merge_retry.dart';

void main() {
  testWidgets('a failed read retries the same generation after a delay', (
    tester,
  ) async {
    var calls = 0;
    final retry = NoteSyncAutoMergeRetry(
      canRun: () => true,
      stamp: () => (1, 1),
      run: () async {
        if (++calls == 1) throw StateError('temporary read failure');
        return true;
      },
    );
    retry.schedule();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 1);
    await tester.pump(const Duration(milliseconds: 799));
    expect(calls, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, 2);
    retry.schedule();
    await tester.pump(const Duration(hours: 1));
    expect(calls, 2);
  });

  testWidgets(
    'persistent commit failures are bounded and foreground can retry',
    (tester) async {
      var calls = 0;
      var failing = true;
      final retry = NoteSyncAutoMergeRetry(
        canRun: () => true,
        stamp: () => (1, 1),
        run: () async {
          calls++;
          return !failing;
        },
      );
      retry.schedule();
      for (final milliseconds in [400, 800, 1600, 3200]) {
        await tester.pump(Duration(milliseconds: milliseconds));
      }
      expect(calls, 4);
      retry.schedule();
      await tester.pump(const Duration(minutes: 1));
      expect(calls, 4);
      failing = false;
      retry.wake();
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls, 5);
    },
  );

  testWidgets('pause during preparation cannot complete the generation', (
    tester,
  ) async {
    var enabled = true;
    var calls = 0;
    final preparation = Completer<bool>();
    final retry = NoteSyncAutoMergeRetry(
      canRun: () => enabled,
      stamp: () => (1, 1),
      run: () {
        calls++;
        return calls == 1 ? preparation.future : Future.value(true);
      },
    );
    retry.schedule();
    await tester.pump(const Duration(milliseconds: 400));
    enabled = false;
    retry.cancel();
    preparation.complete(false);
    await tester.pump();
    await tester.pump(const Duration(hours: 1));
    expect(calls, 1);
    enabled = true;
    retry.wake();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 2);
  });

  testWidgets('editor availability change during a pass is not overwritten', (
    tester,
  ) async {
    var calls = 0;
    final preparation = Completer<bool>();
    final retry = NoteSyncAutoMergeRetry(
      canRun: () => true,
      stamp: () => (1, 1),
      run: () {
        calls++;
        return calls == 1 ? preparation.future : Future.value(true);
      },
    );
    retry.schedule();
    await tester.pump(const Duration(milliseconds: 400));
    retry.wake(availabilityChanged: true);
    preparation.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 2);
    // A normally deferred open editor is retried when it later closes too.
    retry.wake(availabilityChanged: true);
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 3);
  });

  testWidgets('new catalog or conflict generations survive an in-flight pass', (
    tester,
  ) async {
    for (final conflictChanged in [false, true]) {
      var current = (1, 1);
      var calls = 0;
      final preparation = Completer<bool>();
      final retry = NoteSyncAutoMergeRetry(
        canRun: () => true,
        stamp: () => current,
        run: () {
          calls++;
          return calls == 1 ? preparation.future : Future.value(true);
        },
      );
      retry.schedule();
      await tester.pump(const Duration(milliseconds: 400));
      current = conflictChanged ? (2, 1) : (1, 2);
      retry.schedule();
      preparation.complete(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls, 2);
    }
  });

  testWidgets(
    'a normal null merge is completed, not retried by status or foreground',
    (tester) async {
      var calls = 0;
      final retry = NoteSyncAutoMergeRetry(
        canRun: () => true,
        stamp: () => (1, 1),
        // True is a full pass, including genuine conflicts or missing bases.
        run: () async {
          calls++;
          return true;
        },
      );
      retry.schedule();
      await tester.pump(const Duration(milliseconds: 400));
      retry.schedule();
      retry.wake();
      await tester.pump(const Duration(hours: 1));
      expect(calls, 1);
    },
  );

  testWidgets(
    'close cancels delayed retry and late work cannot schedule more',
    (tester) async {
      var enabled = true;
      var calls = 0;
      final retry = NoteSyncAutoMergeRetry(
        canRun: () => enabled,
        stamp: () => (1, 1),
        run: () async {
          calls++;
          throw StateError('unavailable');
        },
      );
      retry.schedule();
      await tester.pump(const Duration(milliseconds: 400));
      enabled = false;
      retry.cancel();
      await tester.pump(const Duration(hours: 1));
      expect(calls, 1);
    },
  );
  testWidgets('a late successful pass after close leaves no callback', (
    tester,
  ) async {
    var enabled = true;
    var calls = 0;
    final preparation = Completer<bool>();
    final retry = NoteSyncAutoMergeRetry(
      canRun: () => enabled,
      stamp: () => (1, 1),
      run: () {
        calls++;
        return preparation.future;
      },
    );
    retry.schedule();
    await tester.pump(const Duration(milliseconds: 400));
    enabled = false;
    retry.cancel();
    preparation.complete(true);
    await tester.pump();
    await tester.pump(const Duration(hours: 1));
    expect(calls, 1);
  });
}

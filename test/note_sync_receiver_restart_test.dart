import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';
import 'package:lightweight_notes/platform/note_sync_receiver_execution.dart';

class RestartReceiver implements NoteSyncWindowsReceiver {
  int runs = 0, applies = 0, serves = 0;
  @override
  Stream<NoteSyncInboundResult> recoverReceived() async* {
    runs++;
    if (runs > 1) {
      yield const NoteSyncInboundResult(
        's',
        'b',
        null,
        NoteSyncEditorBusyException(),
      );
    }
  }

  @override
  Future<NativeBatchBusinessReceipt?> apply(String s, String b) async {
    applies++;
    throw const NoteSyncEditorBusyException();
  }

  @override
  Future<List<NoteSyncInboundResult>> serveOnce({
    required int acceptTimeoutMs,
    required int ioTimeoutMs,
    required int downloadConnectTimeoutMs,
    required int downloadHeaderTimeoutMs,
    required int downloadIdleTimeoutMs,
    required NativeKnownRevoked knownRevoked,
    required Future<void> Function(NativeBatchDownloadWork) runDownload,
  }) async {
    serves++;
    if (runs == 1) {
      // First accept spans a second; next loop installs a deadline near 2.1s.
      if (serves == 1) {
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        return [];
      }
      throw GlobalSendNativeException(NativeCallStatus.persistenceError.index);
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('restart must reset business-opportunity stopwatch deadline', () async {
    final r = RestartReceiver();
    final stopped = Completer<void>();
    final e = NoteSyncReceiverExecution(
      receiver: r,
      knownRevoked: (_) => false,
      runDownload: (_) async {},
      onResult: (_) {},
      onError: (_, _) {
        stopped.complete();
      },
    );
    try {
      e.start();
      await stopped.future;
      await Future<void>.delayed(Duration.zero);
      e.start();
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(r.runs, 2);
      expect(
        r.applies,
        greaterThan(0),
        reason: 'New run is still waiting for the old run stopwatch deadline.',
      );
    } finally {
      await e.close();
    }
  });
}

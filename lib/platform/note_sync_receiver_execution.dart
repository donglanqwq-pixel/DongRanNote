import 'dart:async';

import '../data/note_sync_editor_guard.dart';
import '../data/store_contract.dart';
import 'native_sync_sdk.dart';
import 'note_sync_windows_receiver.dart';

bool _isSdkBusy(Object? error) =>
    error is GlobalSendNativeException &&
    error.callStatus == NativeCallStatus.busy;

/// One provider's receive execution opportunity. All durable receive state,
/// attachment jobs and transport retry decisions remain in the SDK. The small
/// transient set only gives busy business editors another application chance.
class NoteSyncReceiverExecution {
  NoteSyncReceiverExecution({
    required this.receiver,
    required this.knownRevoked,
    required this.runDownload,
    required this.onResult,
    required this.onError,
    this.onTransferError,
    this.acceptTimeoutMs = 100,
    this.ioTimeoutMs = 5000,
  });
  final NoteSyncWindowsReceiver receiver;
  final NativeKnownRevoked knownRevoked;
  final Future<void> Function(NativeBatchDownloadWork) runDownload;
  final void Function(NoteSyncInboundResult) onResult;
  final void Function(Object, StackTrace) onError;
  final void Function(NativeCallStatus)? onTransferError;
  final int acceptTimeoutMs, ioTimeoutMs;
  final _deferred = <(String, String)>{};
  Future<void>? _running;
  bool _closing = false, _paused = false;
  int _nextBusinessOpportunity = 0;

  void start() {
    if (_closing) throw StateError('同步收件执行者已关闭');
    if (_paused) return;
    if (_running != null) return;
    _nextBusinessOpportunity = 0;
    _running = _run()
        .catchError((Object error, StackTrace stack) {
          onError(error, stack);
        })
        .whenComplete(() => _running = null);
  }

  /// Called on a genuine foreground/editor-ready opportunity. This does not
  /// create or retarget network work.
  void requestBusinessOpportunity() => _nextBusinessOpportunity = 0;

  void _observe(NoteSyncInboundResult result) {
    final id = (result.sourceReplicaId, result.batchId), error = result.error;
    if (_isSdkBusy(error) ||
        error is NoteSyncEditorBusyException ||
        error is StoreConflictException) {
      _deferred.add(id);
    } else {
      // A permanent failure after a transient one must not loop forever.
      _deferred.remove(id);
    }
    onResult(result);
  }

  Future<void> _run() async {
    await for (final result in receiver.recoverReceived()) {
      _observe(result);
      if (_closing || _paused) return;
    }
    final clock = Stopwatch()..start();
    while (!_closing && !_paused) {
      if (clock.elapsedMilliseconds >= _nextBusinessOpportunity) {
        _nextBusinessOpportunity = clock.elapsedMilliseconds + 1000;
        for (final (source, batch) in _deferred.toList()) {
          if (_closing || _paused) return;
          try {
            _observe(
              NoteSyncInboundResult(
                source,
                batch,
                await receiver.apply(source, batch),
                null,
              ),
            );
          } catch (error) {
            _observe(NoteSyncInboundResult(source, batch, null, error));
          }
        }
      }
      if (_closing || _paused) return;
      var busy = false;
      try {
        final results = await receiver.serveOnce(
          acceptTimeoutMs: acceptTimeoutMs,
          ioTimeoutMs: ioTimeoutMs,
          downloadConnectTimeoutMs: ioTimeoutMs,
          downloadHeaderTimeoutMs: ioTimeoutMs,
          downloadIdleTimeoutMs: ioTimeoutMs,
          knownRevoked: knownRevoked,
          runDownload: runDownload,
        );
        for (final result in results) {
          _observe(result);
        }
      } on NoteSyncReceiveFailure catch (failure) {
        final error = failure.error;
        busy = _isSdkBusy(error);
        final recoverable = busy || isNoteSyncConnectionError(error);
        // Contention is local and transient, not a disconnected listener.
        if (!busy) {
          if (recoverable && onTransferError != null) {
            onTransferError!((error as GlobalSendNativeException).callStatus!);
          } else {
            onError(error, failure.stack);
          }
        }
        for (final result in failure.results) {
          _observe(result);
        }
        // A fatal turn still hands off completed business work, but must wait
        // for an explicit restart just like a fatal turn without results.
        if (!recoverable) return;
      } on GlobalSendNativeException catch (error, stack) {
        busy = _isSdkBusy(error);
        if (!busy && !isNoteSyncConnectionError(error)) rethrow;
        // A failed connection ends this accept/download, not the listener.
        // Storage and identity failures stop this run and await an explicit
        // restart after their cause is resolved.
        final report = onTransferError;
        if (!busy) {
          if (report == null) {
            onError(error, stack);
          } else {
            report(error.callStatus!);
          }
        }
      }
      // A busy native call can return immediately. Yield without spinning or
      // creating another executor; close/pause still drain this bounded turn.
      await Future<void>.delayed(Duration(milliseconds: busy ? 50 : 0));
    }
  }

  /// Drain before closing the business client, listener, store or center.
  Future<void> pauseAtCheckpoint() async {
    _paused = true;
    await _running;
  }

  void resumeFromCheckpoint() {
    if (_closing) return;
    _paused = false;
    start();
  }

  /// Drain before closing the business client, listener, store or center.
  Future<void> close() async {
    _closing = true;
    await _running;
    _deferred.clear();
  }
}

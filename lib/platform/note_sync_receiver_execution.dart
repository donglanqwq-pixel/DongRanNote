import 'dart:async';

import '../data/note_sync_editor_guard.dart';
import '../data/store_contract.dart';
import 'native_sync_sdk.dart';
import 'note_sync_windows_receiver.dart';

bool _isSdkBusy(Object? error) =>
    error is GlobalSendNativeException &&
    error.callStatus == NativeCallStatus.busy;

/// A successful live receive turn must identify exactly one authenticated
/// installation, also matched by its applied batch. Recovery is not a turn.
NativeLinkEndpoint? noteSyncConfirmedDirectPeer({
  required Iterable<NativeLinkEndpoint> peers,
  String? localInstallationId,
  required Iterable<NoteSyncInboundResult> results,
  required NativeInboundBatchSource? Function(String, String) sourceFor,
}) {
  final identities = {
    // The TLS trust callback checks our own certificate as well as the
    // remote one. A local check is neither a peer nor a second sender.
    for (final peer in peers)
      if (peer.installationId != localInstallationId)
        (peer.deviceId, peer.applicationId, peer.installationId): peer,
  };
  if (identities.length != 1) return null;
  final peer = identities.values.single;
  for (final result in results) {
    if (result.error != null || result.receipt == null) continue;
    final source = sourceFor(result.sourceReplicaId, result.batchId);
    // The SDK persists a transport tag for ordinary files, but not for
    // syncBatch. The current authenticated listener's RECEIVE identifies
    // that exchange; an untagged record by itself proves nothing.
    if (source != null &&
        (source.transport == NativeInboundTransport.direct ||
            (source.transport == NativeInboundTransport.unknown &&
                result.receivedOnListener)) &&
        source.replicaId == result.sourceReplicaId &&
        source.batchId == result.batchId &&
        source.deviceId == peer.deviceId &&
        source.applicationId == peer.applicationId &&
        source.installationId == peer.installationId) {
      return peer;
    }
  }
  return null;
}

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
    this.onDirectPeer,
    this.localInstallationId,
    this.acceptTimeoutMs = 100,
    this.ioTimeoutMs = 5000,
  });
  final NoteSyncWindowsReceiver receiver;
  final NativeKnownRevoked knownRevoked;
  final Future<void> Function(NativeBatchDownloadWork) runDownload;
  final void Function(NoteSyncInboundResult) onResult;
  final void Function(Object, StackTrace) onError;
  final void Function(NativeCallStatus)? onTransferError;
  final void Function(NativeLinkEndpoint)? onDirectPeer;
  final String? localInstallationId;
  final int acceptTimeoutMs, ioTimeoutMs;
  final _deferred = <(String, String), ({int next, int delay})>{};
  final _clock = Stopwatch()..start();
  Future<void>? _running;
  bool _closing = false, _paused = false;
  int _businessOpportunity = 0;

  void start() {
    if (_closing) throw StateError('同步收件执行者已关闭');
    if (_paused) return;
    if (_running != null) return;
    requestBusinessOpportunity();
    _running = _run()
        .catchError((Object error, StackTrace stack) {
          onError(error, stack);
        })
        .whenComplete(() => _running = null);
  }

  /// Called on a genuine foreground/editor-ready opportunity. This does not
  /// create or retarget network work.
  void requestBusinessOpportunity() {
    _businessOpportunity++;
    for (final id in _deferred.keys.toList()) {
      _deferred[id] = (next: 0, delay: 1000);
    }
  }

  void _observe(NoteSyncInboundResult result) {
    final id = (result.sourceReplicaId, result.batchId), error = result.error;
    if (_isSdkBusy(error) ||
        error is NoteSyncEditorBusyException ||
        error is StoreConflictException) {
      _deferred.putIfAbsent(id, () => (next: 0, delay: 1000));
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
    while (!_closing && !_paused) {
      for (final id in _deferred.keys.toList()) {
        if (_closing || _paused) return;
        final retry = _deferred[id];
        if (retry == null || _clock.elapsedMilliseconds < retry.next) continue;
        final (source, batch) = id;
        final opportunity = _businessOpportunity;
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
        if (_deferred.containsKey(id) && opportunity == _businessOpportunity) {
          // Start the interval after this batch finishes, including a slow
          // failed apply. A genuine opportunity during apply stays pending.
          _deferred[id] = (
            next: _clock.elapsedMilliseconds + retry.delay,
            delay: (retry.delay * 2).clamp(1000, 30000),
          );
        }
      }
      if (_closing || _paused) return;
      var busy = false;
      try {
        final peers = <NativeLinkEndpoint>[];
        final results = await receiver.serveOnce(
          acceptTimeoutMs: acceptTimeoutMs,
          ioTimeoutMs: ioTimeoutMs,
          downloadConnectTimeoutMs: ioTimeoutMs,
          downloadHeaderTimeoutMs: ioTimeoutMs,
          downloadIdleTimeoutMs: ioTimeoutMs,
          knownRevoked: (peer) {
            final denied = knownRevoked(peer);
            if (!denied && onDirectPeer != null) peers.add(peer);
            return denied;
          },
          runDownload: runDownload,
        );
        if (onDirectPeer != null && peers.isNotEmpty && results.isNotEmpty) {
          // This observation is optional. Missing historical source metadata
          // cannot invalidate an already completed receive/application.
          NativeLinkEndpoint? direct;
          try {
            direct = noteSyncConfirmedDirectPeer(
              peers: peers,
              localInstallationId: localInstallationId,
              results: results,
              sourceFor: (source, batch) => receiver.store.inboundSource(
                sourceReplicaId: source,
                batchId: batch,
              ),
            );
          } catch (_) {}
          if (direct != null) onDirectPeer!(direct);
        }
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

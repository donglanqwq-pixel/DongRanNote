import 'dart:async';

import 'package:flutter/services.dart';

import '../data/note_sync_commit.dart';
import 'native_sync_sdk.dart';

Map<String, Object?> androidSyncCommitKey(NoteSyncCommitKey key) => {
  ...key.toJson(),
  'contentDigest': Uint8List.fromList(key.contentDigest),
};

NoteSyncCommitKey androidSyncReadCommitKey(Map value) => NoteSyncCommitKey(
  applicationId: value['applicationId'] as String,
  spaceId: value['spaceId'] as String,
  replicaId: value['replicaId'] as String,
  businessEpoch: value['businessEpoch'] as String,
  sourceReplicaId: value['sourceReplicaId'] as String,
  batchId: value['batchId'] as String,
  contentDigest: value['contentDigest'] as Uint8List,
);

typedef NoteSyncAndroidBinding = ({
  int bindingId,
  int controlPort,
  int attachmentPort,
});

enum NoteReceiveWindow { open, current, finish, receipts }

/// The native dispatcher owns the journal cutoff. Here we only gate
/// inbound opportunities and the attachment source for that same selection.
class NoteMobileSyncPolicy {
  final _clock = Stopwatch()..start();
  int? _network;
  int get permittedNetwork => _network ?? 0;
  bool get restricted => permittedNetwork > 0;
  final _current = <String>{};
  bool get awaitingTap => restricted && _current.isEmpty;
  int _directUntil = 0;
  int _round = 0;
  int get round => _round;
  bool _relaySweep = false;
  int _until = 0;
  bool _needsContinuation = false;
  NoteReceiveWindow _window = NoteReceiveWindow.receipts;
  NoteReceiveWindow get window => restricted ? _window : NoteReceiveWindow.open;
  bool get allowRelayPoll =>
      !restricted || (_relaySweep && _clock.elapsedMilliseconds < _until);
  bool get allowDirect =>
      !restricted ||
      (_clock.elapsedMilliseconds < _directUntil &&
          _clock.elapsedMilliseconds < _until);

  bool updateNetwork(int network, void Function(NativeSyncMode) setMode) {
    if (_network == network) return false;
    setMode(network > 0 ? NativeSyncMode.paused : NativeSyncMode.auto);
    _network = network;
    _round++;
    _directUntil = 0;
    _window = NoteReceiveWindow.receipts;
    _relaySweep = false;
    _current.clear();
    return true;
  }

  void beginManual(
    Iterable<String> pending,
    void Function(NativeSyncMode) setMode,
  ) {
    if (!restricted) return;
    setMode(NativeSyncMode.current);
    _current
      ..clear()
      ..addAll(pending);
    _round++;
    _relaySweep = true;
    _until =
        _clock.elapsedMilliseconds + const Duration(minutes: 1).inMilliseconds;
    _window = NoteReceiveWindow.current;
    _needsContinuation = false;
    extendDirect(_round);
  }

  void retainPending(Iterable<String> pending) {
    if (_current.isNotEmpty) _current.retainAll(pending);
  }

  bool allowsBatch(Object? batchId) =>
      !restricted || _current.contains(batchId);

  bool allowAttachment(Map<String, Object?> row) =>
      row['spaceId'] == nativeFileInboxSpace || allowsBatch(row['batchId']);

  void extendDirect(int round) {
    if (restricted && round == _round) {
      _directUntil = _clock.elapsedMilliseconds + 5000;
    }
  }

  // Seal intake as soon as the last native call returns, before waiting on
  // a possibly busy editor. The two transports share this receive window.
  void gotPage(
    int round, {
    required bool hasMore,
    required int transferStatus,
  }) {
    if (!restricted ||
        round != _round ||
        _window != NoteReceiveWindow.current) {
      return;
    }
    if (transferStatus == NativeCallStatus.notReady.index) {
      _needsContinuation = true;
    }
    if (!hasMore) _window = NoteReceiveWindow.finish;
  }

  void finishPage(
    int round, {
    required bool hasMore,
    required bool needsProof,
  }) {
    if (!restricted || round != _round || hasMore) return;
    if (_window == NoteReceiveWindow.current) {
      // Failed before a final page arrived.
      _relaySweep = false;
    } else if (_needsContinuation) {
      _needsContinuation = false;
      return;
    } else {
      _relaySweep = needsProof && _window == NoteReceiveWindow.finish;
    }
    _window = NoteReceiveWindow.receipts;
  }
}

/// Private same-engine transport adapter. Only the SDK owns durable tasks and
/// routing; these IDs name Java listeners/jobs borrowing the live Dart owners.
class NoteSyncAndroidTransportBridge {
  NoteSyncAndroidTransportBridge({
    this.channel = const MethodChannel('lightweight_notes/sync_transport'),
  });
  final MethodChannel channel;
  final mobile = NoteMobileSyncPolicy();
  Future<int> mobileNetwork() async =>
      (await _call<int>('mobileNetwork', const {}))!;
  // CURRENT clears the SDK's per-round transfer set, so apply it only once
  // for both transports, even with several listening addresses.
  (int, NoteReceiveWindow) _installed = (0, NoteReceiveWindow.open);
  bool _switching = false;
  bool get windowReady =>
      !_switching && _installed == (mobile.round, mobile.window);
  Future<bool> prepareReceiveWindow(NativeDispatchWork work) async {
    if (windowReady) return true;
    if (_switching || _activeReceive != null) return false;
    final wanted = (mobile.round, mobile.window);
    _switching = true;
    try {
      await _call<void>('receiveWindow', {
        'centerId': work.centerId,
        'storeId': work.storeId,
        'mode': wanted.$2.name,
      });
      _installed = wanted;
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.busy) rethrow;
      return false;
    } finally {
      _switching = false;
    }
    return windowReady;
  }

  bool _draining = false, _closed = false;
  Future<void>? _closing;
  Future<Map?>? _activeReceive;
  int _receivePauses = 0;
  final _waitingBindings = <int>{};
  final _retiredBindings = <int>{};

  bool get canReceive {
    if (_draining || _closed) throw StateError('Android 同步传输正在关闭');
    return _receivePauses == 0 && _activeReceive == null;
  }

  /// Transient listener turns only; no request, batch or business pin is queued.
  /// A busy listener cannot repeatedly overtake another ready interface.
  bool canReceiveBinding(int bindingId) {
    if (!canReceive) {
      if (!_retiredBindings.contains(bindingId)) {
        _waitingBindings.add(bindingId);
      }
      return false;
    }
    if (_retiredBindings.contains(bindingId)) return false;
    _waitingBindings.add(bindingId);
    return _waitingBindings.first == bindingId;
  }

  void releaseReceiveInterest(int bindingId) =>
      _waitingBindings.remove(bindingId);

  /// Other addresses need no polling while Java is already serving a socket.
  Future<void> waitForReceiveTurn() async {
    final active = _activeReceive;
    if (active == null) {
      // The owner is between the admission check and serve, or paused.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return;
    }
    try {
      await active;
    } catch (_) {
      // The owning listener reports the result, including any failed turn.
    }
  }

  void retireReceiveBinding(int bindingId) {
    _retiredBindings.add(bindingId);
    releaseReceiveInterest(bindingId);
  }

  /// Java owns an in-flight native inbox lease. Metadata may run only after
  /// that bounded native call returns, without waiting for its business RPCs.
  Future<void> pauseReceives() async {
    if (_draining || _closed) throw StateError('Android 同步传输正在关闭');
    _receivePauses++;
    try {
      await _activeReceive;
    } catch (_) {
      // The receive caller retains its error; admission still becomes paused.
    }
  }

  void resumeReceives() {
    if (_receivePauses == 0) throw StateError('收件执行机会未暂停');
    _receivePauses--;
  }

  Future<T> withReceivesPaused<T>(FutureOr<T> Function() operation) async {
    await pauseReceives();
    try {
      return await operation();
    } finally {
      resumeReceives();
    }
  }

  // Android constructs NotesSyncTransportValues before dispatch, including
  // for queries without fields. Only the separate drain command takes null.
  Future<T?> _call<T>(String method, Map<String, Object?> arguments) async {
    if (_draining || _closed) throw StateError('Android 同步传输正在关闭');
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      final details = error.details;
      if (details is Map && details['status'] is int) {
        throw GlobalSendNativeException(details['status'] as int);
      }
      rethrow;
    }
  }

  Map<String, Object?> _work(NativeDispatchWork work, String group) => {
    'centerId': work.centerId,
    'storeId': work.storeId,
    'groupId': group,
  };

  Future<NoteSyncAndroidBinding> openBinding({
    required NativeDispatchWork work,
    required String group,
    required String address,
    required int attachmentPort,
    int controlPort = 0,
  }) async {
    final result = (await _call<Map>('openBinding', {
      ..._work(work, group),
      'address': address,
      'attachmentPort': attachmentPort,
      if (controlPort != 0) 'controlPort': controlPort,
    }))!;
    return (
      bindingId: result['bindingId'] as int,
      controlPort: result['controlPort'] as int,
      attachmentPort: result['attachmentPort'] as int,
    );
  }

  Future<Map> pollRelay(
    NativeDispatchWork work,
    String group,
    String after,
    String epoch,
    List<Map<String, Object?>> proofs,
  ) async => (await _call<Map>('pollRelay', {
    ..._work(work, group),
    'after': after,
    'epoch': epoch,
    'proofs': proofs,
  }))!;

  Future<void> stopRelay(NativeDispatchWork work, String group) =>
      _call<void>('stopRelay', _work(work, group));

  Future<NativeDispatchReport> pump(
    NativeDispatchWork work,
    String group,
    int attachmentPort,
  ) async {
    final result = (await _call<Map>('pump', {
      ..._work(work, group),
      'attachmentPort': attachmentPort,
    }))!;
    return _dispatchReport(result);
  }

  /// Borrows the same owners on Android's independent ordinary-file worker.
  /// This does not refresh the sync selection or authorize relay fallback.
  Future<NativeDispatchReport> pumpFile(
    NativeDispatchWork work,
    String group,
    int attachmentPort,
    String requestId,
  ) async {
    final result = (await _call<Map>('pumpFile', {
      ..._work(work, group),
      'attachmentPort': attachmentPort,
      'requestId': requestId,
    }))!;
    return _dispatchReport(result);
  }

  NativeDispatchReport _dispatchReport(Map result) => NativeDispatchReport(
    attempted: result['attempted'] as bool,
    transportStatus: result['transportStatus'] as int,
    peerStatus: result['peerStatus'] as int,
    directoryCacheStatus: result['directoryCacheStatus'] as int,
    retryAfterMs: result['retryAfterMs'] as int,
    waitingAuthorization: result['waitingAuthorization'] as int,
    waitingRecovery: result['waitingRecovery'] as int,
    unplanned: result['unplanned'] as int,
    moreToScan: result['moreToScan'] as bool,
  );

  /// Null is an unadmitted local execution opportunity, never a peer reply.
  /// Do not queue here: the caller may hold an epoch pin needed by a restore.
  Future<Map?> serve({
    required int bindingId,
    required String epoch,
    required List<Map<String, Object?>> proofs,
  }) async {
    if (!windowReady || !mobile.allowDirect || !canReceiveBinding(bindingId)) {
      return null;
    }
    releaseReceiveInterest(bindingId);
    final operation = _call<Map>('serve', {
      'permittedNetwork': mobile.permittedNetwork,
      'bindingId': bindingId,
      'epoch': epoch,
      'proofs': proofs,
    });
    _activeReceive = operation;
    try {
      return await operation;
    } finally {
      _activeReceive = null;
    }
  }

  int _fileScopeRevision = 0;

  Future<void> updateFileScopes(
    int bindingId,
    List<Map<String, Object?>> allowed,
  ) {
    if (_retiredBindings.contains(bindingId)) {
      throw StateError('Android 同步监听正在关闭');
    }
    return _call<void>('updateFileScopes', {
      'bindingId': bindingId,
      'revision': ++_fileScopeRevision,
      'allowed': allowed
          .where((row) => row['spaceId'] == nativeFileInboxSpace)
          .toList(),
    });
  }

  Future<void> serveAttachment(
    int bindingId,
    List<Map<String, Object?>> allowed,
  ) => _call<void>('serveAttachment', {
    'bindingId': bindingId,
    'allowed': allowed
        .where((row) => row['spaceId'] != nativeFileInboxSpace)
        .where((row) => !mobile.restricted || mobile.allowAttachment(row))
        .toList(),
    'permittedNetwork': mobile.permittedNetwork,
  });

  Future<void> runDownload(int jobId, NativeDispatchWork work, String group) =>
      _call<void>('runDownload', {..._work(work, group), 'jobId': jobId});
  Future<void> closeDownload(int jobId) =>
      _call<void>('closeDownload', {'jobId': jobId});
  Future<void> closeBinding(int bindingId) {
    retireReceiveBinding(bindingId);
    return _call<void>('closeBinding', {'bindingId': bindingId});
  }

  Future<int> openDiscovery(List<String> interfaces) async {
    final result = (await _call<Map>('openDiscovery', {
      'interfaceIpv4': interfaces,
    }))!;
    return result['discoveryId'] as int;
  }

  Future<NativeDiscoveryDatagram?> receiveDiscovery(int id) async {
    final result = await _call<Map>('receiveDiscovery', {'discoveryId': id});
    if (result == null) return null;
    return NativeDiscoveryDatagram(
      result['actualSourceIp'] as String,
      Uint8List.fromList(result['bytes'] as Uint8List),
    );
  }

  Future<void> sendDiscovery(int id, String address, Uint8List bytes) =>
      _call<void>('sendDiscovery', {
        'discoveryId': id,
        'address': address,
        'bytes': bytes,
      });
  Future<void> closeDiscovery(int id) =>
      _call<void>('closeDiscovery', {'discoveryId': id});
  Future<Uint8List> announcement(
    NativeDispatchWork work,
    String group,
    int port,
  ) async {
    final value = (await _call<Map>('announcement', {
      ..._work(work, group),
      'port': port,
    }))!;
    return Uint8List.fromList(value['bytes'] as Uint8List);
  }

  /// Stop admission and await actual Java network/job/callback settlement before
  /// the caller releases its sole store/center and then the Android key lease.
  Future<void> close() {
    if (_closed) return Future<void>.value();
    _draining = true;
    return _closing ??= channel
        .invokeMethod<void>('drain')
        .then((_) {
          _closed = true;
        })
        .whenComplete(() => _closing = null);
  }
}

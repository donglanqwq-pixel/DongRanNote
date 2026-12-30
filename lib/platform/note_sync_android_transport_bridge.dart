import 'package:flutter/services.dart';

import 'native_sync_sdk.dart';

typedef NoteSyncAndroidBinding = ({int bindingId, int attachmentPort});

/// Android workers borrow the existing SDK owners for ordinary file sending.
class NoteSyncAndroidTransportBridge {
  NoteSyncAndroidTransportBridge({
    this.channel = const MethodChannel('lightweight_notes/sync_transport'),
  });
  final MethodChannel channel;
  bool _draining = false, _closed = false;
  Future<void>? _closing;
  int _scopeRevision = 0;
  final _retiredBindings = <int>{};

  Future<T?> _call<T>(String method, Map<String, Object?> arguments) async {
    if (_draining || _closed) throw StateError('Android 文件传输正在关闭');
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
  }) async {
    final result = (await _call<Map>('openBinding', {
      ..._work(work, group),
      'address': address,
      'attachmentPort': attachmentPort,
    }))!;
    return (
      bindingId: result['bindingId'] as int,
      attachmentPort: result['attachmentPort'] as int,
    );
  }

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

  Future<void> updateAttachmentScopes(
    int bindingId,
    List<Map<String, Object?>> allowed,
  ) {
    if (_retiredBindings.contains(bindingId)) {
      throw StateError('Android 文件监听正在关闭');
    }
    return _call<void>('updateAttachmentScopes', {
      'bindingId': bindingId,
      'revision': ++_scopeRevision,
      'allowed': allowed,
    });
  }

  Future<void> serveAttachment(int bindingId) =>
      _call<void>('serveAttachment', {'bindingId': bindingId});

  Future<void> closeBinding(int bindingId) {
    _retiredBindings.add(bindingId);
    return _call<void>('closeBinding', {'bindingId': bindingId});
  }

  Future<int> openObjects(
    NativeDispatchWork work,
    String group,
    String address,
  ) async => (await _call<int>('openObjects', {
    ..._work(work, group),
    'address': address,
  }))!;

  Future<void> serveObject() => _call<void>('serveObject', {});

  Future<void> closeObjects() => _call<void>('closeObjects', {});

  Future<void> sendObject(
    NativeDispatchWork work,
    String group,
    String deviceId,
    String installationId,
    String spaceId,
    int round,
    Uint8List frame,
  ) => _call<void>('sendObject', {
    ..._work(work, group),
    'deviceId': deviceId,
    'installationId': installationId,
    'spaceId': spaceId,
    'round': round,
    'frame': frame,
  });

  /// Drain native workers before releasing the shared store, center and key.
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

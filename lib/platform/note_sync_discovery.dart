import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'native_sync_sdk.dart';

import 'note_sync_android_transport_bridge.dart';

Future<NativeDiscoveryDatagram?> _receiveDiscovery(
  String libraryPath,
  NativeDiscoveryUdpWork work,
) => Isolate.run(
  () =>
      loadNoteSyncSdk(packagedLibraryPath: Platform.isIOS ? null : libraryPath)
          .receiveDiscoveryUdpWork(work, timeoutMs: 1000),
);

bool _interfaceOpenFailure(Object error) =>
    error is GlobalSendNativeException &&
    error.callStatus == NativeCallStatus.networkError;

class NoteSyncDiscoveryCloseFailure<T> implements Exception {
  NoteSyncDiscoveryCloseFailure(this.owner, this.error, this.stack);
  final T owner;
  final Object error;
  final StackTrace stack;
}

/// Probe serially only after an interface-specific open failure. A probe is
/// fully closed before another opens; there is never a second live owner.
Future<({T owner, List<String> interfaces})> openNoteSyncDiscoveryInterfaces<T>(
  List<String> interfaces, {
  required FutureOr<T> Function(List<String>) open,
  required FutureOr<void> Function(T) close,
}) async {
  try {
    return (owner: await open(interfaces), interfaces: interfaces);
  } catch (error) {
    if (!_interfaceOpenFailure(error) || interfaces.length < 2) rethrow;
  }
  final supported = <String>[];
  for (final address in interfaces) {
    T owner;
    try {
      owner = await open([address]);
    } catch (error) {
      if (!_interfaceOpenFailure(error)) rethrow;
      continue;
    }
    // Do not catch a failed close and open another owner over the live one.
    try {
      await close(owner);
    } catch (error, stack) {
      throw NoteSyncDiscoveryCloseFailure(owner, error, stack);
    }
    supported.add(address);
  }
  if (supported.isEmpty) {
    throw GlobalSendNativeException(NativeCallStatus.networkError.index);
  }
  return (owner: await open(supported), interfaces: supported);
}

/// Execution opportunities for the SDK's native IPv4 discovery socket.
/// Authentication and dispatch remain with the owning session and SDK.
class NoteSyncDiscovery {
  static Future<NoteSyncDiscovery> open({
    required GlobalSendNative core,
    required String libraryPath,
    required List<String> interfaceIpv4,
    required Future<Uint8List?> Function(String address) announcement,
    required Future<void> Function(NativeDiscoveryDatagram) onDatagram,
    required void Function(Object, StackTrace) onError,
    NoteSyncAndroidTransportBridge? androidTransport,
  }) async {
    final discovery = NoteSyncDiscovery(
      core: core,
      libraryPath: libraryPath,
      interfaceIpv4: interfaceIpv4,
      announcement: announcement,
      onDatagram: onDatagram,
      onError: onError,
      androidTransport: androidTransport,
    );
    if (androidTransport != null) {
      late ({int owner, List<String> interfaces}) opened;
      try {
        opened = await openNoteSyncDiscoveryInterfaces<int>(
          interfaceIpv4,
          open: androidTransport.openDiscovery,
          close: androidTransport.closeDiscovery,
        );
      } on NoteSyncDiscoveryCloseFailure<int> catch (failure) {
        // Keep a failed-close owner reachable; a later reconcile must drain
        // this exact handle before attempting another discovery open.
        discovery._androidId = failure.owner;
        discovery._closed = true;
        onError(failure.error, failure.stack);
        return discovery;
      }
      discovery._androidId = opened.owner;
      discovery._sendingInterfaces = List.unmodifiable(opened.interfaces);
      discovery._startOpportunities();
    } else {
      try {
        await discovery._openNative();
      } on NoteSyncDiscoveryCloseFailure<NativeDiscoveryUdp> catch (failure) {
        discovery._udp = failure.owner;
        discovery._closed = true;
        onError(failure.error, failure.stack);
      }
    }
    return discovery;
  }

  NoteSyncDiscovery({
    required this.core,
    required this.libraryPath,
    required List<String> interfaceIpv4,
    required this.announcement,
    required this.onDatagram,
    required this.onError,
    this.androidTransport,
  }) : interfaceIpv4 = List.unmodifiable(interfaceIpv4);

  final GlobalSendNative core;
  final String libraryPath;
  final List<String> interfaceIpv4;
  final Future<Uint8List?> Function(String address) announcement;
  final Future<void> Function(NativeDiscoveryDatagram) onDatagram;
  final void Function(Object, StackTrace) onError;
  final NoteSyncAndroidTransportBridge? androidTransport;
  late List<String> _sendingInterfaces = interfaceIpv4;
  int? _androidId;
  NativeDiscoveryUdp? _udp;
  Future<NativeDiscoveryDatagram?>? _nativeReceive;
  Completer<void>? _sending;
  Future<void>? _closing;
  Timer? _timer;
  bool _closed = false;
  bool _disposed = false;
  bool _announcing = false;
  final _seenPeers = <String, int>{};
  final _clock = Stopwatch()..start();

  bool get active => (_udp != null || _androidId != null) && !_closed;
  bool get coversAllInterfaces =>
      _sendingInterfaces.length == interfaceIpv4.length;

  /// Opens synchronously, then announces immediately and receives off-isolate.
  /// A failed open leaves this instance available for another start attempt.
  void start() {
    if (_closed) throw StateError('同步发现已关闭');
    if (_udp != null) return;
    _udp = core.openDiscoveryUdp(interfaceIpv4: interfaceIpv4);
    _startOpportunities();
  }

  Future<void> _openNative() async {
    final opened = await openNoteSyncDiscoveryInterfaces<NativeDiscoveryUdp>(
      interfaceIpv4,
      open: (interfaces) => core.openDiscoveryUdp(interfaceIpv4: interfaces),
      close: (owner) => owner.close(),
    );
    _udp = opened.owner;
    _sendingInterfaces = List.unmodifiable(opened.interfaces);
    _startOpportunities();
  }

  void _startOpportunities() {
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_announce());
    });
    // The joined socket already queues incoming datagrams. Publish the new
    // port before borrowing it for a blocking receive; otherwise the first
    // announcement has to wait out our own one-second read on a quiet LAN.
    unawaited(_announce().whenComplete(_receive));
  }

  /// A newly arrived peer may have missed our previous multicast. Only
  /// answer authenticated announcements, once per presence, not every nonce.
  void peerSeen(String sourceIp) {
    if (!active) return;
    final now = _clock.elapsedMilliseconds;
    _seenPeers.removeWhere((_, last) => now - last >= 30000);
    final joining = !_seenPeers.containsKey(sourceIp);
    _seenPeers[sourceIp] = now;
    if (joining) announceNow();
  }

  void announceNow() {
    if (active) unawaited(_announce());
  }

  Future<void> _announce() async {
    if (_closed || _announcing) return;
    _announcing = true;
    try {
      for (final address in _sendingInterfaces) {
        if (_closed) return;
        try {
          final bytes = await announcement(address);
          if (_closed) return;
          if (bytes != null) await _send(address, bytes);
        } catch (error, stack) {
          if (!_closed) onError(error, stack);
        }
      }
    } finally {
      _announcing = false;
    }
  }

  Future<void> _send(String address, Uint8List bytes) async {
    final settled = Completer<void>();
    _sending = settled;
    try {
      // The SDK socket grants one native operation at a time. Reserve the
      // gap after receive returns; do not cancel its permanent receive token.
      try {
        await _nativeReceive;
      } catch (_) {
        // The receive loop reports the failure and the socket remains usable.
      }
      if (!_closed) {
        if (androidTransport case final bridge?) {
          await bridge.sendDiscovery(_androidId!, address, bytes);
        } else {
          _udp!.send(address, bytes);
        }
      }
    } finally {
      _sending = null;
      settled.complete();
    }
  }

  Future<void> _receive() async {
    while (!_closed) {
      try {
        final sending = _sending;
        if (sending != null) await sending.future;
        if (_closed) return;
        final pending = androidTransport != null
            ? androidTransport!.receiveDiscovery(_androidId!)
            : _receiveDiscovery(libraryPath, _udp!.toWork());
        _nativeReceive = pending;
        NativeDiscoveryDatagram? datagram;
        try {
          datagram = await pending;
        } finally {
          _nativeReceive = null;
        }
        if (_closed) return;
        if (datagram != null) await onDatagram(datagram);
      } catch (error, stack) {
        if (_closed) return;
        onError(error, stack);
        // A malformed/oversize packet leaves the native socket usable. Bound
        // repeated failures without inventing discovery or network retries.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  /// Stops native work, without awaiting center callbacks queued behind the
  /// session management gate. Those callbacks borrow no UDP handle.
  /// A failed native close retains the owner and can be retried.
  Future<void> close() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    if (_disposed) return Future<void>.value();
    return _closing ??= _closeNative().whenComplete(() => _closing = null);
  }

  Future<void> _closeNative() async {
    if (_androidId case final id?) {
      // Java cancels then drains the actual receive before releasing its
      // native socket and Android multicast lock.
      await androidTransport!.closeDiscovery(id);
      _androidId = null;
    }
    final udp = _udp;
    if (udp != null) {
      udp.cancel();
      try {
        await _nativeReceive;
      } catch (_) {
        // The receive loop handles errors; cancellation need only drain the
        // actual Work future, never a timeout substitute or a center callback.
      }
      udp.close();
      _udp = null;
    }
    _disposed = true;
  }
}

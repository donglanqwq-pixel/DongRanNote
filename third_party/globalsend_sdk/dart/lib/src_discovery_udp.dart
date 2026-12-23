part of 'globalsend_native.dart';

final class _DiscoveryUdpOptions extends Struct {
  @UintPtr()
  external int structSize;
  external Pointer<_IdentityView> interfaces;
  @UintPtr()
  external int count;
  @Uint16()
  external int port;
}

typedef _UdpSinkC = Int32 Function(
  Pointer<Void>,
  _IdentityView,
  Pointer<Uint8>,
  UintPtr,
);
typedef NativeDiscoveryUdpWork = ({int handle});

final class NativeDiscoveryDatagram {
  NativeDiscoveryDatagram(this.actualSourceIp, this.bytes);
  final String actualSourceIp;
  final Uint8List bytes;
}

extension GlobalSendDiscoveryUdp on GlobalSendNative {
  bool get supportsDiscoveryUdp =>
      abiVersion >> 16 == 1 &&
      (abiVersion & 65535) >= 34 &&
      featureBits & (8 | 8589934592) == (8 | 8589934592);
  void _requireDiscoveryUdp() {
    if (!supportsDiscoveryUdp) throw const GlobalSendNativeException(4);
  }

  bool get supportsDiscoveryIpv6 =>
      supportsDiscoveryUdp && (abiVersion & 65535) >= 105;

  NativeDiscoveryUdp openDiscoveryIpv6({
    required List<int> interfaceIndices,
    int listenPort = 53177,
  }) {
    if (!supportsDiscoveryIpv6) throw const GlobalSendNativeException(4);
    if (interfaceIndices.isEmpty ||
        interfaceIndices.length > 64 ||
        listenPort < 0 ||
        listenPort > 65535 ||
        interfaceIndices.any((index) => index <= 0 || index > 0xffffffff)) {
      throw ArgumentError('Invalid IPv6 interfaces or port');
    }
    return using((arena) {
      final indices = arena<Uint32>(interfaceIndices.length);
      for (var i = 0; i < interfaceIndices.length; i++) {
        indices[i] = interfaceIndices[i];
      }
      final handle = arena<Uint64>();
      final port = arena<Uint16>();
      final open = _library
          .lookupFunction<
            Int32 Function(
              Pointer<Uint32>,
              UintPtr,
              Uint16,
              Pointer<Uint64>,
              Pointer<Uint16>,
            ),
            int Function(
              Pointer<Uint32>,
              int,
              int,
              Pointer<Uint64>,
              Pointer<Uint16>,
            )
          >('gs_discovery_udp_open_ipv6');
      _textCheck(
        open(indices, interfaceIndices.length, listenPort, handle, port),
      );
      return NativeDiscoveryUdp._(this, handle.value, port.value);
    });
  }

  NativeDiscoveryUdp openDiscoveryUdp({
    required List<String> interfaceIpv4,
    int listenPort = 53177,
  }) {
    _requireDiscoveryUdp();
    if (listenPort < 0 ||
        listenPort > 65535 ||
        interfaceIpv4.isEmpty ||
        interfaceIpv4.length > 64) {
      throw ArgumentError('Invalid UDP interfaces or port');
    }
    return using((arena) {
      final options = arena<_DiscoveryUdpOptions>();
      final init = _library
          .lookupFunction<
            Int32 Function(Pointer<_DiscoveryUdpOptions>),
            int Function(Pointer<_DiscoveryUdpOptions>)
          >('gs_discovery_udp_options_init');
      _textCheck(init(options));
      final interfaces = arena<_IdentityView>(interfaceIpv4.length);
      for (var i = 0; i < interfaceIpv4.length; i++) {
        interfaces[i] = _linkString(interfaceIpv4[i], 64, arena);
      }
      options.ref
        ..interfaces = interfaces
        ..count = interfaceIpv4.length
        ..port = listenPort;
      final handle = arena<Uint64>();
      final port = arena<Uint16>();
      final open = _library
          .lookupFunction<
            Int32 Function(
              Pointer<_DiscoveryUdpOptions>,
              Pointer<Uint64>,
              Pointer<Uint16>,
            ),
            int Function(
              Pointer<_DiscoveryUdpOptions>,
              Pointer<Uint64>,
              Pointer<Uint16>,
            )
          >('gs_discovery_udp_open');
      _textCheck(open(options, handle, port));
      return NativeDiscoveryUdp._(this, handle.value, port.value);
    });
  }

  /// Blocking: run on a worker isolate; retain the owner until this returns.
  NativeDiscoveryDatagram? receiveDiscoveryUdpWork(
    NativeDiscoveryUdpWork work, {
    required int timeoutMs,
  }) {
    _requireDiscoveryUdp();
    if (timeoutMs < 0 || timeoutMs > 30000)
      throw ArgumentError.value(timeoutMs, 'timeoutMs');
    NativeDiscoveryDatagram? result;
    Object? failure;
    StackTrace? stack;
    final callback = NativeCallable<_UdpSinkC>.isolateLocal((
      Pointer<Void> _,
      _IdentityView ip,
      Pointer<Uint8> bytes,
      int length,
    ) {
      try {
        result = NativeDiscoveryDatagram(
          _copyLinkId(ip),
          Uint8List.fromList(bytes.asTypedList(length)),
        );
        return 0;
      } catch (error, trace) {
        failure = error;
        stack = trace;
        return 3;
      }
    }, exceptionalReturn: 3);
    try {
      final call = _library
          .lookupFunction<
            Int32 Function(
              Uint64,
              Int32,
              Pointer<Void>,
              Pointer<NativeFunction<_UdpSinkC>>,
            ),
            int Function(
              int,
              int,
              Pointer<Void>,
              Pointer<NativeFunction<_UdpSinkC>>,
            )
          >('gs_discovery_udp_receive');
      final status = call(
        work.handle,
        timeoutMs,
        nullptr,
        callback.nativeFunction,
      );
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
      if (status == 13) return null;
      _textCheck(status);
      return result;
    } finally {
      callback.close();
    }
  }
}

/// Raw, unauthenticated datagrams must go through center.receiveDiscovery.
final class NativeDiscoveryUdp {
  NativeDiscoveryUdp._(this._core, this._handle, this.port);
  final GlobalSendNative _core;
  final int _handle;
  final int port;
  bool _closed = false;
  void _live() {
    if (_closed) throw StateError('Discovery UDP is closed');
    _core._requireDiscoveryUdp();
  }

  NativeDiscoveryUdpWork toWork() {
    _live();
    return (handle: _handle);
  }

  void send(String interfaceIpv4, Uint8List bytes) {
    _live();
    using((arena) {
      final call = _core._library
          .lookupFunction<
            Int32 Function(Uint64, _IdentityView, _IdentityView),
            int Function(int, _IdentityView, _IdentityView)
          >('gs_discovery_udp_send');
      _textCheck(
        call(
          _handle,
          _linkString(interfaceIpv4, 64, arena),
          _identityBytes(Uint8List.fromList(bytes), arena),
        ),
      );
    });
  }

  void sendIpv6(int interfaceIndex, Uint8List bytes) {
    _live();
    if (!_core.supportsDiscoveryIpv6) throw const GlobalSendNativeException(4);
    if (interfaceIndex <= 0 || interfaceIndex > 0xffffffff) {
      throw ArgumentError.value(interfaceIndex, 'interfaceIndex');
    }
    using((arena) {
      final call = _core._library
          .lookupFunction<
            Int32 Function(Uint64, Uint32, _IdentityView),
            int Function(int, int, _IdentityView)
          >('gs_discovery_udp_send_ipv6');
      _textCheck(call(_handle, interfaceIndex, _identityBytes(bytes, arena)));
    });
  }

  NativeDiscoveryDatagram? receive({required int timeoutMs}) {
    _live();
    return _core.receiveDiscoveryUdpWork(toWork(), timeoutMs: timeoutMs);
  }

  void cancel() {
    _live();
    _textCheck(
      _core._library.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_discovery_udp_cancel',
      )(_handle),
    );
  }

  void close() {
    _live();
    _textCheck(
      _core._library.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_discovery_udp_close',
      )(_handle),
    );
    _closed = true;
  }
}

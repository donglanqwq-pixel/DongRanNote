part of 'globalsend_native.dart';

/// Public metadata obtained by the core over host-trusted HTTPS.
/// The returned issuer bytes are an owned Dart copy.
final class NativeCenterTrust {
  const NativeCenterTrust(this.instanceId, this.issuerPublicKeyPem);
  final String instanceId;
  final Uint8List issuerPublicKeyPem;
}

/// Trusted public configuration. The core copies it during open.
final class NativeCenterOptions {
  const NativeCenterOptions({
    required this.origin,
    required this.instanceId,
    required this.issuerPublicKeyPem,
    required this.installationId,
    required this.applicationId,
    required this.certificatePem,
    required this.caPem,
    this.windowsTrust = false,
    this.appleTrust = false,
    this.prefix = '',
    this.proxy = '',
    this.connectTimeoutMs = 5000,
    this.totalTimeoutMs = 15000,
  });
  final String origin, prefix, proxy, instanceId, installationId, applicationId;
  final Uint8List issuerPublicKeyPem, certificatePem, caPem;
  final int connectTimeoutMs, totalTimeoutMs;

  /// Opt in to Windows system server trust; [caPem] must be empty.
  final bool windowsTrust;

  /// Opt in to Apple system server trust; [caPem] and [windowsTrust] must be empty and false.
  final bool appleTrust;
}

enum _CenterTrustMode { explicitCa, windows, apple }

final class NativeCenterState {
  const NativeCenterState({
    required this.hasRegistration,
    required this.hasSession,
    required this.hasCredential,
    required this.sessionExpiresAtMs,
    required this.credentialExpiresAtMs,
    required this.groupCount,
  });
  final bool hasRegistration, hasSession, hasCredential;
  final int sessionExpiresAtMs, credentialExpiresAtMs, groupCount;
}

/// Sensitive UTF-8 bytes. Clear [code] after the approved handoff.
final class NativeJoinCredential {
  const NativeJoinCredential._(this.code, this.expiresAtMs);
  final Uint8List code;
  final int expiresAtMs;
}

/// One active installation of the current account and application (ABI 1.125).
final class NativeAppAuthorization {
  const NativeAppAuthorization({
    required this.deviceId,
    required this.installationId,
    required this.name,
    required this.platform,
    required this.createdAt,
    required this.current,
    required this.canRevoke,
    this.lastActiveAt,
  });
  final String deviceId, installationId, name, platform, createdAt;
  final bool current, canRevoke;
  final String? lastActiveAt;
}

/// A single account authorization page. Identity is inferred by the center.
final class NativeAccountAuthorizations {
  const NativeAccountAuthorizations({
    required this.accountId,
    required this.username,
    required this.deviceId,
    required this.applicationId,
    required this.installationId,
    required this.installations,
    required this.nextAfter,
  });
  final String accountId, username, deviceId, applicationId, installationId;
  final List<NativeAppAuthorization> installations;
  final String? nextAfter;
}

enum NativeCenterField {
  deviceId,
  replicaId,
  applicationId,
  installationId,
  membershipPayload,
  membershipSignature,
  groupId,
}

final class NativeCenterErrorInfo {
  const NativeCenterErrorInfo(this.httpStatus, this.transportKind);
  final int httpStatus, transportKind;
}

/// Numeric diagnostics only; never includes request data or key material.
final class NativeCenterException implements Exception {
  const NativeCenterException(this.status, this.httpStatus, this.transportKind);
  final int status, httpStatus, transportKind;
  NativeCallStatus? get callStatus =>
      status >= 0 && status < NativeCallStatus.values.length
      ? NativeCallStatus.values[status]
      : null;
  @override
  String toString() =>
      'GlobalSend center operation failed (status $status, HTTP $httpStatus, transport $transportKind)';
}

final class _CenterOptions extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView origin;
  external _IdentityView prefix;
  external _IdentityView caPem;
  external _IdentityView proxy;
  external _IdentityView instanceId;
  external _IdentityView issuerPublicKeyPem;
  external _IdentityView installationId;
  external _IdentityView applicationId;
  external _IdentityView certificatePem;
  @Uint64()
  external int connectTimeoutMs;
  @Uint64()
  external int totalTimeoutMs;
}

final class _CenterInfo extends Struct {
  @Uint32()
  external int hasRegistration;
  @Uint32()
  external int hasSession;
  @Uint32()
  external int hasCredential;
  @Uint32()
  external int reserved;
  @Int64()
  external int sessionExpiresAtMs;
  @Int64()
  external int credentialExpiresAtMs;
  @Uint64()
  external int groupCount;
}

final class _CenterError extends Struct {
  @Int64()
  external int httpStatus;
  @Int32()
  external int transportKind;
  @Uint32()
  external int reserved;
}

final class _CenterApi {
  _CenterApi(this.core) {
    if (core.abiVersion < 0x00010002 || core.featureBits & 8 == 0) {
      throw UnsupportedError(
        'GlobalSend center requires C ABI 1.2 and center support',
      );
    }
    final lib = core._library;
    init = lib
        .lookupFunction<
          Int32 Function(Pointer<_CenterOptions>),
          int Function(Pointer<_CenterOptions>)
        >('gs_center_options_init');
    open = lib
        .lookupFunction<
          Int32 Function(Pointer<_CenterOptions>, Pointer<Uint64>),
          int Function(Pointer<_CenterOptions>, Pointer<Uint64>)
        >('gs_center_open');
    enroll = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            _IdentityView,
          )
        >('gs_center_enroll');
    join = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView),
          int Function(int, _IdentityView, _IdentityView)
        >('gs_center_join');
    refresh = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, Uint32, Pointer<Uint32>),
          int Function(int, _IdentityView, int, Pointer<Uint32>)
        >('gs_center_refresh');
    restore = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView),
          int Function(int, _IdentityView, _IdentityView)
        >('gs_center_restore_credential');
    state = lib
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_CenterInfo>),
          int Function(int, Pointer<_CenterInfo>)
        >('gs_center_state');
    copy = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            Int32,
            Uint64,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_center_copy');
    error = lib
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_CenterError>),
          int Function(int, Pointer<_CenterError>)
        >('gs_center_last_error');
    cancel = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_center_cancel',
    );
    close = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_center_close',
    );
  }
  final GlobalSendNative core;
  late final int Function(Pointer<_CenterOptions>) init;
  late final int Function(Pointer<_CenterOptions>, Pointer<Uint64>) open;
  late final int Function(
    int,
    _IdentityView,
    _IdentityView,
    _IdentityView,
    _IdentityView,
  )
  enroll;
  late final int Function(int, _IdentityView, _IdentityView) join, restore;
  late final int Function(int, _IdentityView, int, Pointer<Uint32>) refresh;
  late final int Function(int, Pointer<_CenterInfo>) state;
  late final int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
  copy;
  late final int Function(int, Pointer<_CenterError>) error;
  late final int Function(int) cancel, close;
  late final _CenterDirectoryApi directory = _CenterDirectoryApi(core);
}

final class _CenterDirectoryApi {
  _CenterDirectoryApi(GlobalSendNative core) {
    if (!core.supportsCenterDirectory) {
      throw const NativeCenterException(4, 0, -1);
    }
    final lib = core._library;
    publish = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, Pointer<Int64>),
          int Function(int, _IdentityView, Pointer<Int64>)
        >('gs_center_directory_publish');
    list = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView, Pointer<Uint64>),
          int Function(int, _IdentityView, _IdentityView, Pointer<Uint64>)
        >('gs_center_directory_list');
    withdraw = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView),
          int Function(int, _IdentityView)
        >('gs_center_directory_withdraw');
    copy = lib
        .lookupFunction<
          Int32 Function(Uint64, Pointer<Uint8>, UintPtr, Pointer<UintPtr>),
          int Function(int, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_directory_page_copy');
    release = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_directory_page_release',
    );
  }

  late final int Function(int, _IdentityView, Pointer<Int64>) publish;
  late final int Function(int, _IdentityView, _IdentityView, Pointer<Uint64>)
  list;
  late final int Function(int, _IdentityView) withdraw;
  late final int Function(int, Pointer<Uint8>, int, Pointer<UintPtr>) copy;
  late final int Function(int) release;
}

final class _CenterTrustApi {
  _CenterTrustApi(GlobalSendNative core, _CenterTrustMode trust) {
    if (core.abiVersion < 0x00010002 || core.featureBits & 8 == 0) {
      throw UnsupportedError(
        'GlobalSend center requires C ABI 1.2 and center support',
      );
    }
    final lib = core._library;
    init = lib
        .lookupFunction<
          Int32 Function(Pointer<_CenterOptions>),
          int Function(Pointer<_CenterOptions>)
        >('gs_center_options_init');
    fetch = lib
        .lookupFunction<
          Int32 Function(Pointer<_CenterOptions>, Pointer<Uint64>),
          int Function(Pointer<_CenterOptions>, Pointer<Uint64>)
        >(switch (trust) {
          _CenterTrustMode.explicitCa => 'gs_center_fetch_trust',
          _CenterTrustMode.windows => 'gs_center_fetch_trust_windows',
          _CenterTrustMode.apple => 'gs_center_fetch_trust_apple',
        });
    copy = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            Int32,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_center_trust_copy');
    release = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_center_trust_release',
    );
  }
  late final int Function(Pointer<_CenterOptions>) init;
  late final int Function(Pointer<_CenterOptions>, Pointer<Uint64>) fetch;
  late final int Function(int, int, Pointer<Uint8>, int, Pointer<UintPtr>) copy;
  late final int Function(int) release;
}

extension GlobalSendCenter on GlobalSendNative {
  bool get supportsCenterJoinIssuance =>
      abiVersion >= 0x00010015 && featureBits & (8 | 8388608) == (8 | 8388608);

  bool get supportsCenterReplacementIssuance =>
      abiVersion >= 0x0001004c && featureBits & (1 << 58) != 0;

  /// Whether this library supports authenticated center directory operations.
  bool get supportsCenterDirectory =>
      abiVersion >= 0x00010002 && featureBits & (8 | 1024) == (8 | 1024);

  /// Both local symbols exist; center support is checked on the actual call.
  /// Older centers may still return NOT_SUPPORTED. No eager lookup on startup.
  bool get supportsCenterSyncPause =>
      supportsCenterDirectory &&
      _library.providesSymbol('gs_center_set_sync_paused') &&
      _library.providesSymbol('gs_center_sync_pause_remaining');

  bool get supportsRankedCenterDirectory =>
      abiVersion >= 0x00010057 && supportsCenterDirectory;
  bool get supportsRankedFileDeviceDirectory =>
      abiVersion >= 0x0001005c && supportsCenterDirectory;

  /// Whether this library offers the optional Windows system trust mode.
  bool get supportsWindowsCenterTrust =>
      abiVersion >= 0x00010006 && featureBits & (8 | 128) == (8 | 128);

  bool get supportsAppleCenterTrust =>
      abiVersion >= 0x00010041 && featureBits & (1 << 49) != 0;

  bool get supportsAppleEngineCenter =>
      abiVersion >= 0x00010068 &&
      supportsAppleCenterTrust &&
      _library.providesSymbol('gs_engine_owner_open_apple_center');

  _CenterTrustMode _centerTrustMode(
    bool windowsTrust,
    bool appleTrust,
    Uint8List caPem,
  ) {
    if (!windowsTrust && !appleTrust) return _CenterTrustMode.explicitCa;
    if ((windowsTrust && appleTrust) || caPem.isNotEmpty) {
      throw const GlobalSendNativeException(1);
    }
    if (!(appleTrust ? supportsAppleCenterTrust : supportsWindowsCenterTrust)) {
      throw const NativeCenterException(4, 0, -1);
    }
    return appleTrust ? _CenterTrustMode.apple : _CenterTrustMode.windows;
  }

  /// Synchronous initial HTTPS trust lookup on the host background isolate.
  /// Existing optional pins must match; the C++ core validates the response.
  NativeCenterTrust fetchCenterTrust({
    required String origin,
    required Uint8List caPem,
    bool windowsTrust = false,
    bool appleTrust = false,
    String prefix = '',
    String proxy = 'DIRECT',
    String? expectedInstanceId,
    Uint8List? expectedIssuerPublicKeyPem,
    int connectTimeoutMs = 5000,
    int totalTimeoutMs = 15000,
  }) {
    final trust = _centerTrustMode(windowsTrust, appleTrust, caPem);
    final originBytes = _identityEncoded(origin, 2048);
    final prefixBytes = _identityEncoded(prefix, 1024);
    final proxyBytes = _identityEncoded(proxy, 2048);
    final instanceBytes = _identityEncoded(expectedInstanceId ?? '', 128);
    _identityLength(caPem.length, 1024 * 1024);
    _identityLength(expectedIssuerPublicKeyPem?.length ?? 0, 16384);
    for (final timeout in [connectTimeoutMs, totalTimeoutMs]) {
      if (timeout <= 0 || timeout > 2147483647) {
        throw const GlobalSendNativeException(1);
      }
    }
    final api = _CenterTrustApi(this, trust);
    void check(int status) {
      if (status != 0) throw NativeCenterException(status, 0, -1);
    }

    return using((arena) {
      final input = arena<_CenterOptions>();
      check(api.init(input));
      input.ref.origin = _identityBytes(originBytes, arena);
      input.ref.prefix = _identityBytes(prefixBytes, arena);
      input.ref.proxy = _identityBytes(proxyBytes, arena);
      input.ref.caPem = _identityBytes(caPem, arena);
      input.ref.instanceId = _identityBytes(instanceBytes, arena);
      input.ref.issuerPublicKeyPem = _identityBytes(
        expectedIssuerPublicKeyPem ?? Uint8List(0),
        arena,
      );
      input.ref.connectTimeoutMs = connectTimeoutMs;
      input.ref.totalTimeoutMs = totalTimeoutMs;
      // options_init leaves installation/application/certificate views empty.
      final output = arena<Uint64>();
      check(api.fetch(input, output));
      try {
        final handle = output.value;
        Uint8List copy(int field) {
          final required = arena<UintPtr>();
          final status = api.copy(handle, field, nullptr, 0, required);
          if (status != 7) check(status);
          final length = required.value;
          final buffer = length == 0
              ? nullptr.cast<Uint8>()
              : arena<Uint8>(length);
          check(api.copy(handle, field, buffer, length, required));
          return length == 0
              ? Uint8List(0)
              : Uint8List.fromList(buffer.asTypedList(required.value));
        }

        return NativeCenterTrust(utf8.decode(copy(0)), copy(1));
      } finally {
        check(api.release(output.value));
      }
    });
  }

  /// Synchronous. Call from the host's background isolate, not the UI isolate.
  /// Keeps its existing in-memory-only contract.
  NativeCenterClient openCenterClient(NativeCenterOptions options) =>
      _openCenterClient(options, null);

  /// Takes an Android system-trust center staged once by the local JNI host.
  /// The same native library then serves center calls from Dart isolates.
  NativeCenterClient claimAndroidCenterTrust(
    int ticket, {
    int? engineOwnerScope,
  }) {
    if (abiVersion < 0x00010025 || featureBits & 256 == 0) {
      throw UnsupportedError('Android center handoff requires SDK ABI 1.37');
    }
    _unsigned(ticket, 'ticket');
    if (engineOwnerScope != null) _requireEngineOwner(engineOwnerScope);
    final api = _CenterApi(this);
    return using((arena) {
      final output = arena<Uint64>();
      final int status;
      if (engineOwnerScope == null) {
        final claim = _library
            .lookupFunction<
              Int32 Function(Uint64, Pointer<Uint64>),
              int Function(int, Pointer<Uint64>)
            >('gs_center_claim_android_trust');
        status = claim(ticket, output);
      } else {
        final claim = _library
            .lookupFunction<
              Int32 Function(Uint64, Uint64, Pointer<Uint64>),
              int Function(int, int, Pointer<Uint64>)
            >('gs_engine_owner_claim_android_center');
        status = claim(engineOwnerScope, ticket, output);
      }
      if (status != 0) throw NativeCenterException(status, 0, -1);
      try {
        return NativeCenterClient._(api, output.value);
      } catch (_) {
        api.close(output.value);
        rethrow;
      }
    });
  }

  /// Opens C++-managed identity state at a host-selected provider-private path.
  /// The core validates the absolute path and holds its OS lease until close.
  NativeCenterClient openPersistentCenterClient(
    NativeCenterOptions options, {
    required String statePath,
    int? engineOwnerScope,
  }) {
    final pathBytes = _identityEncoded(statePath, 65536);
    if (pathBytes.isEmpty) throw const GlobalSendNativeException(1);
    if (abiVersion < 0x00010003 || featureBits & 16 == 0) {
      throw UnsupportedError(
        'GlobalSend persistent center requires C ABI 1.3 and persistent center support',
      );
    }
    if (engineOwnerScope != null) {
      _requireEngineOwner(engineOwnerScope);
    }
    return _openCenterClient(options, pathBytes, engineOwnerScope);
  }

  NativeCenterClient _openCenterClient(
    NativeCenterOptions options,
    Uint8List? statePath, [
    int? engineOwnerScope,
  ]) {
    final trust = _centerTrustMode(
      options.windowsTrust,
      options.appleTrust,
      options.caPem,
    );
    if (engineOwnerScope != null &&
        (trust == _CenterTrustMode.windows ||
            (trust == _CenterTrustMode.apple && !supportsAppleEngineCenter))) {
      throw const GlobalSendNativeException(4);
    }
    // Check every field before any native input allocation.
    final origin = _identityEncoded(options.origin, 2048);
    final prefix = _identityEncoded(options.prefix, 1024);
    final proxy = _identityEncoded(options.proxy, 2048);
    final instance = _identityEncoded(options.instanceId, 128);
    final installation = _identityEncoded(options.installationId, 128);
    final application = _identityEncoded(options.applicationId, 128);
    _identityLength(options.issuerPublicKeyPem.length, 16384);
    _identityLength(options.certificatePem.length, 16384);
    _identityLength(options.caPem.length, 1024 * 1024);
    // Windows C long is 32-bit; stay within the portable C ABI timeout range.
    for (final timeout in [options.connectTimeoutMs, options.totalTimeoutMs]) {
      if (timeout <= 0 || timeout > 2147483647) {
        throw const GlobalSendNativeException(1);
      }
    }
    final api = _CenterApi(this);
    return using((arena) {
      final input = arena<_CenterOptions>();
      _textCheck(api.init(input));
      input.ref.origin = _identityBytes(origin, arena);
      input.ref.prefix = _identityBytes(prefix, arena);
      input.ref.proxy = _identityBytes(proxy, arena);
      input.ref.instanceId = _identityBytes(instance, arena);
      input.ref.installationId = _identityBytes(installation, arena);
      input.ref.applicationId = _identityBytes(application, arena);
      input.ref.issuerPublicKeyPem = _identityBytes(
        options.issuerPublicKeyPem,
        arena,
      );
      input.ref.certificatePem = _identityBytes(options.certificatePem, arena);
      input.ref.caPem = _identityBytes(options.caPem, arena);
      input.ref.connectTimeoutMs = options.connectTimeoutMs;
      input.ref.totalTimeoutMs = options.totalTimeoutMs;
      final output = arena<Uint64>();
      final int status;
      if (trust != _CenterTrustMode.explicitCa && engineOwnerScope == null) {
        final openSystemTrust = _library
            .lookupFunction<
              Int32 Function(
                Pointer<_CenterOptions>,
                Pointer<_IdentityView>,
                Pointer<Uint64>,
              ),
              int Function(
                Pointer<_CenterOptions>,
                Pointer<_IdentityView>,
                Pointer<Uint64>,
              )
            >(
              trust == _CenterTrustMode.apple
                  ? 'gs_center_open_apple_trust'
                  : 'gs_center_open_windows_trust',
            );
        final path = statePath == null
            ? nullptr.cast<_IdentityView>()
            : (arena<_IdentityView>()..ref = _identityBytes(statePath, arena));
        status = openSystemTrust(input, path, output);
      } else if (statePath == null) {
        status = api.open(input, output);
      } else if (engineOwnerScope != null) {
        final open = _library
            .lookupFunction<
              Int32 Function(
                Uint64,
                Pointer<_CenterOptions>,
                _IdentityView,
                Pointer<Uint64>,
              ),
              int Function(
                int,
                Pointer<_CenterOptions>,
                _IdentityView,
                Pointer<Uint64>,
              )
            >(
              trust == _CenterTrustMode.apple
                  ? 'gs_engine_owner_open_apple_center'
                  : 'gs_engine_owner_open_center',
            );
        status = open(
          engineOwnerScope,
          input,
          _identityBytes(statePath, arena),
          output,
        );
      } else {
        final openPersistent = _library
            .lookupFunction<
              Int32 Function(
                Pointer<_CenterOptions>,
                _IdentityView,
                Pointer<Uint64>,
              ),
              int Function(
                Pointer<_CenterOptions>,
                _IdentityView,
                Pointer<Uint64>,
              )
            >('gs_center_open_persistent');
        status = openPersistent(
          input,
          _identityBytes(statePath, arena),
          output,
        );
      }
      if (status != 0) throw NativeCenterException(status, 0, -1);
      try {
        return NativeCenterClient._(
          api,
          output.value,
          '${options.origin}${options.prefix}',
        );
      } catch (_) {
        api.close(output.value);
        rethrow;
      }
    });
  }
}

/// Borrowed ID for the same-process Android signer; it does not own the center.
typedef NativeAndroidCenterWork = ({int centerId});

/// Only the request ID is public. Keep this object in memory until approval.
final class NativeApplicationAuthorization {
  NativeApplicationAuthorization._(this._center, this.id, this._verifier);
  final NativeCenterClient _center;
  final String id;
  final Uint8List _verifier;
  bool _closed = false;
  String get qrPayload => 'globalsend:pair:$id';
  String? _complete(int action) {
    if (_closed) throw StateError('Authorization already ended');
    final code = _center._authorization(action, id, '', _verifier);
    if (code.isEmpty && action == 1) return null;
    _closed = true;
    _verifier.fillRange(0, _verifier.length, 0);
    return code;
  }

  /// Null while awaiting approval. Pass a non-null result to enroll or enrollSigned.
  String? poll() => _complete(1);
  void cancel() {
    _complete(2);
  }

  /// Forget local verification material after expiry or a failed cancellation.
  /// This does not claim the center processed a cancellation.
  void discard() {
    _closed = true;
    _verifier.fillRange(0, _verifier.length, 0);
  }
}

/// Explicitly owned, process-local handle. Keep one host owner and wait for
/// any borrowed work before closing. The native core owns network I/O and
/// credential persistence; the host decides when to run it.
final class NativeCenterClient {
  NativeCenterClient._(
    this._api,
    this._handle, [
    this.applicationAuthorizationBase,
  ]);

  /// Original HTTPS origin + scoped prefix for this owner. JNI tickets do
  /// not carry a Dart copy; that host supplies its own matching base URI.
  final String? applicationAuthorizationBase;
  final _CenterApi _api;
  final int _handle;

  /// Borrow this process's existing center for AndroidKeyStore signing.
  /// Keep the owner live until the platform call and its callbacks return.
  NativeAndroidCenterWork createAndroidCenterWork() {
    _requireLive();
    return (centerId: _handle);
  }

  bool _closed = false;
  bool _sendingListedLink = false;
  bool get isClosed => _closed;
  void _requireLive() {
    if (_closed) throw StateError('Center client is closed');
    if (_sendingListedLink) throw StateError('Listed link send is active');
  }

  void _check(int status) => _checkCenterStatus(_api, _handle, status);

  T _withKey<T>(
    Uint8List privateKeyPem,
    T Function(Arena, _IdentityView) call,
  ) {
    _requireLive();
    _identityLength(privateKeyPem.length, 16384);
    return using((arena) {
      final key = arena<Uint8>(
        privateKeyPem.isEmpty ? 1 : privateKeyPem.length,
      );
      final bytes = key.asTypedList(privateKeyPem.length);
      try {
        bytes.setAll(0, privateKeyPem);
        final view = arena<_IdentityView>().ref;
        view.data = key;
        view.length = privateKeyPem.length;
        return call(arena, view);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    });
  }

  NativeApplicationAuthorization beginApplicationAuthorization({
    required String name,
    required String platform,
  }) {
    final random = Random.secure();
    final verifier = ascii.encode(
      base64Url
          .encode(List.generate(32, (_) => random.nextInt(256)))
          .replaceAll('=', ''),
    );
    try {
      final id = _authorization(0, name, platform, verifier);
      return NativeApplicationAuthorization._(this, id, verifier);
    } catch (_) {
      verifier.fillRange(0, verifier.length, 0);
      rethrow;
    }
  }

  String _authorization(
    int action,
    String input,
    String platform,
    Uint8List verifier,
  ) {
    _requireLive();
    final request = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint32,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(
            int,
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint8>,
            int,
            Pointer<UintPtr>,
          )
        >('gs_center_app_authorization');
    return _withKey(verifier, (arena, secret) {
      final output = arena<Uint8>(256);
      final written = arena<UintPtr>();
      try {
        _check(
          request(
            _handle,
            action,
            _identityBytes(utf8.encode(input), arena),
            _identityBytes(utf8.encode(platform), arena),
            secret,
            output,
            256,
            written,
          ),
        );
        return ascii.decode(output.asTypedList(written.value));
      } finally {
        output.asTypedList(256).fillRange(0, 256, 0);
      }
    });
  }

  void enroll({
    required String name,
    required String platform,
    required String enrollmentCode,
    required Uint8List privateKeyPem,
  }) {
    _requireLive();
    final encodedName = _identityEncoded(name, 1024);
    final encodedPlatform = _identityEncoded(platform, 16);
    final encodedEnrollmentCode = _identityEncoded(enrollmentCode, 16384);
    _withKey(privateKeyPem, (arena, key) {
      _check(
        _api.enroll(
          _handle,
          _identityBytes(encodedName, arena),
          _identityBytes(encodedPlatform, arena),
          _identityBytes(encodedEnrollmentCode, arena),
          key,
        ),
      );
    });
  }

  void join({
    required String joinCredential,
    required Uint8List privateKeyPem,
  }) {
    _requireLive();
    final code = _identityEncoded(joinCredential, 256);
    _withKey(privateKeyPem, (arena, key) {
      _check(_api.join(_handle, _identityBytes(code, arena), key));
    });
  }

  /// Returns whether native renewal ran. false means not due, not a failure.
  bool refresh({required Uint8List privateKeyPem, bool onlyIfDue = true}) =>
      _withKey(privateKeyPem, (arena, key) {
        final performed = arena<Uint32>();
        _check(_api.refresh(_handle, key, onlyIfDue ? 1 : 0, performed));
        return performed.value != 0;
      });

  void restoreCredential({
    required Uint8List payload,
    required Uint8List signature,
  }) {
    _requireLive();
    _identityLength(payload.length, 65536);
    _identityLength(signature.length, 16384);
    using((arena) {
      _check(
        _api.restore(
          _handle,
          _identityBytes(payload, arena),
          _identityBytes(signature, arena),
        ),
      );
    });
  }

  NativeCenterState state() {
    _requireLive();
    return using((arena) {
      final output = arena<_CenterInfo>();
      _check(_api.state(_handle, output));
      final info = output.ref;
      return NativeCenterState(
        hasRegistration: info.hasRegistration != 0,
        hasSession: info.hasSession != 0,
        hasCredential: info.hasCredential != 0,
        sessionExpiresAtMs: info.sessionExpiresAtMs,
        credentialExpiresAtMs: info.credentialExpiresAtMs,
        groupCount: info.groupCount,
      );
    });
  }

  /// Copies exact bytes, including signed payload bytes. NO_CONTENT is null.
  Uint8List? copy(NativeCenterField field, {int groupIndex = 0}) {
    _requireLive();
    _unsigned(groupIndex, 'groupIndex');
    if (field != NativeCenterField.groupId && groupIndex != 0) {
      throw const GlobalSendNativeException(1);
    }
    return using((arena) {
      final required = arena<UintPtr>();
      final status = _api.copy(
        _handle,
        field.index,
        groupIndex,
        nullptr,
        0,
        required,
      );
      if (status == 13) return null;
      if (status != 7) _check(status);
      final length = required.value;
      final output = length == 0 ? nullptr.cast<Uint8>() : arena<Uint8>(length);
      final copyStatus = _api.copy(
        _handle,
        field.index,
        groupIndex,
        output,
        length,
        required,
      );
      if (copyStatus == 13) return null;
      _check(copyStatus);
      return length == 0
          ? Uint8List(0)
          : Uint8List.fromList(output.asTypedList(required.value));
    });
  }

  /// Issues an add-only join code after explicit user approval of [applicationId].
  /// Run on the host's background isolate with a live session; never log the
  /// result or automatically retry issuance. The code expires after ten minutes.
  NativeJoinCredential issueJoinCredential(String applicationId) {
    _requireLive();
    if (!_api.core.supportsCenterJoinIssuance) {
      throw const NativeCenterException(4, 0, -1);
    }
    final issue = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
            Pointer<Int64>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<Uint8>,
            int,
            Pointer<UintPtr>,
            Pointer<Int64>,
          )
        >('gs_center_issue_join_credential');
    return _issueJoinOutput(
      applicationId,
      (id, buffer, capacity, written, expiry) =>
          issue(_handle, id, buffer, capacity, written, expiry),
    );
  }

  /// Issues a ten-minute code for one existing installation on this device,
  /// after the user approves replacement. Only a current manager can issue it.
  /// Do not log the code or automatically retry issuance.
  NativeJoinCredential issueReplacementCredential(
    String targetInstallationId, {
    bool grantDeviceManagement = false,
  }) {
    _requireLive();
    if (!_api.core.supportsCenterReplacementIssuance) {
      throw const NativeCenterException(4, 0, -1);
    }
    final issue = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Uint32,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
            Pointer<Int64>,
          ),
          int Function(
            int,
            _IdentityView,
            int,
            Pointer<Uint8>,
            int,
            Pointer<UintPtr>,
            Pointer<Int64>,
          )
        >('gs_center_issue_replacement_credential');
    return _issueJoinOutput(
      targetInstallationId,
      (id, buffer, capacity, written, expiry) => issue(
        _handle,
        id,
        grantDeviceManagement ? 1 : 0,
        buffer,
        capacity,
        written,
        expiry,
      ),
    );
  }

  NativeJoinCredential _issueJoinOutput(
    String id,
    int Function(
      _IdentityView,
      Pointer<Uint8>,
      int,
      Pointer<UintPtr>,
      Pointer<Int64>,
    )
    issue,
  ) {
    final encoded = _identityEncoded(id, 128);
    return using((arena) {
      const capacity = 256;
      final buffer = arena<Uint8>(capacity);
      final output = buffer.asTypedList(capacity);
      final written = arena<UintPtr>();
      final expiry = arena<Int64>();
      try {
        _check(
          issue(
            _identityBytes(encoded, arena),
            buffer,
            capacity,
            written,
            expiry,
          ),
        );
        return NativeJoinCredential._(
          output.sublist(0, written.value),
          expiry.value,
        );
      } finally {
        output.fillRange(0, capacity, 0);
      }
    });
  }

  /// Read this account's active installations of this application (ABI 1.125).
  /// Call on the owner worker isolate; no implicit refresh or automatic retry.
  NativeAccountAuthorizations accountAuthorizations({
    String after = '',
    bool includeActivity = false,
  }) {
    _requireLive();
    final lib = _api.core._library;
    final symbol = includeActivity
        ? 'gs_center_account_authorizations_with_activity'
        : 'gs_center_account_authorizations';
    if (!lib.providesSymbol(symbol)) {
      throw const NativeCenterException(4, 0, -1);
    }
    final read = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<Uint8>,
            int,
            Pointer<UintPtr>,
          )
        >(symbol);
    final cursor = _identityEncoded(after, 128);
    final bytes = using((arena) {
      const capacity = 262144;
      final output = arena<Uint8>(capacity);
      final written = arena<UintPtr>();
      _check(
        read(_handle, _identityBytes(cursor, arena), output, capacity, written),
      );
      return Uint8List.fromList(output.asTypedList(written.value));
    });
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    return NativeAccountAuthorizations(
      accountId: json['accountId'] as String,
      username: json['username'] as String,
      deviceId: json['deviceId'] as String,
      applicationId: json['applicationId'] as String,
      installationId: json['installationId'] as String,
      installations: List<NativeAppAuthorization>.unmodifiable(
        (json['installations'] as List<dynamic>).map((value) {
          final row = value as Map<String, dynamic>;
          return NativeAppAuthorization(
            deviceId: row['deviceId'] as String,
            installationId: row['installationId'] as String,
            name: row['name'] as String,
            platform: row['platform'] as String,
            createdAt: row['createdAt'] as String,
            lastActiveAt: row['lastActiveAt'] as String?,
            current: row['current'] as bool,
            canRevoke: row['canRevoke'] as bool,
          );
        }),
      ),
      nextAfter: json['nextAfter'] as String?,
    );
  }

  /// Revoke another exact installation of this account/application (ABI 1.125).
  /// Does not close this client. Failure leaves the target unconfirmed.
  void revokeAppAuthorization({
    required String deviceId,
    required String installationId,
  }) {
    _requireLive();
    final lib = _api.core._library;
    if (!lib.providesSymbol('gs_center_revoke_app_authorization')) {
      throw const NativeCenterException(4, 0, -1);
    }
    final revoke = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, _IdentityView),
          int Function(int, _IdentityView, _IdentityView)
        >('gs_center_revoke_app_authorization');
    final device = _identityEncoded(deviceId, 128);
    final installation = _identityEncoded(installationId, 128);
    using(
      (arena) => _check(
        revoke(
          _handle,
          _identityBytes(device, arena),
          _identityBytes(installation, arena),
        ),
      ),
    );
  }

  /// Rename this installation's device using its current management role.
  /// Requires ABI 1.118 and a live SDK session. Run on the owner worker isolate.
  void renameDevice(String name) {
    _requireLive();
    final value = name.trim();
    if (value.isEmpty || value.runes.length > 80 || value.contains('\u0000')) {
      throw ArgumentError('Expected a device name of 1 to 80 characters');
    }
    final lib = _api.core._library;
    if (!lib.providesSymbol('gs_center_rename_device')) {
      throw const NativeCenterException(4, 0, -1);
    }
    final rename = lib
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView),
          int Function(int, _IdentityView)
        >('gs_center_rename_device');
    final bytes = _identityEncoded(value, 320);
    using((arena) => _check(rename(_handle, _identityBytes(bytes, arena))));
  }

  /// Revoke this installation only, then close this client (ABI 1.118).
  /// Stop old workers first. Status 21 / HTTP 409 requires transferring
  /// management first. A new login needs a fresh identity and state path.
  void signOut() {
    _requireLive();
    final lib = _api.core._library;
    if (!lib.providesSymbol('gs_center_sign_out')) {
      throw const NativeCenterException(4, 0, -1);
    }
    final revoke = lib
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_center_sign_out',
        );
    _check(revoke(_handle));
    close();
  }

  /// Declare installation capabilities after login or association; grants no permission.
  /// UTF-8 JSON: {"capabilities":["sendLink"]}. Run on the host background isolate.
  Uint8List declareCapabilities(Uint8List requestJson) {
    _requireLive();
    _identityLength(requestJson.length, 1024);
    final lib = _api.core._library;
    if (!lib.providesSymbol('gs_center_declare_capabilities')) {
      throw const NativeCenterException(4, 0, -1);
    }
    final declare = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(
            int,
            _IdentityView,
            Pointer<Uint8>,
            int,
            Pointer<UintPtr>,
          )
        >('gs_center_declare_capabilities');
    return using((arena) {
      final output = arena<Uint8>(1024);
      final written = arena<UintPtr>();
      _check(
        declare(
          _handle,
          _identityBytes(requestJson, arena),
          output,
          1024,
          written,
        ),
      );
      return Uint8List.fromList(output.asTypedList(written.value));
    });
  }

  /// Publishes this installation's directory entry; returns UTC expiry in ms.
  int publishDirectory(Uint8List requestJson) {
    _requireLive();
    _identityLength(requestJson.length, 16384);
    final directory = _api.directory;
    return using((arena) {
      final expiry = arena<Int64>();
      _check(
        directory.publish(_handle, _identityBytes(requestJson, arena), expiry),
      );
      return expiry.value;
    });
  }

  /// Returns the original verified UTF-8 JSON from one directory query.
  /// [after] is the previous page's installation ID cursor, not a device ID.
  Uint8List listDirectory(
    String groupId, {
    String? after,
    String? service,
    bool ranked = false,
  }) {
    final page = openDirectoryPage(
      groupId,
      after: after,
      service: service,
      ranked: ranked,
    );
    try {
      return page.copyJson();
    } finally {
      page.close();
    }
  }

  /// Owns one verified page. Close it when the picker drops the snapshot.
  NativeDirectoryPage openDirectoryPage(
    String groupId, {
    String? after,
    String? service,
    bool ranked = false,
  }) {
    _requireLive();
    final group = _identityEncoded(groupId, 128);
    final cursor = _identityEncoded(after ?? '', 128);
    final directory = _api.directory;
    return using((arena) {
      final page = arena<Uint64>();
      _check(
        !ranked && service == null
            ? directory.list(
                _handle,
                _identityBytes(group, arena),
                _identityBytes(cursor, arena),
                page,
              )
            : _listDirectoryService(
                group,
                cursor,
                service ?? '',
                page,
                arena,
                ranked: ranked,
              ),
      );
      try {
        return NativeDirectoryPage._(this, page.value, groupId, service ?? '');
      } catch (_) {
        _textCheck(directory.release(page.value));
        rethrow;
      }
    });
  }

  /// Report an actual foreground user action. Never call from a timer or
  /// replay an earlier action when the center returns.
  int noteForegroundAction(String groupId) {
    _requireLive();
    return _noteForegroundAction(_api, _handle, groupId);
  }

  /// Online ordinary-file candidates for one selected device. The caller owns
  /// the returned page; its ranking is not a grant or an offline cache entry.
  NativeDirectoryPage openRankedFileDevicePage(
    String groupId,
    String targetDeviceId, {
    String? after,
  }) {
    _requireLive();
    if (!_api.core.supportsRankedFileDeviceDirectory) {
      throw const NativeCenterException(4, 0, -1);
    }
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<Uint64>,
          )
        >('gs_center_directory_list_ranked_file_device');
    return using((arena) {
      final page = arena<Uint64>();
      _check(
        call(
          _handle,
          _linkString(groupId, 128, arena),
          _linkString(targetDeviceId, 128, arena),
          _linkString(after ?? '', 128, arena),
          page,
        ),
      );
      try {
        return NativeDirectoryPage._(this, page.value, groupId, 'fileTransfer');
      } catch (_) {
        _textCheck(_api.directory.release(page.value));
        rethrow;
      }
    });
  }

  /// Withdraws this installation's directory entry for [groupId].
  void withdrawDirectory(String groupId, {String? service}) {
    _requireLive();
    final group = _identityEncoded(groupId, 128);
    final directory = _api.directory;
    using((arena) {
      _check(
        service == null
            ? directory.withdraw(_handle, _identityBytes(group, arena))
            : _withdrawDirectoryService(group, service, arena),
      );
    });
  }

  NativeCenterErrorInfo lastError() {
    _requireLive();
    return using((arena) {
      final output = arena<_CenterError>();
      _check(_api.error(_handle, output));
      return NativeCenterErrorInfo(
        output.ref.httpStatus,
        output.ref.transportKind,
      );
    });
  }

  /// Requests cancellation of the current call only. A Dart isolate blocked
  /// inside synchronous FFI cannot service its own cancellation message.
  /// Call this on the owner isolate if another isolate is running borrowed work.
  void cancel() {
    _requireLive();
    _check(_api.cancel(_handle));
  }

  /// Cancels and waits for native I/O settlement. Repeated close is safe.
  void close() {
    if (_closed) return;
    _requireLive();
    _check(_api.close(_handle));
    _closed = true;
  }
}

void _checkCenterStatus(_CenterApi api, int handle, int status) {
  if (status == 0) return;
  final detail = using((arena) {
    final output = arena<_CenterError>();
    if (api.error(handle, output) != 0) {
      return const NativeCenterErrorInfo(0, -1);
    }
    return NativeCenterErrorInfo(
      output.ref.httpStatus,
      output.ref.transportKind,
    );
  });
  throw NativeCenterException(status, detail.httpStatus, detail.transportKind);
}

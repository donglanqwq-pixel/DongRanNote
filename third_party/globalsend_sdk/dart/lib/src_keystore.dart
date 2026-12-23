part of 'globalsend_native.dart';

typedef _KeyAliasC = Int32 Function(
  _IdentityView,
  _IdentityView,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _KeyAliasDart = int Function(
  _IdentityView,
  _IdentityView,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);
typedef _KeyCreateC = Int32 Function(
  _IdentityView,
  _IdentityView,
  Int64,
  Int64,
  Pointer<Uint64>,
);
typedef _KeyCreateDart = int Function(
  _IdentityView,
  _IdentityView,
  int,
  int,
  Pointer<Uint64>,
);
typedef _KeyOpenC = Int32 Function(
  _IdentityView,
  _IdentityView,
  Pointer<Uint64>,
);
typedef _KeyOpenDart = int Function(
  _IdentityView,
  _IdentityView,
  Pointer<Uint64>,
);
typedef _KeyCopyC = Int32 Function(
  Uint64,
  Int32,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _KeyCopyDart = int Function(
  int,
  int,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);
typedef _KeySignC = Int32 Function(
  Uint64,
  _IdentityView,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _KeySignDart = int Function(
  int,
  _IdentityView,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);

void _requireKeyAbi(GlobalSendNative core, int feature) {
  if (core.abiVersion < 0x00010005 || core.featureBits & feature == 0) {
    throw const GlobalSendNativeException(4);
  }
}

extension GlobalSendKeyStore on GlobalSendNative {
  /// A key owned by Windows CNG or the Apple Keychain of the host app.
  bool get supportsPlatformKeyStore => featureBits & (64 | (1 << 50)) != 0;

  /// Shared key locator only; it grants no identity or space authorization.
  String keyAlias(String applicationId, String installationId) {
    _requireKeyAbi(this, 4);
    final a = _identityEncoded(applicationId, _identityMaxIdBytes);
    final i = _identityEncoded(installationId, _identityMaxIdBytes);
    final call = _library.lookupFunction<_KeyAliasC, _KeyAliasDart>(
      'gs_identity_key_alias',
    );
    return using((arena) {
      final app = _identityBytes(a, arena);
      final install = _identityBytes(i, arena);
      return _identityOutput(
        arena,
        (buffer, capacity, required) =>
            call(app, install, buffer, capacity, required),
      );
    });
  }

  /// Create-only, host platform key; dates are explicit UTC milliseconds.
  NativeKeyStoreIdentity createKeyStoreIdentity({
    required String applicationId,
    required String installationId,
    required int notBeforeMs,
    required int notAfterMs,
  }) =>
      _keyStoreIdentity(applicationId, installationId, notBeforeMs, notAfterMs);

  /// Open-only; never recreates a missing installation key.
  NativeKeyStoreIdentity openKeyStoreIdentity({
    required String applicationId,
    required String installationId,
  }) => _keyStoreIdentity(applicationId, installationId, null, null);

  NativeKeyStoreIdentity _keyStoreIdentity(
    String application,
    String installation,
    int? before,
    int? after,
  ) {
    _requireKeyAbi(this, 64 | (1 << 50));
    final a = _identityEncoded(application, _identityMaxIdBytes);
    final i = _identityEncoded(installation, _identityMaxIdBytes);
    final api = _KeyStoreApi(_library);
    // Owner allocation precedes native key ownership, including Dart allocation failure.
    final owner = NativeKeyStoreIdentity._(api);
    return using((arena) {
      final output = arena<Uint64>();
      final app = _identityBytes(a, arena);
      final install = _identityBytes(i, arena);
      _textCheck(
        before == null
            ? api.open(app, install, output)
            : api.create(app, install, before, after!, output),
      );
      owner._handle = output.value;
      return owner;
    });
  }
}

final class _KeyStoreApi {
  _KeyStoreApi(DynamicLibrary library)
    : create = library.lookupFunction<_KeyCreateC, _KeyCreateDart>(
        'gs_keystore_create',
      ),
      open = library.lookupFunction<_KeyOpenC, _KeyOpenDart>(
        'gs_keystore_open',
      ),
      copy = library.lookupFunction<_KeyCopyC, _KeyCopyDart>(
        'gs_keystore_copy',
      ),
      sign = library.lookupFunction<_KeySignC, _KeySignDart>(
        'gs_keystore_sign',
      ),
      delete = library
          .lookupFunction<Int32 Function(Uint64), int Function(int)>(
            'gs_keystore_delete',
          ),
      close = library.lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'gs_keystore_close',
      );
  final _KeyCreateDart create;
  final _KeyOpenDart open;
  final _KeyCopyDart copy;
  final _KeySignDart sign;
  final int Function(int) delete, close;
}

/// Explicitly owned platform key; use the host's serial background isolate.
/// Normal close preserves persistence. No private key material crosses FFI.
final class NativeKeyStoreIdentity {
  NativeKeyStoreIdentity._(this._api);
  final _KeyStoreApi _api;
  int _handle = 0;
  bool get isClosed => _handle == 0;
  int _live() {
    if (_handle == 0) throw const GlobalSendNativeException(10);
    return _handle;
  }

  String _copy(int field) {
    final handle = _live();
    return using(
      (arena) => _identityOutput(
        arena,
        (buffer, capacity, required) =>
            _api.copy(handle, field, buffer, capacity, required),
      ),
    );
  }

  String get certificatePem => _copy(0);
  String get publicKeyPem => _copy(1);
  String get alias => _copy(2);

  /// Pass this method tear-off as NativeIdentitySigner to center/proof methods.
  Uint8List sign(Uint8List rawMessage) {
    final handle = _live();
    if (!_isValidSigningInput(rawMessage)) {
      throw const GlobalSendNativeException(1);
    }
    return using((arena) {
      final message = _identityBytes(rawMessage, arena);
      final required = arena<UintPtr>();
      final status = _api.sign(handle, message, nullptr, 0, required);
      if (status != 7) _textCheck(status);
      final capacity = required.value;
      final output = arena<Uint8>(capacity == 0 ? 1 : capacity);
      _textCheck(_api.sign(handle, message, output, capacity, required));
      return Uint8List.fromList(output.asTypedList(required.value));
    });
  }

  /// Delete only this installation key. Still call close to release the owner.
  void delete() => _textCheck(_api.delete(_live()));

  /// Waits for native operations, preserves the key, and is safe to repeat.
  void close() {
    if (_handle == 0) return;
    _textCheck(_api.close(_handle));
    _handle = 0;
  }
}

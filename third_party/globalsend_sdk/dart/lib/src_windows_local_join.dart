part of 'globalsend_native.dart';

final class _LocalJoinOptions extends Struct {
  @UintPtr()
  external int structSize;
  @Int32()
  external int operation;
  @Uint32()
  external int timeoutMs;
  external _IdentityView application;
  external _IdentityView installation;
  external _IdentityView publicKey;
}

typedef _LocalJoinRequestC = Int32 Function(Pointer<_LocalJoinOptions>, Pointer<_Signer>, Pointer<Uint64>);
typedef _LocalJoinRequestDart = int Function(Pointer<_LocalJoinOptions>, Pointer<_Signer>, Pointer<Uint64>);
typedef _LocalJoinAcceptC = Int32 Function(_IdentityView, Uint32, Pointer<Uint64>);
typedef _LocalJoinAcceptDart = int Function(_IdentityView, int, Pointer<Uint64>);
typedef _LocalJoinRespondC = Int32 Function(Uint64, _IdentityView);
typedef _LocalJoinRespondDart = int Function(int, _IdentityView);

extension GlobalSendWindowsLocalJoin on GlobalSendNative {
  bool get supportsWindowsLocalJoin => abiVersion >= 0x00010074 &&
      _library.providesSymbol('gs_windows_local_join_request');

  /// GS host only. Registers its actual executable, not an app-provided path.
  void registerWindowsLocalJoinHost() {
    _textCheck(_library.lookupFunction<Int32 Function(), int Function()>(
      'gs_windows_local_join_register_host',
    )());
  }

  /// Run on the existing background executor. Returns public centerUrl only;
  /// use the original profile/center trust and key preparation before approval.
  Map<String, dynamic> discoverLocalGlobalSendWindows({
    required String applicationId,
    int timeoutMs = 30000,
  }) => _requestLocalJoin(applicationId, '', '', null, timeoutMs);

  /// No key/center is opened here. Supply the original installation key's
  /// public representation and sign callback on its original executor.
  Map<String, dynamic> requestLocalGlobalSendJoinWindows({
    required String applicationId,
    required String installationId,
    required String publicKeyPem,
    required NativeIdentitySigner signer,
    int timeoutMs = 120000,
  }) => _requestLocalJoin(applicationId, installationId, publicKeyPem, signer, timeoutMs);

  Map<String, dynamic> _requestLocalJoin(String app, String install, String key,
      NativeIdentitySigner? sign, int timeoutMs) => using((arena) {
    if (!supportsWindowsLocalJoin) throw const GlobalSendNativeException(4);
    final options = arena<_LocalJoinOptions>();
    options.ref
      ..structSize = sizeOf<_LocalJoinOptions>()
      ..operation = sign == null ? 0 : 1
      ..timeoutMs = timeoutMs
      ..application = _identityBytes(_identityEncoded(app, 128), arena)
      ..installation = _identityBytes(_identityEncoded(install, 128), arena)
      ..publicKey = _identityBytes(_identityEncoded(key, 16384), arena);
    final output = arena<Uint64>();
    final request = _library.lookupFunction<_LocalJoinRequestC, _LocalJoinRequestDart>(
      'gs_windows_local_join_request',
    );
    if (sign == null) {
      _textCheck(request(options, nullptr, output));
    } else {
      _withSigner(sign, (borrowed, check) {
        final status = request(options, borrowed, output);
        check();
        _textCheck(status);
      });
    }
    try { return localJoinWindowsMetadata(output.value); }
    finally { closeLocalJoinWindowsHandle(output.value); }
  });

  /// Private GS host worker: the returned ID is same-process only. Do not
  /// accept caller identity from the CLI payload; read this verified metadata.
  int acceptLocalJoinWindows(String pipe, {int timeoutMs = 120000}) => using((arena) {
    final output = arena<Uint64>();
    final accept = _library.lookupFunction<_LocalJoinAcceptC, _LocalJoinAcceptDart>(
      'gs_windows_local_join_accept',
    );
    _textCheck(accept(_identityBytes(_identityEncoded(pipe, 200), arena), timeoutMs, output));
    return output.value;
  });

  Map<String, dynamic> localJoinWindowsMetadata(int handle) => using((arena) {
    final copy = _library.lookupFunction<
        Int32 Function(Uint64, Pointer<Uint8>, UintPtr, Pointer<UintPtr>),
        int Function(int, Pointer<Uint8>, int, Pointer<UintPtr>)>(
      'gs_windows_local_join_copy',
    );
    final json = _identityOutput(arena,
      (buffer, capacity, required) => copy(handle, buffer, capacity, required));
    return Map<String, dynamic>.from(jsonDecode(json) as Map);
  });

  /// Consumes the pending request on success AND failure; a lost client does
  /// not leave a code available to another caller or a later request.
  void respondLocalJoinWindows(int handle, Map<String, dynamic> result) => using((arena) {
    final respond = _library.lookupFunction<_LocalJoinRespondC, _LocalJoinRespondDart>(
      'gs_windows_local_join_respond',
    );
    _textCheck(respond(handle, _identityBytes(
      _identityEncoded(jsonEncode(result), 65536), arena)));
  });

  void closeLocalJoinWindowsHandle(int handle) => _textCheck(
    _library.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_windows_local_join_close',
    )(handle),
  );
}

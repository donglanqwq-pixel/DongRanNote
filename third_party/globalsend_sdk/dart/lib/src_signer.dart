part of 'globalsend_native.dart';

/// Signs an owned copy of the complete raw challenge using RSA-SHA256 /
/// PKCS#1 v1.5. Return raw signature bytes, synchronously on this isolate.
typedef NativeIdentitySigner = Uint8List Function(Uint8List message);

const _signerRelayReceiveDomain = 'GlobalSend SDK relay receive v1\x00';
const _signerRelayReceiptDomain = 'GlobalSend SDK relay receipt v1\x00';
const _signerMaxRelayFrameBytes = 1048576;
const _signerMaxRelayIdBytes = 128;
const _signerMaxInputBytes =
    _signerRelayReceiptDomain.length +
    8 * (_signerMaxRelayIdBytes + 1) +
    _signerMaxRelayFrameBytes;

bool _isRelaySigningInput(Uint8List message, String domain, int fields) {
  if (message.length <= domain.length ||
      message.length >
          domain.length +
              fields * (_signerMaxRelayIdBytes + 1) +
              _signerMaxRelayFrameBytes) {
    return false;
  }
  for (var i = 0; i < domain.length; i++) {
    if (message[i] != domain.codeUnitAt(i)) return false;
  }
  var next = domain.length;
  for (var field = 0; field < fields; field++) {
    final start = next;
    while (next < message.length && message[next] != 0) {
      if (next - start == _signerMaxRelayIdBytes) return false;
      next++;
    }
    if (next == start || next == message.length) return false;
    next++;
  }
  // The remaining frame is binary; NUL bytes have no delimiter meaning here.
  final frameLength = message.length - next;
  return frameLength > 0 && frameLength <= _signerMaxRelayFrameBytes;
}

bool _isValidSigningInput(Uint8List message) =>
    message.length <= _identityMaxPayloadBytes ||
    (message.length <= _signerMaxInputBytes &&
        (_isRelaySigningInput(message, _signerRelayReceiveDomain, 2) ||
            _isRelaySigningInput(message, _signerRelayReceiptDomain, 8)));

typedef _SignC = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  UintPtr,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);

final class _Signer extends Struct {
  @UintPtr()
  external int structSize;
  external Pointer<Void> context;
  external Pointer<NativeFunction<_SignC>> sign;
}

void _requireSigner(GlobalSendNative core) {
  if (core.abiVersion < 0x00010004 || core.featureBits & 32 == 0) {
    throw const GlobalSendNativeException(4);
  }
}

T _withSigner<T>(
  NativeIdentitySigner sign,
  T Function(Pointer<_Signer>, void Function()) call,
) {
  Object? failure;
  StackTrace? failureStack;
  final callback = NativeCallable<_SignC>.isolateLocal((
    Pointer<Void> context,
    Pointer<Uint8> message,
    int length,
    Pointer<Uint8> signature,
    int capacity,
    Pointer<UintPtr> written,
  ) {
    try {
      if (message == nullptr ||
          length < 0 ||
          length > _signerMaxInputBytes ||
          signature == nullptr ||
          written == nullptr)
        return 1;
      final rawMessage = message.asTypedList(length);
      if (!_isValidSigningInput(rawMessage)) return 1;
      final bytes = sign(Uint8List.fromList(rawMessage));
      if (bytes.isEmpty ||
          bytes.length > capacity ||
          bytes.length > _identityMaxSignatureBytes)
        return 1;
      signature.asTypedList(bytes.length).setAll(0, bytes);
      written.value = bytes.length;
      return 0;
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
      return 3;
    }
  }, exceptionalReturn: 3);
  try {
    return using((arena) {
      final signer = arena<_Signer>();
      signer.ref.structSize = sizeOf<_Signer>();
      signer.ref.context = nullptr;
      signer.ref.sign = callback.nativeFunction;
      return call(signer, () {
        if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
      });
    });
  } finally {
    callback.close();
  }
}

typedef _ProofSignedC = Int32 Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_Signer>,
  Int64,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _ProofSignedDart = int Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_Signer>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);

extension GlobalSendExternalIdentity on GlobalSendNative {
  /// Query and short-buffer validation never invoke [signer]. The writing call
  /// signs once; the core verifies the result before publishing base64 output.
  String createProofSigned({
    required Uint8List challenge,
    required Uint8List request,
    required String expectedInstance,
    required String purpose,
    required Uint8List publicKeyPem,
    required NativeIdentitySigner signer,
    required int now,
  }) {
    _requireSigner(this);
    _identityLength(challenge.length, _identityMaxPayloadBytes);
    _identityLength(request.length, _identityMaxPayloadBytes);
    _identityLength(publicKeyPem.length, _identityMaxKeyBytes);
    final instance = _identityEncoded(expectedInstance, _identityMaxIdBytes);
    final purposeBytes = _identityEncoded(purpose, _identityMaxPurposeBytes);
    final proof = _library.lookupFunction<_ProofSignedC, _ProofSignedDart>(
      'gs_identity_create_proof_signed',
    );
    return _withSigner(
      signer,
      (nativeSigner, rethrowFailure) => using((arena) {
        final c = _identityBytes(challenge, arena);
        final r = _identityBytes(request, arena);
        final i = _identityBytes(instance, arena);
        final p = _identityBytes(purposeBytes, arena);
        final key = _identityBytes(publicKeyPem, arena);
        return _identityOutput(arena, (buffer, capacity, required) {
          final status = proof(
            c,
            r,
            i,
            p,
            key,
            nativeSigner,
            now,
            buffer,
            capacity,
            required,
          );
          rethrowFailure();
          return status;
        });
      }),
    );
  }
}

extension NativeCenterExternalSigner on NativeCenterClient {
  void enrollSigned({
    required String name,
    required String platform,
    required String enrollmentCode,
    required NativeIdentitySigner signer,
  }) {
    _requireLive();
    _requireSigner(_api.core);
    final n = _identityEncoded(name, 1024);
    final p = _identityEncoded(platform, 16);
    final g = _identityEncoded(enrollmentCode, 16384);
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<_Signer>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            _IdentityView,
            Pointer<_Signer>,
          )
        >('gs_center_enroll_signed');
    _withSigner(
      signer,
      (s, rethrowFailure) => using((arena) {
        final status = call(
          _handle,
          _identityBytes(n, arena),
          _identityBytes(p, arena),
          _identityBytes(g, arena),
          s,
        );
        rethrowFailure();
        _check(status);
      }),
    );
  }

  void joinSigned({
    required String joinCredential,
    required NativeIdentitySigner signer,
  }) {
    _requireLive();
    _requireSigner(_api.core);
    final code = _identityEncoded(joinCredential, 256);
    final call = _api.core._library
        .lookupFunction<
          Int32 Function(Uint64, _IdentityView, Pointer<_Signer>),
          int Function(int, _IdentityView, Pointer<_Signer>)
        >('gs_center_join_signed');
    _withSigner(
      signer,
      (s, rethrowFailure) => using((arena) {
        final status = call(_handle, _identityBytes(code, arena), s);
        rethrowFailure();
        _check(status);
      }),
    );
  }

  bool refreshSigned({
    required NativeIdentitySigner signer,
    bool onlyIfDue = true,
  }) {
    _requireLive();
    return _refreshSigned(_api, _handle, signer, onlyIfDue);
  }

  /// Borrow the existing installation for one refresh in another isolate.
  /// The caller must await the refresh before closing the owning client.
  NativeCenterRefreshWork createRefreshWork() {
    _requireLive();
    _requireSigner(_api.core);
    return NativeCenterRefreshWork._(_handle);
  }
}

final class NativeCenterRefreshWork {
  const NativeCenterRefreshWork._(this._centerId);
  final int _centerId;
}

extension NativeCenterRefreshExecutor on GlobalSendNative {
  /// Runs renewal on the existing center and persistent state, without opening
  /// a second client. Arrange for [signer] to run in the calling isolate.
  bool refreshSignedForCenterWork(
    NativeCenterRefreshWork work, {
    required NativeIdentitySigner signer,
    bool onlyIfDue = true,
  }) => _refreshSigned(_CenterApi(this), work._centerId, signer, onlyIfDue);

  /// A one-shot foreground observation on the existing center; keep its owner alive.
  int noteForegroundActionForCenterWork(
    NativeCenterRefreshWork work,
    String groupId,
  ) => _noteForegroundAction(_CenterApi(this), work._centerId, groupId);
}

int _noteForegroundAction(_CenterApi api, int handle, String groupId) {
  if (!api.core.supportsRankedCenterDirectory) {
    throw const GlobalSendNativeException(4);
  }
  final call = api.core._library
      .lookupFunction<
        Int32 Function(Uint64, _IdentityView, Pointer<Uint64>),
        int Function(int, _IdentityView, Pointer<Uint64>)
      >('gs_center_directory_note_foreground_action');
  return using((arena) {
    final result = arena<Uint64>();
    final group = _identityBytes(_identityEncoded(groupId, 128), arena);
    _checkCenterStatus(api, handle, call(handle, group, result));
    return result.value;
  });
}

bool _refreshSigned(
  _CenterApi api,
  int handle,
  NativeIdentitySigner signer,
  bool onlyIfDue,
) {
  _requireSigner(api.core);
  final call = api.core._library
      .lookupFunction<
        Int32 Function(Uint64, Pointer<_Signer>, Uint32, Pointer<Uint32>),
        int Function(int, Pointer<_Signer>, int, Pointer<Uint32>)
      >('gs_center_refresh_signed');
  return _withSigner(
    signer,
    (s, rethrowFailure) => using((arena) {
      final performed = arena<Uint32>();
      final status = call(handle, s, onlyIfDue ? 1 : 0, performed);
      rethrowFailure();
      _checkCenterStatus(api, handle, status);
      return performed.value != 0;
    }),
  );
}

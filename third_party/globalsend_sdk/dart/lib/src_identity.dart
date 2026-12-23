part of 'globalsend_native.dart';

/// Optional empty expectations are unspecified, never wildcard permissions.
final class NativeMembershipExpectations {
  const NativeMembershipExpectations({
    required this.instanceId,
    this.deviceId = '',
    this.applicationId = '',
    this.installationId = '',
    this.certificateSha256 = '',
  });
  final String instanceId, deviceId, applicationId, installationId;
  final String certificateSha256;
}

final class NativeMembershipInfo {
  const NativeMembershipInfo(
    this.groupCount,
    this.issuedAtMs,
    this.expiresAtMs,
  );
  final int groupCount, issuedAtMs, expiresAtMs;
}

enum NativeMembershipField {
  deviceId,
  applicationId,
  installationId,
  replicaId,
  publicKeyPem,
  certificateSha256,
  groupId,
}

final class _IdentityView extends Struct {
  external Pointer<Uint8> data;
  @UintPtr()
  external int length;
}

final class _MembershipExpectations extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView instanceId;
  external _IdentityView deviceId;
  external _IdentityView applicationId;
  external _IdentityView installationId;
  external _IdentityView certificateSha256;
}

final class _MembershipInfo extends Struct {
  @Uint64()
  external int groupCount;
  @Int64()
  external int issuedAtMs;
  @Int64()
  external int expiresAtMs;
}

typedef _VerifyMembershipC = Int32 Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_MembershipExpectations>,
  Int64,
  Pointer<Uint64>,
);
typedef _VerifyMembershipDart = int Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Pointer<_MembershipExpectations>,
  int,
  Pointer<Uint64>,
);
typedef _CreateProofC = Int32 Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  Int64,
  Pointer<Uint8>,
  UintPtr,
  Pointer<UintPtr>,
);
typedef _CreateProofDart = int Function(
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  _IdentityView,
  int,
  Pointer<Uint8>,
  int,
  Pointer<UintPtr>,
);

final class _IdentityApi {
  _IdentityApi(GlobalSendNative core) {
    if (core.abiVersion < 0x00010001 || core.featureBits & 4 == 0) {
      throw UnsupportedError(
        'GlobalSend identity requires C ABI 1.1 and identity support',
      );
    }
    final lib = core._library;
    init = lib
        .lookupFunction<
          Int32 Function(Pointer<_MembershipExpectations>),
          int Function(Pointer<_MembershipExpectations>)
        >('gs_identity_expectations_init');
    verify = lib.lookupFunction<_VerifyMembershipC, _VerifyMembershipDart>(
      'gs_identity_verify_membership',
    );
    info = lib
        .lookupFunction<
          Int32 Function(Uint64, Pointer<_MembershipInfo>),
          int Function(int, Pointer<_MembershipInfo>)
        >('gs_identity_membership_info');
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
        >('gs_identity_membership_copy');
    release = lib.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_identity_membership_release',
    );
    proof = lib.lookupFunction<_CreateProofC, _CreateProofDart>(
      'gs_identity_create_proof',
    );
    sha = lib
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(_IdentityView, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_identity_sha256_hex');
  }
  late final int Function(Pointer<_MembershipExpectations>) init;
  late final _VerifyMembershipDart verify;
  late final int Function(int, Pointer<_MembershipInfo>) info;
  late final int Function(int, int, int, Pointer<Uint8>, int, Pointer<UintPtr>)
  copy;
  late final int Function(int) release;
  late final _CreateProofDart proof;
  late final int Function(_IdentityView, Pointer<Uint8>, int, Pointer<UintPtr>)
  sha;
}

_IdentityView _identityBytes(Uint8List bytes, Arena arena) {
  final view = arena<_IdentityView>().ref;
  view.length = bytes.length;
  view.data = bytes.isEmpty ? nullptr : arena<Uint8>(bytes.length);
  if (bytes.isNotEmpty) view.data.asTypedList(bytes.length).setAll(0, bytes);
  return view;
}

// Format limits from gs_identity.h; reject before allocating native inputs.
const _identityMaxPayloadBytes = 65536;
const _identityMaxKeyBytes = 16384;
const _identityMaxSignatureBytes = 16384;
const _identityMaxIdBytes = 128;
const _identityMaxPurposeBytes = 16;
const _identityMaxCertificateShaBytes = 64;

void _identityLength(int length, int maximum) {
  if (length > maximum) throw const GlobalSendNativeException(1);
}

Uint8List _identityEncoded(String value, int maximum) {
  _identityLength(value.length, maximum);
  GlobalSendNative._requireValidUtf16(value);
  final bytes = Uint8List.fromList(utf8.encode(value));
  _identityLength(bytes.length, maximum);
  return bytes;
}

String _identityOutput(
  Arena arena,
  int Function(Pointer<Uint8>, int, Pointer<UintPtr>) call,
) {
  final required = arena<UintPtr>();
  final status = call(nullptr, 0, required);
  if (status != 7) _textCheck(status);
  final length = required.value;
  final output = length == 0 ? nullptr.cast<Uint8>() : arena<Uint8>(length);
  _textCheck(call(output, length, required));
  return length == 0 ? '' : utf8.decode(output.asTypedList(length));
}

/// Synchronous identity operations belong on the host's existing work isolate.
/// Inputs must not be changed concurrently during a call. No JSON or crypto is
/// implemented here; all validation and signing run in the C++ core.
extension GlobalSendIdentity on GlobalSendNative {
  NativeMembership verifyMembership({
    required Uint8List payload,
    required Uint8List signature,
    required Uint8List pinnedIssuer,
    required NativeMembershipExpectations expectations,
    required int now,
  }) {
    _identityLength(payload.length, _identityMaxPayloadBytes);
    _identityLength(signature.length, _identityMaxSignatureBytes);
    _identityLength(pinnedIssuer.length, _identityMaxKeyBytes);
    final instance = _identityEncoded(
      expectations.instanceId,
      _identityMaxIdBytes,
    );
    final device = _identityEncoded(expectations.deviceId, _identityMaxIdBytes);
    final application = _identityEncoded(
      expectations.applicationId,
      _identityMaxIdBytes,
    );
    final installation = _identityEncoded(
      expectations.installationId,
      _identityMaxIdBytes,
    );
    final certificate = _identityEncoded(
      expectations.certificateSha256,
      _identityMaxCertificateShaBytes,
    );
    final api = _IdentityApi(this);
    return using((arena) {
      final expected = arena<_MembershipExpectations>();
      _textCheck(api.init(expected));
      expected.ref.instanceId = _identityBytes(instance, arena);
      expected.ref.deviceId = _identityBytes(device, arena);
      expected.ref.applicationId = _identityBytes(application, arena);
      expected.ref.installationId = _identityBytes(installation, arena);
      expected.ref.certificateSha256 = _identityBytes(certificate, arena);
      final output = arena<Uint64>();
      _textCheck(
        api.verify(
          _identityBytes(payload, arena),
          _identityBytes(signature, arena),
          _identityBytes(pinnedIssuer, arena),
          expected,
          now,
          output,
        ),
      );
      try {
        return NativeMembership._(api, output.value);
      } catch (_) {
        api.release(output.value);
        rethrow;
      }
    });
  }

  /// The caller owns and wipes [privateKeyPem]. It is never converted to String.
  /// The binding's temporary native copy is wiped on every exit before free.
  String createProof({
    required Uint8List challenge,
    required Uint8List request,
    required String expectedInstance,
    required String purpose,
    required Uint8List privateKeyPem,
    required int now,
  }) {
    _identityLength(challenge.length, _identityMaxPayloadBytes);
    _identityLength(request.length, _identityMaxPayloadBytes);
    _identityLength(privateKeyPem.length, _identityMaxKeyBytes);
    final instanceBytes = _identityEncoded(
      expectedInstance,
      _identityMaxIdBytes,
    );
    final purposeBytes = _identityEncoded(purpose, _identityMaxPurposeBytes);
    final api = _IdentityApi(this);
    return using((arena) {
      // Allocate first, install cleanup, then copy: even a later allocation or
      // signing failure must not free an unwiped private-key buffer.
      final key = arena<Uint8>(
        privateKeyPem.isEmpty ? 1 : privateKeyPem.length,
      );
      final keyBytes = key.asTypedList(privateKeyPem.length);
      try {
        keyBytes.setAll(0, privateKeyPem);
        final keyView = arena<_IdentityView>().ref;
        keyView.data = key;
        keyView.length = privateKeyPem.length;
        final c = _identityBytes(challenge, arena);
        final r = _identityBytes(request, arena);
        final instance = _identityBytes(instanceBytes, arena);
        final p = _identityBytes(purposeBytes, arena);
        return _identityOutput(
          arena,
          (buffer, capacity, required) => api.proof(
            c,
            r,
            instance,
            p,
            keyView,
            now,
            buffer,
            capacity,
            required,
          ),
        );
      } finally {
        keyBytes.fillRange(0, keyBytes.length, 0);
      }
    });
  }

  String sha256Hex(Uint8List bytes) {
    final api = _IdentityApi(this);
    return using((arena) {
      final view = _identityBytes(bytes, arena);
      return _identityOutput(
        arena,
        (buffer, capacity, required) =>
            api.sha(view, buffer, capacity, required),
      );
    });
  }
}

/// Immutable process-local identity/group membership, not a space, action or
/// device-management grant. Own explicitly with try/finally and [release].
final class NativeMembership {
  NativeMembership._(this._api, this._handle);
  final _IdentityApi _api;
  final int _handle;
  bool _released = false;
  bool get isReleased => _released;
  void _requireLive() {
    if (_released) throw StateError('Membership is released');
  }

  NativeMembershipInfo info() {
    _requireLive();
    return using((arena) {
      final output = arena<_MembershipInfo>();
      _textCheck(_api.info(_handle, output));
      final value = output.ref;
      return NativeMembershipInfo(
        value.groupCount,
        value.issuedAtMs,
        value.expiresAtMs,
      );
    });
  }

  /// Independent immutable UTF-8 field copy; groupIndex is only for groupId.
  String copy(NativeMembershipField field, {int groupIndex = 0}) {
    _requireLive();
    _unsigned(groupIndex, 'groupIndex');
    return using(
      (arena) => _identityOutput(
        arena,
        (buffer, capacity, required) => _api.copy(
          _handle,
          field.index,
          groupIndex,
          buffer,
          capacity,
          required,
        ),
      ),
    );
  }

  List<String> get groups {
    final count = info().groupCount;
    return List<String>.unmodifiable(
      List<String>.generate(
        count,
        (index) => copy(NativeMembershipField.groupId, groupIndex: index),
      ),
    );
  }

  /// Repeated release is safe; subsequent info/copy/groups throw StateError.
  void release() {
    if (_released) return;
    _textCheck(_api.release(_handle));
    _released = true;
  }
}

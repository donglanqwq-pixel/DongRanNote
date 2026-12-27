/// Account and execution windows for one installation on its background owner.
/// No Flutter, device process or second identity is opened by this library.
library;

import 'dart:convert';

import 'globalsend_native.dart';
import 'globalsend_link_runtime.dart';
import 'src_runtime_account.dart';

export 'src_runtime_account.dart'
    show
        RuntimeAccountPhase,
        RuntimeAccountState,
        RuntimeCapability,
        RuntimeExecution,
        RuntimeWorker,
        RuntimeLogin,
        RuntimeLoginResult;

/// Bridge only to AndroidCenterWork.fromDart(work.centerId) and the original
/// AndroidKeyStoreIdentity. Do not log, persist, or reuse handoff material.
abstract interface class RuntimeAndroidSigning {
  Future<void> enroll(NativeAndroidCenterWork work, String name, String code);
  Future<void> join(NativeAndroidCenterWork work, String credential);
  Future<void> refresh(NativeAndroidCenterWork work, {required bool onlyIfDue});
}

final class RuntimeAccountSession extends AccountLifecycle {
  static final _active = Expando<RuntimeAccountSession>();

  /// Takes over center lifetime, not the platform key. Use exactly one
  /// signing path. A JNI owner may supply the same trusted HTTPS base that
  /// created its ticket. Without it the QR path remains usable.
  factory RuntimeAccountSession.bind({
    required NativeCenterClient center,
    required Set<RuntimeCapability> capabilities,
    required RuntimeExecution execution,
    required void Function(Object, StackTrace) onError,
    NativeIdentitySigner? signer,
    RuntimeAndroidSigning? android,
    Uri? androidAuthorizationBase,
  }) {
    if ((android == null) == (signer == null)) {
      throw ArgumentError('Exactly one platform signer is required');
    }
    if (androidAuthorizationBase != null &&
        (android == null || center.applicationAuthorizationBase != null)) {
      throw ArgumentError(
        'Only the original JNI owner supplies an explicit base',
      );
    }
    if (_active[center] != null || center.isClosed) {
      throw StateError('An unbound live center is required');
    }
    final base =
        center.applicationAuthorizationBase ??
        androidAuthorizationBase?.toString();
    if (base != null) authorizationUri(base, 'check');
    final native = _NativeAccount(center, capabilities, signer, android, base);
    final session = RuntimeAccountSession._(native, execution, onError);
    _active[center] = session;
    return session;
  }

  RuntimeAccountSession._(
    _NativeAccount native,
    RuntimeExecution execution,
    void Function(Object, StackTrace) onError,
  ) : super(native, execution, onError);
}

final class _NativeAccount implements AccountPort {
  _NativeAccount(
    this.center,
    Set<RuntimeCapability> requested,
    this.signer,
    this.android,
    this.base,
  ) : capabilities = List.unmodifiable(
        requested.map((item) => item.name).toList()..sort(),
      );
  final NativeCenterClient center;
  final List<String> capabilities;
  final NativeIdentitySigner? signer;
  final RuntimeAndroidSigning? android;
  final String? base;
  @override
  NativeCenterState state() => center.state();
  @override
  AuthorizationStep begin(String name, String platform) {
    if (android != null && platform != 'android')
      throw ArgumentError('Expected Android');
    final flow = center.beginApplicationAuthorization(
      name: name,
      platform: platform,
    );
    return _NativeLogin(this, flow, name, platform);
  }

  @override
  Future<void> refresh({required bool onlyIfDue}) async {
    final bridge = android;
    if (bridge != null) {
      await bridge.refresh(
        center.createAndroidCenterWork(),
        onlyIfDue: onlyIfDue,
      );
    } else {
      center.refreshSigned(signer: signer!, onlyIfDue: onlyIfDue);
    }
  }

  @override
  Future<void> join(String credential) async {
    final bridge = android;
    if (bridge != null) {
      await bridge.join(center.createAndroidCenterWork(), credential);
    } else {
      center.joinSigned(joinCredential: credential, signer: signer!);
    }
  }

  @override
  void declare() {
    center.declareCapabilities(
      utf8.encode(jsonEncode({'capabilities': capabilities})),
    );
  }

  @override
  void signOut() => center.signOut();
  @override
  NativeAccountAuthorizations inventory(bool includeActivity) =>
      center.allAppAuthorizations(includeActivity: includeActivity);
  @override
  void rename(String name) => center.renameDevice(name);
  @override
  void revoke(NativeAppAuthorization row) => center.revokeAppAuthorization(
    deviceId: row.deviceId,
    installationId: row.installationId,
  );
  @override
  void close() => center.close();
}

final class _NativeLogin implements AuthorizationStep {
  _NativeLogin(this.owner, this._flow, this.name, this.platform);
  final _NativeAccount owner;
  final NativeApplicationAuthorization _flow;
  final String name, platform;
  @override
  String get qrPayload => _flow.qrPayload;
  @override
  Uri? get browserUri =>
      owner.base == null ? null : authorizationUri(owner.base!, _flow.id);
  @override
  Future<bool> pollAndEnroll() async {
    final String? code;
    try {
      code = _flow.poll();
    } on NativeCenterException catch (error) {
      // A polling RPC can retry within the original TTL. Once consumed,
      // the grant itself must never be submitted twice.
      if (error.httpStatus <= 0 &&
          (error.callStatus == NativeCallStatus.networkError ||
              error.callStatus == NativeCallStatus.deadlineExceeded ||
              error.callStatus == NativeCallStatus.busy))
        return false;
      rethrow;
    }
    if (code == null) return false;
    final bridge = owner.android;
    if (bridge == null) {
      owner.center.enrollSigned(
        name: name,
        platform: platform,
        enrollmentCode: code,
        signer: owner.signer!,
      );
    } else {
      await bridge.enroll(owner.center.createAndroidCenterWork(), name, code);
    }
    return true;
  }

  @override
  void discard({required bool cancel}) {
    try {
      if (cancel) _flow.cancel();
    } finally {
      _flow.discard();
    }
  }
}

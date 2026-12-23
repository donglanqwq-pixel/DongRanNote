import 'dart:convert';
import 'dart:typed_data';

import 'native_sync_sdk.dart';

typedef NoteSyncCenterOptionsBuilder = NativeCenterOptions Function(
  Uint8List certificatePem,
);

/// Only an explicit absence at key lookup permits first-time creation.
/// A failed certificate read, center open or signature must never replace a key.
T acquireNoteInstallationKey<T>({
  required T Function() open,
  T Function()? createIfMissing,
}) {
  try {
    return open();
  } on GlobalSendNativeException catch (error) {
    if (error.callStatus == NativeCallStatus.recoveryRequired) {
      throw NoteSyncIdentityError('本机同步身份校验失败（读取 20）');
    }
    if (error.callStatus != NativeCallStatus.noContent) rethrow;
    if (createIfMissing == null) {
      throw NoteSyncKeyAbsent();
    }
  }
  try {
    return createIfMissing();
  } on GlobalSendNativeException catch (error) {
    if (error.callStatus != NativeCallStatus.recoveryRequired) rethrow;
    // The synchronous creator has returned. A duplicate or failed readback
    // can still leave a published identity. Never repeat the mutation.
    try {
      return open();
    } on GlobalSendNativeException catch (readback) {
      if (readback.callStatus != NativeCallStatus.noContent &&
          readback.callStatus != NativeCallStatus.recoveryRequired) {
        rethrow;
      }
      throw NoteSyncIdentityError('未能建立本机同步身份（创建 20）');
    }
  }
}

class NoteSyncIdentityError extends StateError {
  NoteSyncIdentityError(super.message);
}

class NoteSyncKeyAbsent extends NoteSyncIdentityError {
  NoteSyncKeyAbsent() : super('未找到本机原有的同步密钥');
}

/// Owns the system-keystore identity and its persistent center on one SDK worker.
/// Windows uses CNG and Apple uses Keychain through the same public SDK API.
/// Enrollment/join and transport remain explicit SDK calls. Opening a saved
/// installation never creates a replacement key or a new device.
class NoteSyncKeyStoreIdentity {
  NoteSyncKeyStoreIdentity._(this._key, this.center, this.engineOwnerScope);
  final NativeKeyStoreIdentity _key;
  final int? engineOwnerScope;

  /// Borrow only on this executor. Drain all native Work before [close].
  final NativeCenterClient center;

  static NoteSyncKeyStoreIdentity create({
    required GlobalSendNative sdk,
    required String applicationId,
    required String installationId,
    required int certificateNotBeforeMs,
    required int certificateNotAfterMs,
    required String statePath,
    required NoteSyncCenterOptionsBuilder options,
    int? engineOwnerScope,
  }) => _attach(
    sdk,
    sdk.createKeyStoreIdentity(
      applicationId: applicationId,
      installationId: installationId,
      notBeforeMs: certificateNotBeforeMs,
      notAfterMs: certificateNotAfterMs,
    ),
    applicationId,
    installationId,
    statePath,
    options,
    engineOwnerScope,
  );

  static NoteSyncKeyStoreIdentity open({
    required GlobalSendNative sdk,
    required String applicationId,
    required String installationId,
    required String statePath,
    required NoteSyncCenterOptionsBuilder options,
    int? engineOwnerScope,
    NativeKeyStoreIdentity Function()? createIfMissing,
  }) => _attach(
    sdk,
    acquireNoteInstallationKey(
      open: () => sdk.openKeyStoreIdentity(
        applicationId: applicationId,
        installationId: installationId,
      ),
      createIfMissing: createIfMissing,
    ),
    applicationId,
    installationId,
    statePath,
    options,
    engineOwnerScope,
  );

  static NoteSyncKeyStoreIdentity _attach(
    GlobalSendNative sdk,
    NativeKeyStoreIdentity key,
    String applicationId,
    String installationId,
    String statePath,
    NoteSyncCenterOptionsBuilder options,
    int? engineOwnerScope,
  ) {
    NativeCenterClient? center;
    try {
      final certificate = key.certificatePem;
      final configuration = options(utf8.encode(certificate));
      if (configuration.applicationId != applicationId ||
          configuration.installationId != installationId ||
          utf8.decode(configuration.certificatePem) != certificate) {
        throw StateError('同步中心配置与本安装密钥不一致');
      }
      center = sdk.openPersistentCenterClient(
        configuration,
        statePath: statePath,
        engineOwnerScope: engineOwnerScope,
      );
      return NoteSyncKeyStoreIdentity._(key, center, engineOwnerScope);
    } catch (_) {
      center?.close();
      // Release the native handle, preserving this exact key for recovery.
      key.close();
      rethrow;
    }
  }

  Uint8List sign(Uint8List message) => _key.sign(message);
  String get publicKeyPem => _key.publicKeyPem;

  /// A busy center remains owned so callers can drain Work and retry close.
  /// Closing never deletes the persisted installation or its system key.
  void close() {
    center.close();
    _key.close();
  }
}

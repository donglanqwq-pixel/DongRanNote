import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import '../data/note_sync_profile.dart';
import 'native_sync_sdk.dart';
import 'note_sync_android_identity_bridge.dart';
import 'note_sync_keystore_identity.dart';

/// One native SDK owner. Android signatures stay in
/// AndroidKeyStore; the center handed to Dart is never reopened by Java.
class NoteSyncRuntimeIdentity {
  NoteSyncRuntimeIdentity._(this.center, this.keyStore, this.android);
  final NativeCenterClient center;
  final NoteSyncKeyStoreIdentity? keyStore;
  final NoteSyncAndroidIdentityBridge? android;
  int? get engineOwnerScope =>
      android?.engineOwnerScope ?? keyStore?.engineOwnerScope;

  static Future<NoteSyncRuntimeIdentity> open({
    required GlobalSendNative core,
    required NoteSyncProfile profile,
    required String root,
    required bool create,
    NoteSyncAndroidIdentityBridge? android,
    int? appleEngineOwnerScope,
    Uint8List? testCa,
  }) async {
    final apple = Platform.isIOS || Platform.isMacOS;
    if (apple &&
        (appleEngineOwnerScope == null || appleEngineOwnerScope <= 0)) {
      throw StateError('Apple 设备身份需要原 engine 的资源作用域');
    }
    if (!apple && appleEngineOwnerScope != null) {
      throw ArgumentError('Apple engine 作用域只用于 Apple 平台');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final until = now + const Duration(days: 365).inMilliseconds;
    if (android != null) {
      await android.openIdentity(
        installationId: profile.installationId,
        create: create,
        certificateNotBeforeMs: create ? now - 60000 : null,
        certificateNotAfterMs: create ? until : null,
      );
      final center = await android.claimCenter(
        core: core,
        profile: profile,
        statePath: '$root/identity-state',
      );
      return NoteSyncRuntimeIdentity._(center, null, android);
    }
    NativeCenterOptions options(Uint8List cert) => NativeCenterOptions(
      origin: profile.origin,
      prefix: profile.prefix,
      instanceId: profile.instanceId,
      issuerPublicKeyPem: utf8.encode(profile.issuerPublicKeyPem),
      applicationId: NoteSyncProfile.applicationId,
      installationId: profile.installationId,
      certificatePem: cert,
      caPem: testCa ?? Uint8List(0),
      windowsTrust: !apple && testCa == null,
      appleTrust: apple && testCa == null,
    );
    final identity = NoteSyncKeyStoreIdentity.open(
      sdk: core,
      applicationId: NoteSyncProfile.applicationId,
      installationId: profile.installationId,
      statePath: '$root/identity-state',
      options: options,
      engineOwnerScope: appleEngineOwnerScope,
      createIfMissing: create && !profile.keyPrepared
          ? () => core.createKeyStoreIdentity(
              applicationId: NoteSyncProfile.applicationId,
              installationId: profile.installationId,
              notBeforeMs: now - 60000,
              notAfterMs: until,
            )
          : null,
    );
    return NoteSyncRuntimeIdentity._(identity.center, identity, null);
  }

  static Future<bool> androidKeyMissing({
    required NoteSyncProfile profile,
    required NoteSyncAndroidIdentityBridge android,
  }) async {
    final exists = await android.identityExists(profile.installationId);
    if (!exists && profile.keyPrepared) {
      throw StateError('原设备安装密钥缺失，请修复原安装');
    }
    return !exists;
  }

  int? _declaredSession;
  bool declarationPending = false;

  // A failed capability update must not prevent local file access.
  // Retain the pending update and retry on the next successful refresh.
  void declareFiles() {
    if (!Platform.isWindows && !Platform.isAndroid && !Platform.isIOS) return;
    final state = center.state();
    if (!state.hasSession ||
        state.sessionExpiresAtMs <= DateTime.now().millisecondsSinceEpoch) {
      return;
    }
    if (_declaredSession == state.sessionExpiresAtMs && !declarationPending) {
      return;
    }
    declarationPending = true;
    try {
      final bytes = center.declareCapabilities(
        utf8.encode('{"capabilities":["sendFiles"]}'),
      );
      final confirmed = jsonDecode(utf8.decode(bytes));
      if (confirmed is! Map ||
          jsonEncode(confirmed['capabilities']) != '["sendFiles"]') {
        return;
      }
      _declaredSession = state.sessionExpiresAtMs;
      declarationPending = false;
    } on NativeCenterException {
      return;
    } on FormatException {
      return;
    }
  }

  Future<void> refresh() async {
    final state = center.state();
    final onlyIfDue =
        state.hasSession &&
        state.sessionExpiresAtMs > DateTime.now().millisecondsSinceEpoch;
    if (!onlyIfDue) _declaredSession = null;
    if (android case final bridge?) {
      await bridge.refresh(
        centerId: center.createAndroidCenterWork().centerId,
        onlyIfDue: onlyIfDue,
      );
    } else {
      center.refreshSigned(signer: keyStore!.sign, onlyIfDue: onlyIfDue);
    }
    declareFiles();
  }

  Future<void> enroll(String name, String secret) async {
    if (android case final bridge?) {
      await bridge.enroll(
        centerId: center.createAndroidCenterWork().centerId,
        name: name,
        enrollmentCode: secret,
      );
    } else {
      center.enrollSigned(
        name: name,
        platform: Platform.operatingSystem,
        enrollmentCode: secret,
        signer: keyStore!.sign,
      );
    }
  }

  Future<void> join(String secret) async {
    if (android case final bridge?) {
      await bridge.join(
        centerId: center.createAndroidCenterWork().centerId,
        joinCredential: secret,
      );
    } else {
      center.joinSigned(joinCredential: secret, signer: keyStore!.sign);
    }
  }

  /// Called only after every borrowed transport work item has actually drained.
  void closeCenter() {
    if (keyStore case final identity?) {
      identity.close();
    } else {
      center.close();
    }
  }
}

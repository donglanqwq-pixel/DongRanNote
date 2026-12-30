import 'dart:convert';

import 'package:flutter/services.dart';

import '../data/note_sync_profile.dart';
import 'native_sync_sdk.dart';

class NoteSyncAndroidPublicIdentity {
  NoteSyncAndroidPublicIdentity(Uint8List certificate, Uint8List publicKey)
    : certificatePem = Uint8List.fromList(certificate),
      publicKeyPem = Uint8List.fromList(publicKey);

  final Uint8List certificatePem, publicKeyPem;
}

/// Private, same-engine SDK adapter. Java owns the non-exportable Android key;
/// the claimed native center belongs only to the Dart runtime.
class NoteSyncAndroidIdentityBridge {
  NoteSyncAndroidIdentityBridge({
    this.channel = const MethodChannel('lightweight_notes/sync_identity'),
  });

  final MethodChannel channel;
  bool _closed = false;
  Future<void>? _closing;
  int? _engineOwnerScope;
  int get engineOwnerScope =>
      _engineOwnerScope ?? (throw StateError('Android 账号中心尚未绑定 engine 资源作用域'));

  Future<String?> deviceName() async {
    _live();
    return channel.invokeMethod<String>('deviceName');
  }

  void _live() {
    if (_closed || _closing != null) throw StateError('Android 设备身份正在关闭');
  }

  Future<Map<String, dynamic>> _map(
    String method,
    Map<String, Object?> args,
  ) async {
    _live();
    final value = await channel.invokeMapMethod<String, dynamic>(method, args);
    if (value == null) throw StateError('Android 发送桥未返回结果');
    return value;
  }

  Uint8List _bytes(Map<String, dynamic> value, String field) {
    final bytes = value[field];
    if (bytes is! Uint8List || bytes.isEmpty) {
      throw StateError('Android 发送桥未返回有效公开身份');
    }
    return Uint8List.fromList(bytes);
  }

  Future<NativeCenterTrust> fetchTrust({
    required String origin,
    required String prefix,
    String? expectedInstanceId,
    Uint8List? expectedIssuerPublicKeyPem,
  }) async {
    final value = await _map('fetchTrust', {
      'origin': origin,
      'prefix': prefix,
      'expectedInstanceId': expectedInstanceId,
      'expectedIssuerPublicKeyPem': expectedIssuerPublicKeyPem,
    });
    final instance = value['instanceId'];
    if (instance is! String || instance.isEmpty) {
      throw StateError('Android 发送桥未返回有效中心身份');
    }
    return NativeCenterTrust(instance, _bytes(value, 'issuerPublicKeyPem'));
  }

  Future<NoteSyncAndroidPublicIdentity> openIdentity({
    required String installationId,
    required bool create,
    int? certificateNotBeforeMs,
    int? certificateNotAfterMs,
  }) async {
    if (create &&
        (certificateNotBeforeMs == null ||
            certificateNotAfterMs == null ||
            certificateNotBeforeMs < 0 ||
            certificateNotAfterMs <= certificateNotBeforeMs)) {
      throw ArgumentError('新设备安装需要明确的证书有效期');
    }
    final value = await _map('openIdentity', {
      'installationId': installationId,
      'create': create,
      if (create) 'certificateNotBeforeMs': certificateNotBeforeMs,
      if (create) 'certificateNotAfterMs': certificateNotAfterMs,
    });
    return NoteSyncAndroidPublicIdentity(
      _bytes(value, 'certificatePem'),
      _bytes(value, 'publicKeyPem'),
    );
  }

  Future<bool> identityExists(String installationId) async {
    final result = await _map('hasIdentity', {
      'installationId': installationId,
    });
    final exists = result['exists'];
    if (exists is! bool) throw StateError('Android 发送桥未返回安装身份状态');
    return exists;
  }

  /// The ticket is neither a center handle nor a persistent credential. Java
  /// retains its SDK handoff until this method has claimed or rejected it.
  Future<NativeCenterClient> claimCenter({
    required GlobalSendNative core,
    required NoteSyncProfile profile,
    required String statePath,
  }) async {
    final value = await _map('prepareCenter', {
      'origin': profile.origin,
      'prefix': profile.prefix,
      'instanceId': profile.instanceId,
      'issuerPublicKeyPem': Uint8List.fromList(
        utf8.encode(profile.issuerPublicKeyPem),
      ),
      'statePath': statePath,
    });
    final ticket = value['ticket'];
    if (ticket is! int || ticket <= 0) {
      throw StateError('Android 发送桥未返回有效交接票据');
    }
    NativeCenterClient? center;
    try {
      try {
        final scope = value['engineOwnerScope'];
        if (scope is! int || scope <= 0) {
          throw StateError('Android 发送桥未返回有效 engine 资源作用域');
        }
        center = core.claimAndroidCenterTrust(ticket, engineOwnerScope: scope);
        _engineOwnerScope = scope;
      } finally {
        await channel.invokeMethod<void>('releaseTicket', {'ticket': ticket});
      }
      return center;
    } catch (_) {
      // A failed release must not lose a successfully claimed native owner.
      center?.close();
      rethrow;
    }
  }

  Future<void> enroll({
    required int centerId,
    required String name,
    required String enrollmentCode,
  }) async {
    _live();
    await channel.invokeMethod<void>('enroll', {
      'centerId': centerId,
      'name': name,
      'enrollmentCode': enrollmentCode,
    });
  }

  Future<void> join({
    required int centerId,
    required String joinCredential,
  }) async {
    _live();
    await channel.invokeMethod<void>('join', {
      'centerId': centerId,
      'joinCredential': joinCredential,
    });
  }

  Future<bool> refresh({required int centerId, required bool onlyIfDue}) async {
    final value = await _map('refresh', {
      'centerId': centerId,
      'onlyIfDue': onlyIfDue,
    });
    final refreshed = value['refreshed'];
    if (refreshed is! bool) throw StateError('Android 发送桥未返回续期结果');
    return refreshed;
  }

  /// The caller first drains all transport work and closes its Dart center and
  /// store. This releases the Java key lease without deleting installation keys.
  Future<void> close() {
    if (_closed) return Future<void>.value();
    return _closing ??= channel
        .invokeMethod<void>('closeIdentity')
        .then((_) {
          _closed = true;
        })
        .whenComplete(() => _closing = null);
  }
}

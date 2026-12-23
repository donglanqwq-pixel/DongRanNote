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
      _engineOwnerScope ?? (throw StateError('Android 同步中心尚未绑定 engine 资源作用域'));

  Future<String?> deviceName() async {
    _live();
    return channel.invokeMethod<String>('deviceName');
  }

  void _live() {
    if (_closed || _closing != null) throw StateError('Android 同步身份正在关闭');
  }

  Future<Map<String, dynamic>> _map(
    String method,
    Map<String, Object?> args,
  ) async {
    _live();
    final value = await channel.invokeMapMethod<String, dynamic>(method, args);
    if (value == null) throw StateError('Android 同步桥未返回结果');
    return value;
  }

  Uint8List _bytes(Map<String, dynamic> value, String field) {
    final bytes = value[field];
    if (bytes is! Uint8List || bytes.isEmpty) {
      throw StateError('Android 同步桥未返回有效公开身份');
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
      throw StateError('Android 同步桥未返回有效中心身份');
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
      throw ArgumentError('新同步安装需要明确的证书有效期');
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
    if (exists is! bool) throw StateError('Android 同步桥未返回安装身份状态');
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
      throw StateError('Android 同步桥未返回有效交接票据');
    }
    NativeCenterClient? center;
    try {
      try {
        final scope = value['engineOwnerScope'];
        if (scope is! int || scope <= 0) {
          throw StateError('Android 同步桥未返回有效 engine 资源作用域');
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

  Future<void> joinLocal({
    required int centerId,
    required NoteSyncProfile profile,
  }) async {
    _live();
    try {
      await channel.invokeMethod<void>('localJoin', {
        'centerId': centerId,
        'origin': profile.origin,
        'prefix': profile.prefix,
        'instanceId': profile.instanceId,
      });
    } on PlatformException catch (error) {
      final message = switch (error.code) {
        'local_no_witnesses' => '未找到可信的关联应用；可使用一次加入码',
        'local_unavailable' => '缺少关联入口，请打开任一已关联应用后重试',
        'local_denied' => '同机可信范围尚未允许此安装；请先在已关联应用中确认',
        'local_not_registered' => '可信应用尚未关联设备；请选择新设备或使用一次加入码',
        'local_center_mismatch' => '关联应用的同步中心与本次配置不一致',
        _ => '同机加入未完成，请重试或使用一次加入码',
      };
      throw StateError(message);
    }
  }

  Future<List<dynamic>> localTrustedApps() async {
    _live();
    return await channel.invokeListMethod<dynamic>('localTrustedApps') ??
        (throw StateError('未取得可信发行配置'));
  }

  Future<Uint8List> localScope(int centerId) async {
    _live();
    final bytes = await channel.invokeMethod<Uint8List>('localScope', {
      'centerId': centerId,
    });
    if (bytes == null) throw StateError('未取得同机可信范围');
    return Uint8List.fromList(bytes);
  }

  Future<void> setLocalScope(int centerId, Uint8List approvedScope) async {
    _live();
    await channel.invokeMethod<void>('localSetScope', {
      'centerId': centerId,
      'approvedScope': approvedScope,
    });
  }

  Future<void> localWitness({
    required int centerId,
    required int requestId,
    required String centerUrl,
    required String instanceId,
    required String deviceId,
    required bool hasRegistration,
  }) async {
    _live();
    await channel.invokeMethod<void>('localWitness', {
      'centerId': centerId,
      'requestId': requestId,
      'centerUrl': centerUrl,
      'instanceId': instanceId,
      'deviceId': deviceId,
      'hasRegistration': hasRegistration,
    });
  }

  Future<bool> refresh({required int centerId, required bool onlyIfDue}) async {
    final value = await _map('refresh', {
      'centerId': centerId,
      'onlyIfDue': onlyIfDue,
    });
    final refreshed = value['refreshed'];
    if (refreshed is! bool) throw StateError('Android 同步桥未返回续期结果');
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

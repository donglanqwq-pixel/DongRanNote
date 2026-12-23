import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../data/note_sync_profile.dart';

/// Public center configuration from the authenticated local SDK pipe. No GS
/// login data, private key or join credential is copied into this value.
class NoteSyncAssociationCenter {
  const NoteSyncAssociationCenter(this.origin, this.prefix);
  final String origin, prefix;

  factory NoteSyncAssociationCenter.fromResponse(
    Map<String, dynamic> response,
  ) {
    if (response['protocolVersion'] != 1) {
      throw const FormatException('请更新本机 GlobalSend 后重试');
    }
    return NoteSyncAssociationCenter.parse(response['centerUrl']);
  }

  factory NoteSyncAssociationCenter.parse(Object? value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.any((s) => s == '.' || s == '..')) {
      throw const FormatException('GlobalSend 返回的中心地址无效');
    }
    var prefix = uri.path;
    if (prefix.endsWith('/')) prefix = prefix.substring(0, prefix.length - 1);
    final origin = uri.replace(path: '').toString();
    // Reuse the provider's address contract before any network/key operation.
    final valid = NoteSyncProfile(
      origin: origin,
      prefix: prefix,
      instanceId: 'pending',
      issuerPublicKeyPem: 'pending',
      installationId: 'pending',
    );
    return NoteSyncAssociationCenter(valid.origin, valid.prefix);
  }

  bool matches(NoteSyncAssociationCenter other) =>
      origin == other.origin && prefix == other.prefix;
}

NoteSyncAssociationCenter noteSyncDiscoveredCenter(
  Map<String, dynamic> response,
) {
  _checkAssociationState(response, expected: 'ready');
  if (response['operation'] != 0 ||
      response['applicationId'] != NoteSyncProfile.applicationId ||
      response['installationId'] != '' ||
      response['publicKeySha256'] != '') {
    throw const FormatException('GlobalSend 发现结果的应用绑定无效');
  }
  return NoteSyncAssociationCenter.fromResponse(response);
}

/// Null means an explicit decline. All other failures retain the original
/// installation and pin; none authorizes enrollment or a new key.
String? noteSyncApprovedCredential(
  Map<String, dynamic> response, {
  required NoteSyncAssociationCenter discovered,
  required NoteSyncProfile profile,
  required String publicKeyPem,
  required int nowMillis,
}) {
  if (response['protocolVersion'] != 1) {
    throw const FormatException('请更新本机 GlobalSend 后重试');
  }
  if (response['operation'] != 1 ||
      response['applicationId'] != NoteSyncProfile.applicationId ||
      response['installationId'] != profile.installationId ||
      response['publicKeySha256'] !=
          sha256.convert(utf8.encode(publicKeyPem)).toString()) {
    throw const FormatException('GlobalSend 授权结果与本安装不匹配');
  }
  if (response['state'] == 'declined') return null;
  _checkAssociationState(response, expected: 'approved');
  final center = NoteSyncAssociationCenter.fromResponse(response);
  if (!center.matches(discovered) ||
      center.origin != profile.origin ||
      center.prefix != profile.prefix) {
    throw StateError('GlobalSend 授权期间中心发生变化，原配置保持不变');
  }
  final code = response['joinCredential'], expiry = response['expiresAtMs'];
  if (code is! String ||
      code.isEmpty ||
      utf8.encode(code).length > 65536 ||
      expiry is! int ||
      expiry <= nowMillis) {
    throw const FormatException('GlobalSend 授权已失效，请重新关联');
  }
  return code;
}

void _checkAssociationState(
  Map<String, dynamic> response, {
  required String expected,
}) {
  switch (response['state']) {
    case 'unavailable':
      throw StateError('请打开或更新本机 GlobalSend 后重试');
    case 'failed':
      throw StateError('GlobalSend 未能完成授权，请重试');
    default:
      if (response['state'] != expected) {
        throw const FormatException('GlobalSend 返回了无效授权结果');
      }
  }
}

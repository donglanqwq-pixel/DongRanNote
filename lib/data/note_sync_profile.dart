import 'dart:convert';

/// Public binding of this Note installation to one trusted SDK center. Session
/// tokens, enrollment secrets and private keys belong to the SDK/system store.
class NoteSyncProfile {
  NoteSyncProfile({
    required String origin,
    required this.prefix,
    required this.instanceId,
    required this.issuerPublicKeyPem,
    required this.installationId,
    this.keyPrepared = false,
  }) : origin = _origin(origin) {
    for (final value in [instanceId, installationId]) {
      if (value.trim().isEmpty ||
          utf8.encode(value).length > 128 ||
          value.contains(RegExp(r'[\x00-\x1f]'))) {
        throw const FormatException('同步安装标识无效');
      }
    }
    if (prefix.isNotEmpty &&
        (!prefix.startsWith('/') ||
            prefix.endsWith('/') ||
            prefix.contains(RegExp(r'[?#\x00-\x20]')) ||
            Uri.parse(prefix).hasAuthority ||
            prefix.split('/').any((part) => part == '..' || part == '.'))) {
      throw const FormatException('同步中心路径无效');
    }
    if (issuerPublicKeyPem.trim().isEmpty ||
        utf8.encode(issuerPublicKeyPem).length > 16384) {
      throw const FormatException('同步中心信任信息无效');
    }
  }

  final bool keyPrepared;

  static const applicationId = 'com.donglan.dongrannote';
  static const spaceId = 'library';
  final String origin, prefix, instanceId, issuerPublicKeyPem, installationId;

  static String _origin(String input) {
    final uri = Uri.parse(input);
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('同步中心需要HTTPS地址；部署路径单独填写');
    }
    return uri.replace(path: '').toString();
  }

  Map<String, dynamic> toJson() => {
    'format': 'dongrannote.local-sync-profile',
    'schema': 1,
    'applicationId': applicationId,
    'spaceId': spaceId,
    'origin': origin,
    'prefix': prefix,
    'instanceId': instanceId,
    'issuerPublicKeyPem': issuerPublicKeyPem,
    'installationId': installationId,
    'keyPrepared': keyPrepared,
  };

  factory NoteSyncProfile.fromJson(Map<String, dynamic> value) {
    if (value['format'] != 'dongrannote.local-sync-profile' ||
        value['schema'] != 1 ||
        value['applicationId'] != applicationId ||
        value['spaceId'] != spaceId ||
        value.length != 10 ||
        value['keyPrepared'] is! bool) {
      throw const FormatException('同步本机配置格式无效');
    }
    return NoteSyncProfile(
      origin: value['origin'] as String,
      prefix: value['prefix'] as String,
      instanceId: value['instanceId'] as String,
      issuerPublicKeyPem: value['issuerPublicKeyPem'] as String,
      installationId: value['installationId'] as String,
      keyPrepared: value['keyPrepared'] as bool,
    );
  }

  bool matches(NoteSyncProfile other) =>
      origin == other.origin &&
      prefix == other.prefix &&
      instanceId == other.instanceId &&
      issuerPublicKeyPem == other.issuerPublicKeyPem &&
      installationId == other.installationId;
}

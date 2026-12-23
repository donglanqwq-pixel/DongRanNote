import 'dart:convert';
import 'dart:typed_data';

/// The production center has not enabled Android automatic device linking.
/// This is independent of the SDK's compiled capability bit.
const noteSyncLocalEnrollmentEnabled = false;

/// Public release identities, or exact identities already approved at the center.
class NoteSyncLocalApp {
  const NoteSyncLocalApp({
    required this.applicationId,
    required this.apkSignerSha256,
    this.name,
  });
  factory NoteSyncLocalApp.fromJson(Map<String, dynamic> value) {
    final app = value['applicationId'];
    final pin = value['apkSignerSha256'];
    if (app is! String ||
        app.length > 128 ||
        !RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$')
            .hasMatch(app) ||
        pin is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin)) {
      throw const FormatException('同机应用发行身份无效');
    }
    return NoteSyncLocalApp(
      applicationId: app,
      apkSignerSha256: pin,
      name: value['name'] as String?,
    );
  }
  final String applicationId, apkSignerSha256;
  final String? name;
  String get key => '$applicationId/$apkSignerSha256';
  Map<String, String> toJson() => {
    'applicationId': applicationId,
    'apkSignerSha256': apkSignerSha256,
  };
}

class NoteSyncLocalScope {
  NoteSyncLocalScope({
    required this.revision,
    required Iterable<NoteSyncLocalApp> apps,
  }) : apps = List.unmodifiable(apps);
  factory NoteSyncLocalScope.decode(Uint8List bytes) {
    if (bytes.length > 16384) throw const FormatException('同机可信范围过长');
    final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final revision = value['revision'];
    final rows = value['apps'];
    if (value.length != 2 ||
        revision is! int ||
        revision < 0 ||
        revision > 9007199254740991 ||
        rows is! List ||
        rows.length > 32) {
      throw const FormatException('同机可信范围无效');
    }
    final apps = rows.map((row) {
      final entry = Map<String, dynamic>.from(row as Map);
      if (entry.length != 2) throw const FormatException('同机可信身份字段无效');
      return NoteSyncLocalApp.fromJson(entry);
    }).toList();
    if (apps.map((app) => app.key).toSet().length != apps.length) {
      throw const FormatException('同机可信范围包含重复身份');
    }
    return NoteSyncLocalScope(revision: revision, apps: apps);
  }
  final int revision;
  final List<NoteSyncLocalApp> apps;
  Uint8List approvedChange(Iterable<NoteSyncLocalApp> approved) =>
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'expectedRevision': revision,
            'apps': approved.map((app) => app.toJson()).toList(),
          }),
        ),
      );
}

import 'dart:convert';
import 'dart:io';

/// Installation-local annotations. Never changes the SDK route or targets file.
class NoteManagedPeers {
  NoteManagedPeers(this.file);
  final File file;
  final List<Map<String, dynamic>> rows = [];
  static const fields = [
    'deviceId',
    'applicationId',
    'installationId',
    'spaceId',
  ];
  static bool same(Map a, Map b) => fields.every((key) => a[key] == b[key]);
  bool removed(Map peer) =>
      rows.any((row) => same(row, peer) && row['removed'] == true);
  Future<void> load() async {
    if (!await file.exists()) return;
    rows.addAll(
      (jsonDecode(await file.readAsString()) as List).map(
        (row) => Map<String, dynamic>.from(row as Map),
      ),
    );
  }

  Future<void> update(
    Map<String, dynamic> peer, {
    bool? removed,
    String? alias,
  }) async {
    for (final key in fields) {
      if (peer[key] is! String || (peer[key] as String).isEmpty) {
        throw ArgumentError('设备身份不完整');
      }
    }
    final index = rows.indexWhere((row) => same(row, peer));
    final old = index < 0 ? <String, dynamic>{} : rows[index];
    final row = <String, dynamic>{
      for (final key in [...fields, 'name', 'platform'])
        key: peer[key] ?? old[key] ?? '',
      'removed': removed ?? old['removed'] ?? false,
      'alias': alias ?? old['alias'] ?? '',
    };
    final next = rows.map((row) => Map<String, dynamic>.of(row)).toList();
    if (index < 0) {
      next.add(row);
    } else {
      next[index] = row;
    }
    final staged = File('${file.path}.stage');
    try {
      await staged.writeAsString(jsonEncode(next), encoding: utf8, flush: true);
      await staged.rename(file.path);
      rows
        ..clear()
        ..addAll(next);
    } finally {
      if (await staged.exists()) await staged.delete();
    }
  }
}

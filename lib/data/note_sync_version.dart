import 'dart:convert';

Map<String, int> ownSyncVersion(Map input) {
  final result = <String, int>{};
  for (final entry in input.entries) {
    final count = entry.value;
    if (count is! int || count < 0 || count > 9007199254740991) {
      throw const FormatException('非法版本计数');
    }
    result[_versionKey(entry.key)] = count;
  }
  final keys = result.keys.toList()..sort();
  return Map.unmodifiable({for (final key in keys) key: result[key]!});
}

List<Map<String, int>> ownSyncParents(List<Map<String, int>> input) {
  final canonical = <String, Map<String, int>>{};
  for (final raw in input) {
    final vector = ownSyncVersion(raw);
    final key = jsonEncode(vector);
    if (canonical.containsKey(key)) {
      throw const FormatException('重复父版本向量');
    }
    canonical[key] = vector;
  }
  final keys = canonical.keys.toList()..sort();
  return List.unmodifiable([for (final key in keys) canonical[key]!]);
}

String _versionKey(Object? value) {
  if (value is! String || value.isEmpty) {
    throw const FormatException('同步标识符不能为空');
  }
  return value;
}

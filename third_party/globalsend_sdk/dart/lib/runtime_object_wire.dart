part of 'runtime_objects.dart';

const _maxPlan = 8 * 1024 * 1024;
final _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.::_-]{0,127}$');

class _Spec {
  _Spec(
    this.key,
    this.previous,
    this.version,
    this.dependencies,
    this.descriptor,
  );
  final String key;
  final String? previous, version;
  final Map<String, String> dependencies;
  final _Json? descriptor;
  List<dynamic> get json => [key, previous, version, dependencies, descriptor];
  factory _Spec.parse(List<dynamic> raw) {
    if (raw.length != 5) throw const FormatException('Invalid object fields');
    final s = _Spec(
      raw[0] as String,
      raw[1] as String?,
      raw[2] as String?,
      (raw[3] as Map).cast<String, String>(),
      raw[4] as _Json?,
    );
    if (s.key.isEmpty ||
        s.key.length > 4096 ||
        s.version == s.previous ||
        [
          s.version,
          s.previous,
          ...s.dependencies.values,
        ].whereType<String>().any((v) => !_version.hasMatch(v))) {
      throw const FormatException('Invalid object revision');
    }
    return s;
  }
}

class _Proposal {
  _Proposal(this.scope, this.serial, this.specs, [String? metadata])
    : _metadata =
          metadata ??
          _identity([
            for (final s in specs) [s.dependencies, s.descriptor],
          ]);
  final String _metadata;
  final String scope, serial;
  final List<_Spec> specs;
  late final index = {for (final s in specs) s.key: s};
  List<dynamic> get json => [serial, specs.map((s) => s.json).toList()];
  // The durable proof binds all metadata without retaining user descriptors.
  List<dynamic> get proof => [
    serial,
    _metadata,
    [
      for (final s in specs) [s.key, s.previous, s.version],
    ],
  ];
  late final String id = _identity([scope, proof]);
  factory _Proposal.recover(String scope, List raw) {
    final tx = _Proposal(scope, raw[0] as String, [
      for (final entry in raw[2] as List)
        _Spec.parse([...(entry as List), <String, String>{}, null]),
    ], raw[1] as String);
    if (tx.specs.isEmpty ||
        tx.index.length != tx.specs.length ||
        !_version.hasMatch(tx._metadata)) {
      throw const FormatException('Invalid object receipt query');
    }
    return tx;
  }
  factory _Proposal.parse(String scope, List raw, String id) {
    final p = _Proposal(scope, raw[0] as String, [
      for (final item in raw[1] as List) _Spec.parse(item as List),
    ]);
    if (p.specs.isEmpty || p.index.length != p.specs.length || p.id != id)
      throw const FormatException('Object transaction mismatch');
    return p;
  }
  Set<String> conflicts(
    RuntimeObjectInventory local,
    Map<String, String> base,
  ) {
    final result = <String>{};
    for (final s in specs) {
      final current = local.versions[s.key];
      if (current != s.version &&
          (current != s.previous ||
              base[s.key] != s.previous ||
              (s.previous == null && local.removed.contains(s.key))))
        result.add(s.key);
      for (final d in s.dependencies.entries) {
        if ((index.containsKey(d.key)
                ? index[d.key]!.version
                : local.versions[d.key]) !=
            d.value)
          result.add(s.key);
      }
    }
    return result;
  }
}

// Only the opening record crosses the platform's directory-send boundary.
// Subsequent control records and requested objects use the same TLS stream.
Uint8List _opening(String space, String from, String to) {
  final bytes = BytesBuilder(copy: false)..add(ascii.encode('GSO2'));
  for (final id in [space, from, to, _nonce()]) {
    if (!_idPattern.hasMatch(id)) throw ArgumentError('Invalid object scope');
    bytes.add((ByteData(4)..setUint32(0, id.length)).buffer.asUint8List());
    bytes.add(ascii.encode(id));
  }
  bytes.addByte(1);
  return bytes.takeBytes();
}

Uint8List _control(_Json message) {
  final data = utf8.encode(jsonEncode(message));
  if (data.length > _maxPlan) throw StateError('Object metadata exceeds 8 MiB');
  return data;
}

_Json _parse(Uint8List data) {
  if (data.isEmpty || data.length > _maxPlan) {
    throw const FormatException('Invalid control size');
  }
  return jsonDecode(utf8.decode(data)) as _Json;
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data/store_contract.dart';

/// Explicit experimental adapter, never installed by an application factory.
/// Writes a persistent incompatible catalog version atomically with the first
/// chunk transaction. A plain/old repository refuses that catalog on reopen.
/// No migration or GC: untouched raw pages and prior chunks remain available.
/// This adapter EXCLUSIVELY owns its backing instance. Do not operate directly
/// on that instance while the adapter is open; separate store instances use CAS.
class ChunkedKeyValueStore implements KeyValueStore, StoreRecoveryInfo {
  ChunkedKeyValueStore._(this.backing, this.chunkBytes);
  final SnapshotKeyValueStore backing;
  final int chunkBytes;
  @override
  String? get recoveryWarning => backing is StoreRecoveryInfo
      ? (backing as StoreRecoveryInfo).recoveryWarning
      : null;
  static const _prefix = '_dn_chunks_v1/';
  static const _format = 'dongran-chunk-store-v1';
  static const _catalogVersion = 1001;
  static const _maxBytes = 96 * 1024 * 1024;
  static const _maxManifest = 8 * 1024 * 1024;
  Future<void> _queue = Future<void>.value();
  bool _closed = false;
  bool _closing = false;

  static Future<ChunkedKeyValueStore> open(
    SnapshotKeyValueStore backing, {
    required bool enableExperimentalWrites,
    int chunkBytes = 65536,
  }) async {
    if (!enableExperimentalWrites) {
      throw ArgumentError('Explicit opt-in required');
    }
    if (chunkBytes < 32 || chunkBytes > 65536) {
      throw ArgumentError('chunkBytes');
    }
    final store = ChunkedKeyValueStore._(backing, chunkBytes);
    final catalog = await backing.read('catalog');
    if (catalog == null) {
      throw StateError('Initialize a raw repository before opt-in');
    }
    store._logicalCatalog(catalog);
    store._pageMarkers(catalog);
    if (store._map(catalog)['version'] == 1 &&
        (await backing.keys()).any((key) => key.startsWith(_prefix))) {
      throw const FormatException(
        'Existing keys collide with reserved chunk namespace',
      );
    }
    return store;
  }

  String _hash(List<int> bytes) => sha256.convert(bytes).toString();
  String _marker(String key) =>
      '${_prefix}page/${base64Url.encode(utf8.encode(key))}';
  void _logical(String key) {
    if (key.startsWith(_prefix)) throw ArgumentError('Reserved chunk key');
  }

  Map<String, dynamic> _map(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) throw const FormatException('Invalid record');
    return decoded.cast<String, dynamic>();
  }

  Uint8List _json(Object value) =>
      Uint8List.fromList(utf8.encode(jsonEncode(value)));
  Uint8List _logicalCatalog(Uint8List bytes) {
    final value = _map(bytes);
    if (value['version'] == 1 && !value.containsKey('chunkStoreFormat')) {
      return bytes;
    }
    if (value['version'] != _catalogVersion ||
        value['chunkStoreFormat'] != _format) {
      throw const FormatException('Unsupported chunk-store catalog');
    }
    if (value['logicalCatalog'] is! String || value['logicalHash'] is! String) {
      throw const FormatException('Invalid logical catalog');
    }
    final logical = base64.decode(value['logicalCatalog'] as String);
    if (_hash(logical) != value['logicalHash'] ||
        _map(logical)['version'] != 1) {
      throw const FormatException('Logical catalog digest or version');
    }
    return logical;
  }

  Map<String, String> _pageMarkers(Uint8List catalog) {
    final value = _map(catalog);
    if (value['version'] == 1) return {};
    final generation = value['generation'];
    if (generation is! int ||
        generation < 1 ||
        generation >= 9007199254740991) {
      throw const FormatException('Invalid chunk generation');
    }
    final entries = value['pageManifests'];
    if (entries is! Map ||
        entries.entries.any(
          (e) =>
              e.key is! String ||
              !(e.key as String).startsWith('page/') ||
              e.value is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.value as String),
        )) {
      throw const FormatException('Invalid page manifest registry');
    }
    return entries.cast<String, String>();
  }

  Uint8List _physicalCatalog(
    Uint8List bytes,
    Map<String, String> markers,
    int generation,
  ) {
    final logical = _logicalCatalog(bytes);
    return _json({
      'version': _catalogVersion,
      'chunkStoreFormat': _format,
      'logicalCatalog': base64.encode(logical),
      'logicalHash': _hash(logical),
      'pageManifests': markers,
      'generation': generation,
    });
  }

  void _ensureOpen() {
    if (_closed || _closing) throw StateError('Store is closing or closed');
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = _queue.then((_) => operation());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<Uint8List?> read(String key) => _serialized(() => _read(key));
  Future<Uint8List?> _read(String key) async {
    _ensureOpen();
    _logical(key);
    final bytes = await backing.read(key);
    if (key == 'catalog') return bytes == null ? null : _logicalCatalog(bytes);
    if (!key.startsWith('page/')) return bytes;
    final catalog = await backing.read('catalog');
    if (catalog == null) throw const FormatException('Missing format gate');
    final expectedManifest = _pageMarkers(catalog)[key];
    final marker = await backing.read(_marker(key));
    if (expectedManifest == null) {
      if (marker != null) throw const FormatException('Unexpected page marker');
      return bytes; // Never guess from raw payload magic.
    }
    if (bytes == null) {
      throw const FormatException('Registered page is missing');
    }
    if (marker == null ||
        marker.length > 1024 ||
        _hash(bytes) != expectedManifest) {
      throw const FormatException('Missing or corrupt page marker');
    }
    final tag = _map(marker);
    if (tag['version'] != 1 || tag['manifestHash'] != _hash(bytes)) {
      throw const FormatException('Page marker is corrupt');
    }
    if (bytes.length > _maxManifest) {
      throw const FormatException('Manifest limit');
    }
    final value = _map(bytes);
    if (value['format'] != _format ||
        value['length'] is! int ||
        value['length'] < 0 ||
        value['length'] > _maxBytes ||
        value['chunkBytes'] is! int ||
        value['chunkBytes'] < 32 ||
        value['chunkBytes'] > 65536 ||
        value['hash'] is! String ||
        value['chunks'] is! List) {
      throw const FormatException('Invalid manifest');
    }
    final length = value['length'] as int;
    final size = value['chunkBytes'] as int;
    final ids = value['chunks'] as List;
    if (ids.length != (length + size - 1) ~/ size) {
      throw const FormatException('Chunk count');
    }
    final output = BytesBuilder(copy: false);
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
        throw const FormatException('Chunk ID');
      }
      final block = await backing.read('${_prefix}block/$id');
      final expected = i == ids.length - 1 ? length - i * size : size;
      if (block == null || block.length != expected || _hash(block) != id) {
        throw const FormatException('Missing or corrupt chunk');
      }
      output.add(block);
    }
    final result = output.takeBytes();
    if (_hash(result) != value['hash']) {
      throw const FormatException('Page digest');
    }
    return result;
  }

  @override
  Future<List<String>> keys() => _serialized(() async {
    _ensureOpen();
    return (await backing.keys()).where((k) => !k.startsWith(_prefix)).toList();
  });

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    final snapshot = {
      for (final e in writes.entries) e.key: Uint8List.fromList(e.value),
    };
    final removed = Set<String>.of(deletes);
    final result = _queue.then((_) => _commit(snapshot, removed));
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _commit(
    Map<String, Uint8List> writes,
    Set<String> deletes,
  ) async {
    _ensureOpen();
    for (final key in [...writes.keys, ...deletes]) {
      _logical(key);
    }
    if (deletes.contains('catalog')) {
      throw ArgumentError('Cannot remove format gate');
    }
    final existing = await backing.read('catalog');
    if (existing == null) throw StateError('Missing catalog');
    final catalog = writes['catalog'] ?? existing;
    final markers = _pageMarkers(existing);
    final generation = (_map(existing)['generation'] as int? ?? 0) + 1;
    if (generation >= 9007199254740991) {
      throw StateError('Chunk generation exhausted');
    }
    final staged = <String, Uint8List>{};
    final removed = Set<String>.of(deletes);
    for (final key in deletes) {
      if (key.startsWith('page/')) {
        removed.add(_marker(key));
        markers.remove(key);
      }
    }
    for (final entry in writes.entries) {
      if (entry.key == 'catalog') continue;
      if (!entry.key.startsWith('page/')) {
        staged[entry.key] = entry.value;
        continue;
      }
      final data = entry.value;
      if (data.length > _maxBytes) throw const FormatException('Page limit');
      final ids = <String>[];
      for (var start = 0; start < data.length; start += chunkBytes) {
        final end = (start + chunkBytes).clamp(0, data.length);
        final block = Uint8List.fromList(data.sublist(start, end));
        final id = _hash(block);
        ids.add(id);
        staged['${_prefix}block/$id'] = block;
        await Future<void>.delayed(Duration.zero);
      }
      final manifest = _json({
        'format': _format,
        'length': data.length,
        'chunkBytes': chunkBytes,
        'hash': _hash(data),
        'chunks': ids,
      });
      if (manifest.length > _maxManifest) {
        throw const FormatException('Manifest limit');
      }
      staged[entry.key] = manifest;
      markers[entry.key] = _hash(manifest);
      staged[_marker(entry.key)] = _json({
        'version': 1,
        'manifestHash': _hash(manifest),
      });
    }
    staged['catalog'] = _physicalCatalog(catalog, markers, generation);
    await backing.commit(staged, deletes: removed);
  }

  @override
  Future<void> close() {
    final result = _queue.then((_) async {
      if (_closed) return;
      _closing = true;
      await backing.close();
      _closed = true;
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

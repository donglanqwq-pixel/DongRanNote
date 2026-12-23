import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import '../data/key_value_store.dart';

/// Repository integration fixture ONLY. The concrete memory-only constructor
/// intentionally cannot accept a filesystem/browser store. No app factory uses it.
/// Chunks and page head publish in one underlying atomic batch; catalog is raw.
class ChunkedMemoryStore implements KeyValueStore {
  ChunkedMemoryStore(this.backing, {this.chunkBytes = 65536}) {
    if (chunkBytes < 32 || chunkBytes > 65536) throw ArgumentError('chunkBytes');
  }
  final MemoryKeyValueStore backing;
  final int chunkBytes;
  static const _prefix = '_experimental_chunk/';
  static const _magic = 'DNRCHUNK2\n';
  static const _maxBytes = 96 * 1024 * 1024;
  static const _maxManifest = 8 * 1024 * 1024;
  String _hash(List<int> bytes) => sha256.convert(bytes).toString();
  bool _hasMagic(List<int> bytes) {
    final magic = ascii.encode(_magic);
    return bytes.length >= magic.length &&
        List.generate(magic.length, (i) => bytes[i] == magic[i]).every((v) => v);
  }
  void _logical(String key) {
    if (key.startsWith(_prefix)) throw ArgumentError('Reserved chunk key');
  }

  @override
  Future<Uint8List?> read(String key) async {
    _logical(key);
    final bytes = await backing.read(key);
    if (bytes == null || !key.startsWith('page/')) return bytes;
    final magic = ascii.encode(_magic);
    if (!_hasMagic(bytes)) {
      return bytes; // Existing raw JSON pages remain readable.
    }
    if (bytes.length > _maxManifest) throw const FormatException('Manifest limit');
    final value = jsonDecode(utf8.decode(bytes.sublist(magic.length)));
    if (value is! Map || value['version'] != 2 ||
        value['length'] is! int || value['length'] <= 0 ||
        value['length'] > _maxBytes || value['chunkBytes'] is! int ||
        value['chunkBytes'] < 32 || value['chunkBytes'] > 65536 ||
        value['hash'] is! String || value['chunks'] is! List) {
      throw const FormatException('Invalid chunk manifest');
    }
    final length = value['length'] as int;
    final blockSize = value['chunkBytes'] as int;
    final ids = value['chunks'] as List;
    if (ids.length != (length + blockSize - 1) ~/ blockSize) {
      throw const FormatException('Invalid chunk count');
    }
    final result = BytesBuilder(copy: false);
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (id is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) {
        throw const FormatException('Invalid chunk identifier');
      }
      final block = await backing.read('$_prefix$id');
      final expected = i == ids.length - 1 ? length - i * blockSize : blockSize;
      if (block == null || block.length != expected || _hash(block) != id) {
        throw const FormatException('Missing or corrupt chunk');
      }
      result.add(block);
    }
    final decoded = result.takeBytes();
    if (_hash(decoded) != value['hash']) throw const FormatException('Page hash');
    return decoded;
  }

  @override
  Future<List<String>> keys() async =>
      (await backing.keys()).where((key) => !key.startsWith(_prefix)).toList();

  @override
  Future<void> commit(Map<String, Uint8List> writes,
      {Set<String> deletes = const {}}) async {
    // Copy before yielding: caller mutation must not change a prepared commit.
    final snapshot = {for (final e in writes.entries) e.key: Uint8List.fromList(e.value)};
    final removed = Set<String>.of(deletes);
    for (final key in [...snapshot.keys, ...removed]) { _logical(key); }
    final staged = <String, Uint8List>{};
    for (final entry in snapshot.entries) {
      final data = entry.value;
      // A logical payload may itself start with the envelope signature. Always
      // wrap that payload, even if tiny, so read unwraps it exactly once.
      if (!entry.key.startsWith('page/') ||
          (data.length <= chunkBytes && !_hasMagic(data))) {
        staged[entry.key] = data;
        continue;
      }
      if (data.length > _maxBytes) throw const FormatException('Page limit');
      final ids = <String>[];
      for (var start = 0; start < data.length; start += chunkBytes) {
        final end = (start + chunkBytes).clamp(0, data.length);
        final block = Uint8List.fromList(data.sublist(start, end));
        final id = _hash(block);
        ids.add(id);
        staged['$_prefix$id'] = block;
        await Future<void>.delayed(Duration.zero);
      }
      final manifest = utf8.encode(_magic + jsonEncode({
        'version': 2, 'length': data.length, 'chunkBytes': chunkBytes,
        'hash': _hash(data), 'chunks': ids,
      }));
      if (manifest.length > _maxManifest) throw const FormatException('Manifest limit');
      staged[entry.key] = Uint8List.fromList(manifest);
    }
    await backing.commit(staged, deletes: removed);
    // No GC: old blocks remain available to snapshots/recovery experiments.
  }

  @override
  Future<void> close() => backing.close();
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:idb_shim/idb.dart';

import 'indexed_db_key_value_store.dart';
import 'store_contract.dart';

/// Opt-in NEW database format. Never wraps an existing populated raw library.
/// Production factory is deliberately unchanged. Historical roots/blobs are
/// retained without GC so older instances can read an immutable generation.
class OptInIndexedDbSnapshotStore implements SnapshotKeyValueStore {
  OptInIndexedDbSnapshotStore._(
    this._raw,
    this._index,
    this._revision,
    this._snapshotId,
    this.readOnly,
  );
  final IndexedDbKeyValueStore _raw;
  Map<String, String> _index;
  int _revision;
  String? _snapshotId;
  String? get snapshotId => _snapshotId;
  final bool readOnly;
  Future<void> _pending = Future.value();
  bool _closed = false;
  static const _blobPrefix = '__snapshot_v1/blob/';
  static const _rootPrefix = '__snapshot_v1/root/';
  static final _hashPattern = RegExp(r'^[a-f0-9]{64}$');
  static String _hash(Uint8List bytes) => sha256.convert(bytes).toString();

  static Future<OptInIndexedDbSnapshotStore> open(Database database) async {
    final raw = IndexedDbKeyValueStore(database);
    final root = await raw.read('catalog'); // pins expected catalog CAS
    if (root == null) {
      if ((await raw.keys()).isNotEmpty) {
        throw const FormatException('非空原始数据库不能隐式转换为快照库');
      }
      return OptInIndexedDbSnapshotStore._(raw, {}, 0, null, false);
    }
    final decoded = _decodeRoot(root);
    final id = _hash(root);
    final archived = await raw.read('$_rootPrefix$id');
    if (archived == null || _hash(archived) != id) {
      throw const FormatException('快照根缺失或损坏');
    }
    return OptInIndexedDbSnapshotStore._(
      raw,
      decoded.$1,
      decoded.$2,
      id,
      false,
    );
  }

  /// Explicit historical rescue, never writable and never repoints live catalog.
  static Future<OptInIndexedDbSnapshotStore> openReadOnlySnapshot(
    Database database,
    String id,
  ) async {
    if (!_hashPattern.hasMatch(id)) throw const FormatException('快照标识无效');
    final raw = IndexedDbKeyValueStore(database);
    final root = await raw.read('$_rootPrefix$id');
    if (root == null || _hash(root) != id) throw const FormatException('快照根损坏');
    final decoded = _decodeRoot(root);
    return OptInIndexedDbSnapshotStore._(raw, decoded.$1, decoded.$2, id, true);
  }

  static (Map<String, String>, int) _decodeRoot(Uint8List bytes) {
    if (bytes.length > 8 * 1024 * 1024) throw const FormatException('快照根过大');
    try {
      final root = jsonDecode(utf8.decode(bytes)) as Map;
      if (root['format'] != 'dongran-indexeddb-snapshot' ||
          root['version'] != 1002) {
        throw const FormatException('非快照数据库或未知版本，禁止自动迁移');
      }
      final payload = root['payload'] as String;
      if (_hash(Uint8List.fromList(utf8.encode(payload))) != root['sha256']) {
        throw const FormatException('快照根摘要错误');
      }
      final data = jsonDecode(payload) as Map;
      final revision = data['revision'] as int;
      if (revision < 1 || revision >= 9007199254740991) {
        throw const FormatException('快照版本无效');
      }
      final index = (data['index'] as Map).cast<String, String>();
      if (index.length > 100000 ||
          index.values.any((hash) => !_hashPattern.hasMatch(hash))) {
        throw const FormatException('快照索引无效');
      }
      return (Map<String, String>.unmodifiable(index), revision);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('快照根结构无效');
    }
  }

  static Uint8List _encodeRoot(Map<String, String> index, int revision) {
    final keys = index.keys.toList()..sort();
    final payload = jsonEncode({
      'revision': revision,
      'index': {for (final key in keys) key: index[key]},
    });
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'dongran-indexeddb-snapshot',
          'version': 1002,
          'payload': payload,
          'sha256': _hash(Uint8List.fromList(utf8.encode(payload))),
        }),
      ),
    );
  }

  void _checkOpen() {
    if (_closed) throw StateError('快照库已关闭');
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<Uint8List?> read(String key) {
    _checkOpen();
    return _enqueue(() async {
      final hash = _index[key];
      if (hash == null) return null;
      final bytes = await _raw.read('$_blobPrefix$hash');
      if (bytes == null || _hash(bytes) != hash) {
        throw const FormatException('快照数据缺失或损坏');
      }
      return bytes;
    });
  }

  @override
  Future<List<String>> keys() {
    _checkOpen();
    return _enqueue(() async => _index.keys.toList());
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    _checkOpen();
    if (readOnly) return Future.error(StateError('历史快照只读'));
    final copied = {
      for (final e in writes.entries) e.key: Uint8List.fromList(e.value),
    };
    final removed = Set<String>.of(deletes);
    final action = _enqueue(() async {
      final next = Map<String, String>.of(_index);
      for (final key in removed) {
        next.remove(key);
      }
      final physical = <String, Uint8List>{};
      for (final entry in copied.entries) {
        final hash = _hash(entry.value);
        next[entry.key] = hash;
        physical['$_blobPrefix$hash'] = entry.value;
      }
      final root = _encodeRoot(next, _revision + 1);
      _decodeRoot(root); // preflight before opening the transaction
      final id = _hash(root);
      physical['$_rootPrefix$id'] = root;
      physical['catalog'] = root;
      await _raw.commit(physical); // actual adapter transaction + catalog CAS
      _index = Map.unmodifiable(next);
      _revision++;
      _snapshotId = id;
    });
    return action;
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _pending;
    await _raw.close();
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;

import 'file_blob_packs.dart';

// Large libraries keep an immutable base. Small commits publish only a bounded,
// ordered log so delete/reinsert preserves exactly the same order after reopen.
const _baseThresholdKeys = 4096;
const _maxDeltaOperations = 512;
const _maxDeltaSteps = 64;
const _layout = 'base-delta';
final _hashPattern = RegExp(r'^[a-f0-9]{64}$');

class UnsupportedFileIndex extends FormatException {
  const UnsupportedFileIndex() : super('本地存储版本不受支持，请升级应用');
}

typedef FileIndexState = ({
  int version,
  Map<String, String> index,
  bool usedMirror,
  String token,
  IndexTail? tail,
});

typedef _Stamp = ({int size, int modified, int changed});
typedef _BaseFiles = ({_Stamp? primary, _Stamp? previous});

class IndexTail {
  IndexTail._(this.base, this.steps, this.operations, this._files);
  _BaseFiles _files;
  final String base;
  final List<List<Object>> steps;
  final int operations;
}

typedef FileIndexPublication = ({
  int version,
  Uint8List bytes,
  String token,
  IndexTail? tail,
});
typedef _ReadIndex = ({Uint8List bytes, String directory, bool previous});

File _baseFile(String root, String hash, {required bool previous}) =>
    File('$root/index-bases/$hash.${previous ? "previous" : "primary"}');

Future<_BaseFiles> _statBases(String root, String hash) async {
  Future<_Stamp?> stamp(bool previous) async {
    final st = await _baseFile(root, hash, previous: previous).stat();
    return st.type == FileSystemEntityType.file
        ? (
            size: st.size,
            modified: st.modified.microsecondsSinceEpoch,
            changed: st.changed.microsecondsSinceEpoch,
          )
        : null;
  }

  return (primary: await stamp(false), previous: await stamp(true));
}

Future<Uint8List?> _verifiedBase(File f, String digest) async {
  try {
    final data = await f.readAsBytes();
    return sha256.convert(data).toString() == digest ? data : null;
  } on PathNotFoundException {
    return null;
  }
}

typedef _BaseCheck = ({String root, String digest});
Future<({bool primary, bool previous, Uint8List? repair})> _checkBases(
  _BaseCheck c,
) async {
  final a = await _verifiedBase(
    _baseFile(c.root, c.digest, previous: false),
    c.digest,
  );
  final b = await _verifiedBase(
    _baseFile(c.root, c.digest, previous: true),
    c.digest,
  );
  if (a == null && b == null) throw const FormatException('两份索引基表都缺失或损坏，未保存更改');
  return (
    primary: a != null,
    previous: b != null,
    repair: a == null || b == null ? (a ?? b) : null,
  );
}

// Closed generations never modify a base. Notice replacement, truncation or
// deletion before relying on it for either the new root or its recovery copy.
// Normal small saves need only two stat calls; a change verifies both digests.
Future<void> verifyIndexDependencies(
  IndexTail tail,
  Directory dir,
  Future<void> Function(File, List<int>) writeAtomic,
) async {
  final current = await _statBases(dir.path, tail.base);
  if (current == tail._files &&
      current.primary != null &&
      current.previous != null) {
    return;
  }
  final check = await compute(_checkBases, (
    root: dir.path,
    digest: tail.base,
  ), debugLabel: 'notes.storage.verifyBase');
  if (!check.primary) {
    await writeAtomic(
      _baseFile(dir.path, tail.base, previous: false),
      check.repair!,
    );
  }
  if (!check.previous) {
    await writeAtomic(
      _baseFile(dir.path, tail.base, previous: true),
      check.repair!,
    );
  }
  tail._files = await _statBases(dir.path, tail.base);
}

Future<FileIndexState> readFileIndex(
  Uint8List bytes,
  String directory, {
  bool previous = false,
}) => compute(_decode, (
  bytes: bytes,
  directory: directory,
  previous: previous,
), debugLabel: 'notes.storage.openIndex');

Future<FileIndexState> _decode(_ReadIndex input) async {
  final wrapper = jsonDecode(utf8.decode(input.bytes)) as Map;
  final version = wrapper['version'];
  if (version is! int) throw const FormatException('本地索引版本无效');
  if (version != 1 && version != 2 && version != 3) {
    throw const UnsupportedFileIndex();
  }
  final payload = wrapper['payload'] as String;
  if (sha256.convert(utf8.encode(payload)).toString() != wrapper['sha256']) {
    throw const FormatException('本地索引摘要不匹配');
  }
  final body = jsonDecode(payload) as Map;
  final Map<String, String> index;
  IndexTail? tail;
  var usedMirror = false;
  if (wrapper['layout'] == null) {
    index = Map<String, String>.from(body);
  } else {
    if (version != 3 || wrapper['layout'] != _layout) {
      throw const UnsupportedFileIndex();
    }
    final base = body['base'], steps = body['steps'];
    if (base is! String ||
        !_hashPattern.hasMatch(base) ||
        steps is! List ||
        steps.length > _maxDeltaSteps) {
      throw const FormatException('本地增量索引无效');
    }
    final files = await _statBases(input.directory, base);
    var bytes = await _verifiedBase(
      _baseFile(input.directory, base, previous: input.previous),
      base,
    );
    if (bytes == null) {
      usedMirror = true;
      bytes = await _verifiedBase(
        _baseFile(input.directory, base, previous: !input.previous),
        base,
      );
      if (bytes == null) throw const FormatException('两份索引基表均缺失或损坏');
    }
    index = Map<String, String>.from(
      utf8.decoder.fuse(json.decoder).convert(bytes) as Map,
    );
    var operations = 0;
    final history = <List<Object>>[];
    for (final raw in steps) {
      if (raw is! List || raw.length != 2) {
        throw const FormatException('本地索引增量记录无效');
      }
      final removed = List<String>.from(raw[0] as List);
      final writes = Map<String, String>.from(raw[1] as Map);
      operations += removed.length + writes.length;
      if (operations > _maxDeltaOperations) {
        throw const FormatException('本地索引增量超限');
      }
      removed.forEach(index.remove);
      index.addAll(writes);
      history.add([removed, writes]);
    }
    tail = IndexTail._(
      base,
      history,
      operations,
      usedMirror ? (primary: null, previous: null) : files,
    );
  }
  for (final entry in index.entries) {
    validateFileRef(entry.key, entry.value, version);
  }
  return (
    version: version,
    index: index,
    usedMirror: usedMirror,
    token: sha256.convert(input.bytes).toString(),
    tail: tail,
  );
}

typedef _Payload = ({
  String payload,
  int version,
  String generation,
  String? layout,
});
({Uint8List bytes, String token}) _wrap(_Payload p) {
  final bytes = utf8.encode(
    jsonEncode({
      'version': p.version,
      if (p.layout != null) 'layout': p.layout,
      'payload': p.payload,
      'generation': p.generation,
      'sha256': sha256.convert(utf8.encode(p.payload)).toString(),
    }),
  );
  return (bytes: bytes, token: sha256.convert(bytes).toString());
}

({Uint8List bytes, String token}) _flat(
  ({Map<String, String> index, int version, String generation}) s,
) => _wrap((
  payload: jsonEncode(s.index),
  version: s.version,
  generation: s.generation,
  layout: null,
));

({Uint8List bytes, String hash}) _base(Map<String, String> next) {
  final bytes = utf8.encode(jsonEncode(next));
  return (bytes: bytes, hash: sha256.convert(bytes).toString());
}

Future<FileIndexPublication> prepareFileIndex({
  required Map<String, String> next,
  required int minimumVersion,
  required IndexTail? previousTail,
  required Iterable<String> writes,
  required Set<String> deletes,
  required String generation,
  required Directory directory,
  required Future<void> Function(File file, List<int> bytes) writeAtomic,
}) async {
  if (next.length < _baseThresholdKeys) {
    final spec = (index: next, version: minimumVersion, generation: generation);
    final encoded = next.length >= 1024
        ? await compute(_flat, spec, debugLabel: 'notes.storage.saveIndex')
        : _flat(spec);
    return (
      version: minimumVersion,
      bytes: encoded.bytes,
      token: encoded.token,
      tail: null,
    );
  }
  final count = writes.length + deletes.length;
  final IndexTail tail;
  if (previousTail == null ||
      previousTail.steps.length >= _maxDeltaSteps ||
      previousTail.operations + count > _maxDeltaOperations) {
    final base = await compute(
      _base,
      next,
      debugLabel: 'notes.storage.indexBase',
    );
    await Directory('${directory.path}/index-bases').create();
    // Independent physical copies preserve the previous generation even when
    // a current base file is damaged. Both must be durable before publication.
    for (final previous in [true, false]) {
      await writeAtomic(
        _baseFile(directory.path, base.hash, previous: previous),
        base.bytes,
      );
    }
    tail = IndexTail._(
      base.hash,
      [],
      0,
      await _statBases(directory.path, base.hash),
    );
  } else {
    final step = <Object>[
      deletes.toList(),
      {for (final k in writes) k: next[k]!},
    ];
    tail = IndexTail._(
      previousTail.base,
      [...previousTail.steps, step],
      previousTail.operations + count,
      previousTail._files,
    );
  }
  final encoded = _wrap((
    payload: jsonEncode({'base': tail.base, 'steps': tail.steps}),
    version: 3,
    generation: generation,
    layout: _layout,
  ));
  return (version: 3, bytes: encoded.bytes, token: encoded.token, tail: tail);
}

/// Open instances already own their decoded key map. Only the two recoverable
/// on-disk generations require bases. Caller holds the same exclusive lock as
/// publication and has validated both roots before deleting anything.
Future<int> compactIndexBases(Directory root, Set<String> retained) async {
  final directory = Directory('${root.path}/index-bases');
  if (!await directory.exists()) return 0;
  var removed = 0;
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! File) continue;
    final name = entry.uri.pathSegments.last;
    final dot = name.indexOf('.');
    if (dot != 64 || !_hashPattern.hasMatch(name.substring(0, dot))) continue;
    if (!retained.contains(name.substring(0, dot))) {
      await entry.delete();
      removed++;
    }
  }
  return removed;
}

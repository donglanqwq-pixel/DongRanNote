import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data/page_blocks.dart' show PageBlockCodec;
import '../data/digest_field.dart';

// Pack only create-heavy commits. A normal incremental edit keeps its cheap
// single-record write; originals and metadata never share a pack.
const minPackedRecords = 128;
const maxPackBytes = 256 * 1024;
const _maxMemberBytes = 16 * 1024;
const _maxOffsetDigits = 6;
const _maxLengthDigits = 5;
const _objectPrefix = '${PageBlockCodec.prefix}object/';
const _pointsPrefix = '${PageBlockCodec.prefix}points/';

bool _isMemberKey(String key) =>
    key.length == _objectPrefix.length + sha256HexWidth &&
    (key.startsWith(_objectPrefix) || key.startsWith(_pointsPrefix)) &&
    hasSha256HexAt(key, _objectPrefix.length);

bool packCandidate(String key, int size) =>
    size > 0 && size <= _maxMemberBytes && _isMemberKey(key);

String physicalBlob(String ref) =>
    ref.length == sha256HexWidth ? ref : ref.substring(0, sha256HexWidth);

typedef BlobRange = ({String blob, int offset, int length});

({int offset, int length}) _rangeFields(String ref) {
  const invalid = FormatException('本地资源区段无效');
  // digest:offset:length (1..6 and 1..5 decimal digits respectively).
  const offsetStart = sha256HexWidth + 1;
  if (ref.length < sha256HexWidth + 4 ||
      ref.length > sha256HexWidth + 2 + _maxOffsetDigits + _maxLengthDigits ||
      ref.codeUnitAt(sha256HexWidth) != 58 ||
      !hasSha256HexAt(ref, 0)) {
    throw invalid;
  }
  var i = offsetStart, offset = 0;
  while (i < ref.length && ref.codeUnitAt(i) != 58) {
    final digit = ref.codeUnitAt(i++) - 48;
    if (digit < 0 || digit > 9) throw invalid;
    offset = offset * 10 + digit;
  }
  final offsetDigits = i - offsetStart;
  final lengthDigits = ref.length - i - 1;
  if (offsetDigits < 1 ||
      offsetDigits > _maxOffsetDigits ||
      lengthDigits < 1 ||
      lengthDigits > _maxLengthDigits) {
    throw invalid;
  }
  var length = 0;
  for (i++; i < ref.length; i++) {
    final digit = ref.codeUnitAt(i) - 48;
    if (digit < 0 || digit > 9) throw invalid;
    length = length * 10 + digit;
  }
  if (length == 0 ||
      length > _maxMemberBytes ||
      offset + length > maxPackBytes) {
    throw const FormatException('本地资源区段越界');
  }
  return (offset: offset, length: length);
}

BlobRange parseRange(String ref) {
  final fields = _rangeFields(ref);
  return (
    blob: ref.substring(0, sha256HexWidth),
    offset: fields.offset,
    length: fields.length,
  );
}

void validateFileRef(String key, String ref, int version) {
  if (ref.length == sha256HexWidth && hasSha256HexAt(ref, 0)) return;
  if (version < 2 || !_isMemberKey(key)) {
    throw const FormatException('本地资源索引无效');
  }
  _rangeFields(ref);
}

class BlobPackPlan {
  final refs = <String, String>{};
  final files = <String, Uint8List>{};
}

// Run the bulk copy and hashes off the UI isolate. A generic KV caller can
// write arbitrary bytes: only use the key as the checksum after proving it.
BlobPackPlan buildBlobPacks(Map<String, Uint8List> candidates) {
  final result = BlobPackPlan();
  var bytes = BytesBuilder(copy: false);
  final offsets = <String, (int, int)>{};
  void flush() {
    if (offsets.isEmpty) return;
    final data = bytes.takeBytes();
    final hash = sha256.convert(data).toString();
    result.files[hash] = data;
    for (final e in offsets.entries) {
      result.refs[e.key] = '$hash:${e.value.$1}:${e.value.$2}';
    }
    offsets.clear();
  }

  for (final entry in candidates.entries) {
    final data = entry.value;
    if (!entry.key.endsWith(sha256.convert(data).toString())) continue;
    if (bytes.length + data.length > maxPackBytes) flush();
    offsets[entry.key] = (bytes.length, data.length);
    bytes.add(data);
  }
  flush();
  return result;
}

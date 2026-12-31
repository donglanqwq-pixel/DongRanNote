import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/models.dart';
import 'library_models.dart';
import 'digest_field.dart';
import 'store_contract.dart' show PageScopedBatchReader;
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

const _maxBytes = 96 * 1024 * 1024;
const _maxObjects = 20000;
const _maxPoints = 2000000;
const _chunkPoints = 512;
const _minChunkPoints = 64;
const _pointBytes = 48;
const _workSliceMicroseconds = 4000;
const _writeSliceMicroseconds = 2000;
const _coldWriteSliceMicroseconds = 6000;
const _coldPointRefCacheEntries = 1024;
// Sensor columns are frequently shared by many strokes. Keep only validated
// bytes for this decode, with a fixed ceiling rather than retaining whole pages.
const _pointReadCacheBytes = 4 * 1024 * 1024;
const _pointReadCacheEntries = 4096;
const _objectReadWindow = 32;
const _pointReadBatchKeys = 128;

typedef _DecodingObject = ({
  NoteObject base,
  String ref,
  int count,
  int bytes,
  List<List<String>> groups,
  List<InkPoint> points,
});

class PageBlockState {
  // Only the codec creates this map and transfers it after the last mutation.
  PageBlockState._(this._pageId, this._objects);
  final String _pageId;
  final Map<String, _ObjectState> _objects;

  Iterable<PageBlockPointSource> get pointSources sync* {
    for (final state in _objects.values) {
      if (state.object.points.isNotEmpty) {
        yield PageBlockPointSource._(state.object.points, state.points);
      }
    }
  }
}

/// Validated immutable sample references. The store may reuse them only within
/// the catalog generation in which they were read, and for this exact point list.
/// Object/page IDs and metadata are encoded afresh when making an independent copy.
class PageBlockPointSource {
  const PageBlockPointSource._(this.points, this._references);
  final List<InkPoint> points;
  final List<List<String>> _references;
}

class _ObjectState {
  _ObjectState(
    this.object,
    this.ref,
    List<List<String>> points,
    this.recordBytes,
  ) : points = List.unmodifiable(
        points.map((group) => List<String>.unmodifiable(group)),
      );
  final NoteObject object;
  final String ref;
  final List<List<String>> points;
  final int recordBytes;
}

/// Reuse a digest only after checking every encoded byte. Keys sampled at
/// three positions are a lookup hint; they never identify stored content.
/// Limit the cache to one page and keep the consecutive-column fast path.
class _PointColumnDigests {
  _PointColumnDigests({required bool cold}) : _columns = cold ? {} : null;

  static const _maxEntries = 1024;
  final Map<(int, int, int, int), (Uint8List, String)>? _columns;
  final _previous = List<(Uint8List, String)?>.filled(6, null);

  String key(int column, Uint8List bytes, ByteData data) {
    final previous = _previous[column];
    if (previous != null && _equals(previous.$1, bytes)) return previous.$2;
    final columns = _columns;
    final sample = columns == null
        ? null
        : (
            bytes.length,
            data.getUint32(4, Endian.little),
            data.getUint32(((bytes.length ~/ 16) * 8) + 4, Endian.little),
            data.getUint32(bytes.length - 4, Endian.little),
          );
    final match = columns?[sample];
    if (match != null && _equals(match.$1, bytes)) {
      _previous[column] = match;
      return match.$2;
    }
    final key = '${PageBlockCodec.prefix}points/${sha256.convert(bytes)}';
    final entry = (bytes, key);
    if (columns != null) {
      if (match == null && columns.length >= _maxEntries) {
        columns.remove(columns.keys.first);
      }
      columns[sample!] = entry;
    }
    _previous[column] = entry;
    return key;
  }

  static bool _equals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class PageBlockEncoding {
  PageBlockEncoding._(
    this.manifest,
    Map<String, Uint8List> records,
    this.state,
    this.encodedObjects,
    this.encodedPointChunks,
  ) : records = Map.unmodifiable(records);
  final Uint8List manifest;
  final Map<String, Uint8List> records;
  final PageBlockState state;
  final int encodedObjects, encodedPointChunks;
}

class PageBlockDecoding {
  const PageBlockDecoding._(this.page, this.state);
  final NotePage page;
  final PageBlockState state;
}

/// Immutable, content-addressed page records. Callers adopt [PageBlockState]
/// only after the manifest and all new records have committed together.
class PageBlockCodec {
  const PageBlockCodec();
  static const String prefix = '__dn_page_blocks_v1/';
  static const _magic = [68, 78, 80, 66];

  static bool isManifest(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == _magic[0] &&
      bytes[1] == _magic[1] &&
      bytes[2] == _magic[2] &&
      bytes[3] == _magic[3];

  bool automaticBlank(Uint8List manifest) {
    if (!isManifest(manifest) || manifest.length < 5 || manifest[4] != 1) {
      throw const FormatException('页面分块版本不受支持');
    }
    final root = decodeJsonMap(Uint8List.sublistView(manifest, 5));
    _keys(
      root,
      root.containsKey('paper')
          ? const {'page', 'paper', 'objects'}
          : const {'page', 'objects'},
    );
    return _page(_map(root['page'])).automaticBlank;
  }

  PageBlockEncoding encode(NotePage page, {PageBlockState? previous}) =>
      _formatGuard(() => _encodeSteps(page, previous: previous).last!);

  /// Encodes the same immutable records as [encode], yielding to the event
  /// queue at object and point-chunk boundaries. Incremental writes keep a
  /// short budget so they can run beside input; cold pages can batch more
  /// work per turn without monopolizing a frame.
  /// The returned state remains provisional until its whole batch commits.
  Future<PageBlockEncoding> encodeCooperatively(
    NotePage page, {
    PageBlockState? previous,
    Map<List<InkPoint>, PageBlockPointSource>? reusedPoints,
  }) async {
    final steps = _encodeSteps(
      page,
      previous: previous,
      reusedPoints: reusedPoints,
    ).iterator;
    final watch = Stopwatch()..start();
    final budget = previous == null
        ? _coldWriteSliceMicroseconds
        : _writeSliceMicroseconds;
    while (_formatGuard(steps.moveNext)) {
      final result = steps.current;
      if (result != null) return result;
      if (watch.elapsedMicroseconds >= budget) {
        await yieldPageWork();
        watch.reset();
      }
    }
    throw StateError('Page encoding did not produce a result');
  }

  // A null step is a checkpoint, not a partial result. Both entry points
  // consume this one algorithm, including validation and content addressing.
  Iterable<PageBlockEncoding?> _encodeSteps(
    NotePage page, {
    PageBlockState? previous,
    Map<List<InkPoint>, PageBlockPointSource>? reusedPoints,
  }) sync* {
    if (page.storedObjects.length > _maxObjects) _fail('对象数量超限');
    final pageJson = page.toJsonFields();
    _page(pageJson);
    final records = <String, Uint8List>{};
    final states = <String, _ObjectState>{};
    final columnDigests = _PointColumnDigests(cold: previous == null);
    // A copied stroke can share its immutable local samples while its
    // metadata is different. Reuse refs only from this cold encode, where
    // all of the referenced bytes are already in records.
    final coldPointRefs = previous == null
        ? Map<List<InkPoint>, List<List<String>>>.identity()
        : null;
    var totalPoints = 0, encodedObjects = 0, encodedChunks = 0;
    // A validated object reference is fixed-width ASCII. Fill the canonical
    // JSON array alongside the cooperative object walk rather than serializing
    // and copying a whole dense index after the last yield.
    final topology = pageJson.remove('paper');
    final header = encodeJson({
      'page': pageJson,
      'paper': ?topology,
      'objects': const [],
    });
    final refWidth = '${prefix}object/'.length + 64;
    final count = page.storedObjects.length;
    final manifest =
        Uint8List(
            5 + header.length + count * (refWidth + 3) - (count == 0 ? 0 : 1),
          )
          ..setRange(0, 5, [..._magic, 1])
          ..setRange(5, 5 + header.length - 2, header);
    var cursor = 5 + header.length - 2;
    void addRef(String ref) {
      if (cursor > 5 + header.length - 2) manifest[cursor++] = 0x2c;
      manifest[cursor++] = 0x22;
      for (var i = 0; i < ref.length; i++) {
        manifest[cursor++] = ref.codeUnitAt(i);
      }
      manifest[cursor++] = 0x22;
    }

    var recordBytes = 0;
    var aggregateBytes = 5 + encodeJson(pageJson).length;
    String record(String kind, Uint8List bytes) {
      _size(bytes);
      final key = '$prefix$kind/${sha256.convert(bytes)}';
      records[key] = bytes;
      return key;
    }

    for (final object in page.storedObjects) {
      _id(object.id);
      if (states.containsKey(object.id)) _fail('重复对象 ID');
      totalPoints += object.points.length;
      if (totalPoints > _maxPoints) _fail('采样数量超限');
      final old = previous?._pageId == page.id
          ? previous?._objects[object.id]
          : null;
      if (old != null && identical(old.object, object)) {
        aggregateBytes += old.recordBytes + object.points.length * _pointBytes;
        _aggregate(aggregateBytes);
        states[object.id] = old;
        recordBytes += old.recordBytes;
        addRef(old.ref);
        yield null;
        continue;
      }
      final metadata = object.toJsonFields();
      _object(metadata);
      aggregateBytes += object.points.length * _pointBytes;
      _aggregate(aggregateBytes);
      final cachedRefs = coldPointRefs?[object.points];
      final source = reusedPoints?[object.points];
      final sourceRefs =
          source != null && identical(source.points, object.points)
          ? source._references
          : null;
      final pointRefs = cachedRefs ?? sourceRefs ?? <List<String>>[];
      if (cachedRefs == null &&
          sourceRefs == null &&
          old != null &&
          identical(old.object.points, object.points)) {
        pointRefs.addAll(old.points);
      } else if (cachedRefs == null && sourceRefs == null) {
        final knownPoints =
            old?.points.expand((group) => group).toSet() ?? const <String>{};
        var capacity = object.points.length.clamp(0, _chunkPoints);
        var columns = List.generate(6, (_) => Uint8List(capacity * 8));
        var data = columns.map(ByteData.sublistView).toList();
        var count = 0;
        for (var i = 0; i < object.points.length; i++) {
          final values = object.points[i].toJson();
          _point(values);
          for (var j = 0; j < 6; j++) {
            data[j].setFloat64(count * 8, values[j], Endian.little);
          }
          count++;
          if (count == _chunkPoints ||
              i == object.points.length - 1 ||
              (count >= _minChunkPoints &&
                  _fingerprint(data, (count - 1) * 8) & 255 == 0)) {
            final group = <String>[];
            var changed = false;
            for (var j = 0; j < columns.length; j++) {
              final bytes = Uint8List.sublistView(columns[j], 0, count * 8);
              final key = columnDigests.key(j, bytes, data[j]);
              group.add(key);
              if (!knownPoints.contains(key)) {
                changed = true;
                records[key] = bytes;
              }
            }
            pointRefs.add(group);
            if (changed) encodedChunks++;
            final remaining = object.points.length - i - 1;
            if (remaining > 0) {
              capacity = remaining.clamp(0, _chunkPoints);
              columns = List.generate(6, (_) => Uint8List(capacity * 8));
              data = columns.map(ByteData.sublistView).toList();
            }
            count = 0;
            yield null;
          }
        }
      }
      final objectBytes = encodeJson({
        'object': metadata,
        'points': pointRefs,
        'pointCount': object.points.length,
      });
      aggregateBytes += objectBytes.length;
      _aggregate(aggregateBytes);
      final ref = record('object', objectBytes);
      recordBytes += objectBytes.length;
      addRef(ref);
      encodedObjects++;
      final state = _ObjectState(object, ref, pointRefs, objectBytes.length);
      states[object.id] = state;
      if (cachedRefs == null &&
          pointRefs.isNotEmpty &&
          coldPointRefs != null &&
          coldPointRefs.length < _coldPointRefCacheEntries) {
        coldPointRefs[object.points] = state.points;
      }
      yield null;
    }
    manifest[cursor++] = 0x5d; // ]
    manifest[cursor++] = 0x7d; // }
    assert(cursor == manifest.length);
    _aggregate(manifest.length + totalPoints * _pointBytes + recordBytes);
    yield PageBlockEncoding._(
      manifest,
      records,
      PageBlockState._(page.id, states),
      encodedObjects,
      encodedChunks,
    );
  }

  Future<PageBlockDecoding> decode(
    Uint8List manifest,
    Future<Uint8List?> Function(String key) read, {
    Future<Map<String, Uint8List?>> Function(Iterable<String> keys)? readMany,
    PageScopedBatchReader? verifiedSource,
    bool Function()? shouldContinue,
    bool foregroundRead = false,
  }) async {
    void check() {
      if (shouldContinue != null && !shouldContinue()) {
        throw const PageBlockReadCancelled();
      }
    }

    // Bound the burst of IndexedDB callbacks queued before the next pen event.
    // Foreground opens retain their original throughput-oriented batch size.
    // A visible, read-only preview needs cancellation, but does not run beside
    // live ink input. Cancellation alone must not force background throughput.
    final background = shouldContinue != null && !foregroundRead;
    final sliceUs = background ? 1000 : _workSliceMicroseconds;
    final objectWindow = background ? 12 : _objectReadWindow;
    final pointBatchKeys = background ? 24 : _pointReadBatchKeys;
    final sourceBatch = verifiedSource?.newVerifiedPageReader() ?? readMany;
    final Future<Map<String, Uint8List?>> Function(Iterable<String>)?
    batchRead = sourceBatch == null
        ? null
        : (keys) async {
            check();
            final values = await sourceBatch(keys);
            check();
            return values;
          };
    check();
    final watch = Stopwatch()..start();
    try {
      _size(manifest);
      if (!isManifest(manifest) || manifest.length < 5) _fail('页面索引不完整');
      if (manifest[4] != 1) _fail('页面分块版本不受支持');
      final root = decodeJsonMap(Uint8List.sublistView(manifest, 5));
      _keys(
        root,
        root.containsKey('paper')
            ? const {'page', 'paper', 'objects'}
            : const {'page', 'objects'},
      );
      final pageJson = {
        ..._map(root['page']),
        if (root.containsKey('paper')) 'paper': root['paper'],
      };
      final base = _page(pageJson);
      final refs = _list(root['objects'], _maxObjects);
      // Validate every reference before any reads or point allocations.
      for (final ref in refs) {
        _ref(ref, '${PageBlockCodec.prefix}object/');
      }
      final states = <String, _ObjectState>{};
      final objects = <NoteObject>[];
      var totalPoints = 0;
      var aggregateBytes = manifest.length;
      final pointCache = <String, Uint8List>{};
      var cachedBytes = 0;
      Uint8List validate(
        String key,
        Uint8List? bytes, {
        bool points = false,
        bool verified = false,
      }) {
        if (bytes == null) _fail('页面分块缺失：$key');
        _size(bytes);
        if (points &&
            (bytes.length % 8 != 0 || bytes.length > _chunkPoints * 8)) {
          _fail('采样块长度无效');
        }
        if (!verified && !key.endsWith(sha256.convert(bytes).toString())) {
          _fail('页面分块摘要校验失败');
        }
        if (points) {
          // A reader may reuse its buffer. The cached bytes must remain stable
          // while later columns are read and while ByteData views refer to them.
          final owned = verified ? bytes : Uint8List.fromList(bytes);
          while (cachedBytes + owned.length > _pointReadCacheBytes ||
              pointCache.length >= _pointReadCacheEntries) {
            cachedBytes -= pointCache.remove(pointCache.keys.first)!.length;
          }
          pointCache[key] = owned;
          cachedBytes += owned.length;
          return owned;
        }
        return bytes;
      }

      Future<Uint8List> load(String key, {bool points = false}) async {
        if (points) {
          final cached = pointCache.remove(key);
          if (cached != null) {
            pointCache[key] = cached;
            return cached;
          }
        }
        check();
        final bytes = await read(key);
        check();
        return validate(key, bytes, points: points);
      }

      final ids = <String>{};
      // InkPoint copies the six values. Reuse this decode-local scratch space
      // instead of allocating a list and a closure for every pen sample.
      final values = Float64List(6);
      final windowSize = batchRead == null ? 1 : objectWindow;
      for (var start = 0; start < refs.length; start += windowSize) {
        final keys = refs.skip(start).take(windowSize).cast<String>().toList();
        final objectRecords = batchRead == null ? null : await batchRead(keys);
        final window = <_DecodingObject>[];
        // Validate the whole object window before requesting any sample bytes.
        for (final ref in keys) {
          final objectBytes = objectRecords == null
              ? await load(ref)
              : validate(
                  ref,
                  objectRecords[ref],
                  verified: verifiedSource != null,
                );
          final record = decodeJsonMap(objectBytes);
          _keys(record, const {'object', 'points', 'pointCount'});
          final metadata = _map(record['object']);
          final baseObject = _object(metadata);
          if (!ids.add(baseObject.id)) _fail('重复对象 ID');
          final count = record['pointCount'];
          if (count is! int || count < 0 || count > _maxPoints - totalPoints) {
            _fail('采样数量超限或无效');
          }
          totalPoints += count;
          aggregateBytes += objectBytes.length + count * _pointBytes;
          _aggregate(aggregateBytes);
          final chunkCount = (count + _chunkPoints - 1) ~/ _chunkPoints;
          final pointRefs = _list(record['points'], count);
          if (pointRefs.length < chunkCount) _fail('采样块计数无效');
          final groups = <List<String>>[];
          for (final group in pointRefs) {
            final columns = _list(group, 6);
            if (columns.length != 6) _fail('采样块必须包含六列');
            for (final key in columns) {
              _ref(key, '${PageBlockCodec.prefix}points/');
            }
            groups.add(columns.cast<String>());
          }
          window.add((
            base: baseObject,
            ref: ref,
            count: count,
            bytes: objectBytes.length,
            groups: groups,
            points: <InkPoint>[],
          ));
          if (watch.elapsedMicroseconds >= sliceUs) {
            await yieldPageWork();
            check();
            watch.reset();
          }
        }
        // Group iteration is lazy: even a single enormous stroke retains only
        // this batch's columns, never a page-sized prefetch map.
        // Native packs can return all the short strokes in this window
        // together, within the previous four-full-chunk byte budget.
        final groupsPerBatch =
            background &&
                verifiedSource != null &&
                window.every((record) => record.count <= _chunkPoints ~/ 4)
            ? window.length
            : pointBatchKeys ~/ 6;
        final groupIterator = window
            .expand((record) => record.groups.map((group) => (record, group)))
            .iterator;
        var more = groupIterator.moveNext();
        while (more) {
          final batch = <(_DecodingObject, List<String>)>[];
          final missing = <String>{};
          do {
            final item = groupIterator.current;
            batch.add(item);
            for (final key in item.$2) {
              if (!pointCache.containsKey(key)) missing.add(key);
            }
            more = groupIterator.moveNext();
          } while (more && batchRead != null && batch.length < groupsPerBatch);
          // Keep references to all batch columns: cache insertion may evict an
          // older cached column also needed by this batch.
          final ready = <String, Uint8List>{
            for (final item in batch)
              for (final key in item.$2)
                if (pointCache.containsKey(key)) key: pointCache[key]!,
          };
          if (batchRead != null && missing.isNotEmpty) {
            final fetched = await batchRead(missing);
            for (final key in missing) {
              ready[key] = validate(
                key,
                fetched[key],
                points: true,
                verified: verifiedSource != null,
              );
              if (watch.elapsedMicroseconds >= sliceUs) {
                await yieldPageWork();
                check();
                watch.reset();
              }
            }
          }
          for (final (record, group) in batch) {
            final points = record.points;
            final columns = <ByteData>[];
            var n = 0;
            for (final key in group) {
              final bytes = ready[key] ?? await load(key, points: true);
              // Preserve LRU recency for hits, including prefetched columns.
              final cached = pointCache.remove(key);
              if (cached != null) pointCache[key] = cached;
              if (columns.isEmpty) {
                n = bytes.length ~/ 8;
              } else if (bytes.length != n * 8) {
                _fail('采样列长度不一致');
              }
              columns.add(ByteData.sublistView(bytes));
            }
            if (n > record.count - points.length) _fail('采样总数无效');
            for (var p = 0; p < n; p++) {
              for (var j = 0; j < 6; j++) {
                values[j] = columns[j].getFloat64(p * 8, Endian.little);
              }
              points.add(_point(values));
            }
            if (watch.elapsedMicroseconds >= sliceUs) {
              await yieldPageWork();
              check();
              watch.reset();
            }
          }
        }
        for (final record in window) {
          if (record.points.length != record.count) _fail('采样总数无效');
          final object = record.base.copyWith(
            points: record.points,
            inkCompacted: record.base.inkCompacted,
          );
          objects.add(object);
          states[object.id] = _ObjectState(
            object,
            record.ref,
            record.groups,
            record.bytes,
          );
          if (watch.elapsedMicroseconds >= sliceUs) {
            await yieldPageWork();
            check();
            watch.reset();
          }
        }
      }
      check();
      return PageBlockDecoding._(
        NotePage.fromStorageFields(pageJson, objects),
        PageBlockState._(base.id, states),
      );
    } on FormatException {
      rethrow;
    } on TypeError {
      throw const FormatException('页面分块数据类型无效');
    } on RangeError {
      throw const FormatException('页面分块长度无效');
    }
  }
}

Never _fail(String message) => throw FormatException(message);

// Each sample is its own stable anchor. Multiplication by 31 stays exact on
// Web before masking to 32 bits; SHA-256 remains the content identity.
int _fingerprint(List<ByteData> columns, int offset) {
  var hash = 0;
  for (var i = 4; i < 12; i++) {
    hash =
        ((hash * 31) ^
            columns[i ~/ 2].getUint32(offset + (i % 2) * 4, Endian.little)) &
        0xffffffff;
  }
  return (hash ^ (hash >>> 16)) & 0xffffffff;
}

void _aggregate(int bytes) {
  if (bytes > _maxBytes) _fail('页面元数据与采样总大小超过96 MiB');
}

T _formatGuard<T>(T Function() action) {
  try {
    return action();
  } on TypeError {
    throw const FormatException('页面分块数据类型无效');
  } on RangeError {
    throw const FormatException('页面分块长度无效');
  }
}

void _size(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > _maxBytes) _fail('页面分块大小超限或为空');
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map<String, dynamic>) _fail('页面分块需要 JSON 对象');
  return value;
}

List<dynamic> _list(Object? value, int max) {
  if (value is! List || value.length > max) _fail('页面分块列表无效或超限');
  return value;
}

void _keys(Map<String, dynamic> value, Set<String> keys) {
  if (value.length != keys.length || !keys.every(value.containsKey)) {
    _fail('页面分块字段无效');
  }
}

void _ref(Object? value, String prefix) {
  if (value is! String ||
      value.length != prefix.length + sha256HexWidth ||
      !value.startsWith(prefix) ||
      !hasSha256HexAt(value, prefix.length)) {
    _fail('页面分块引用无效');
  }
}

void _id(Object? value) {
  if (value is! String || value.isEmpty || value.length > 256) {
    _fail('页面或对象 ID 无效');
  }
}

void _range(Map<String, dynamic> j, String key, double min, double max) {
  final v = j[key];
  if (v is! num || !v.isFinite || v < min || v > max) _fail('$key 超出安全范围');
}

void _color(Map<String, dynamic> j, String key, {bool optional = false}) {
  final v = j[key];
  if (optional && v == null) return;
  if (v is! int || v < 0 || v > 0xffffffff) _fail('$key 颜色无效');
}

NotePage _page(Map<String, dynamic> j) {
  if (j.containsKey('objects')) _fail('页面元数据含内嵌对象');
  _id(j['id']);
  final background = _map(j['background']);
  _color(background, 'color');
  return NotePage.fromStorageFields(j, const [], metadataOnly: true);
}

NoteObject _object(Map<String, dynamic> j) {
  if (j.containsKey('points')) _fail('对象元数据含内嵌采样');
  _id(j['id']);
  _range(j, 'opacity', 0, 1);
  _range(j, 'strokeWidth', .1, 150);
  _range(j, 'smoothing', 0, 1);
  _range(j, 'fontSize', 1, 1000);
  _color(j, 'color');
  _color(j, 'fillColor', optional: true);
  return NoteObject.fromJson({...j, 'points': const []});
}

InkPoint _point(List<double> p) {
  if (p[3] < 0 || p[3] > 1) _fail('采样压力超出范围');
  return InkPoint.fromJson(p);
}

class PageBlockReadCancelled implements Exception {
  const PageBlockReadCancelled();
}

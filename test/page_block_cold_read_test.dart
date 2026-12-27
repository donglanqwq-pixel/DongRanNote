import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

class _BatchMemory extends MemoryKeyValueStore implements BatchKeyValueReader {
  final groups = <List<String>>[];
  final single = <String>[];
  bool readOnly = false;

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    final group = keys.toList();
    groups.add(group);
    // Deliberately reverse map iteration order; only keyed lookup is valid.
    return {
      for (final key in group.reversed)
        key: records[key] == null ? null : Uint8List.fromList(records[key]!),
    };
  }

  @override
  Future<Uint8List?> read(String key) {
    single.add(key);
    return super.read(key);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    if (readOnly) throw StateError('read-only');
    return super.commit(writes, deletes: deletes);
  }
}

// Only serve the codec's original, unmodified records on the verified path.
class _EncodedPage extends _BatchMemory implements PageScopedBatchReader {
  _EncodedPage(Map<String, Uint8List> source) {
    records.addAll(source);
    readOnly = true;
  }

  @override
  Future<Map<String, Uint8List?>> Function(Iterable<String>)
  newVerifiedPageReader() => readMany;
}

NoteObject _stroke(String id, {int count = 32, int seed = 0}) => NoteObject(
  id: id,
  type: ObjectType.ink,
  points: List.generate(
    count,
    (i) => InkPoint(
      seed * 10.0 + i * .25,
      seed * 20.0 + i * .5,
      time: seed + i * 3.0,
      pressure: .75,
      tilt: .1,
      orientation: .2,
    ),
  ),
);

Uint8List _manifest(Map<String, dynamic> root) {
  final json = encodeJson(root);
  return Uint8List(json.length + 5)
    ..setAll(0, [68, 78, 80, 66, 1])
    ..setAll(5, json);
}

void main() {
  const codec = PageBlockCodec();

  test('cold batches preserve order, share validated columns across windows and avoid scalar reads', () async {
    final page = NotePage(
      id: 'p',
      objects: [for (var i = 0; i < 75; i++) _stroke('o$i', seed: i)],
    );
    final encoded = codec.encode(page);
    final raw = _BatchMemory()..records.addAll(encoded.records);
    final decoded = await codec.decode(
      encoded.manifest,
      raw.read,
      readMany: raw.readMany,
    );
    expect(decoded.page.toJson(), page.toJson());
    expect(raw.single, isEmpty);
    final objectBatches = raw.groups
        .where((g) => g.first.contains('/object/'))
        .toList();
    expect(objectBatches.map((g) => g.length), [32, 32, 11]);
    expect(
      raw.groups.every((g) => g.length <= 128 && g.length == g.toSet().length),
      isTrue,
    );
    final all = raw.groups.expand((g) => g).toList();
    expect(all.toSet(), encoded.records.keys.toSet());
    expect(all.length, encoded.records.length);
    expect(
      codec.encode(decoded.page, previous: decoded.state).records,
      isEmpty,
    );
  });

  test('native maintenance combines short strokes only within one window', () async {
    for (final mixed in [false, true]) {
      final page = NotePage(
        id: 'short',
        objects: [
          for (var i = 0; i < 12; i++)
            _stroke('s$i', count: mixed && i == 5 ? 512 : 128, seed: i),
        ],
      );
      final encoded = codec.encode(page);
      final raw = _EncodedPage(encoded.records);
      final decoded = await codec.decode(
        encoded.manifest,
        raw.read,
        verifiedSource: raw,
        shouldContinue: () => true,
      );
      final columns = raw.groups.where((g) => g.first.contains('/points/'));
      // A 512-point stroke can split earlier at a content boundary. The
      // mixed window must keep the old four-chunk (24-column) bound.
      final chunks = encoded.encodedPointChunks;
      expect(columns, hasLength(mixed ? (chunks + 3) ~/ 4 : 1));
      if (mixed) expect(columns.every((group) => group.length <= 24), isTrue);
      expect(decoded.page.toJson(), page.toJson());
    }
  });

  test('a single large stroke streams bounded column batches', () async {
    final page = NotePage(id: 'p', objects: [_stroke('large', count: 50000)]);
    final encoded = codec.encode(page);
    final raw = _BatchMemory()..records.addAll(encoded.records);
    var done = false;
    var yielded = false;
    final timer = Timer(Duration.zero, () => yielded = !done);
    final decoded = await codec.decode(
      encoded.manifest,
      raw.read,
      readMany: raw.readMany,
    );
    done = true;
    timer.cancel();
    expect(yielded, isTrue);
    expect(decoded.page.toJson(), page.toJson());
    final columns = raw.groups
        .where((g) => g.first.contains('/points/'))
        .toList();
    expect(columns.length, greaterThan(5));
    expect(columns.every((g) => g.length <= 126), isTrue);
    expect(raw.single, isEmpty);
  });

  test('batch missing, corrupt and truncated object or column reject without fallback', () async {
    final encoded = codec.encode(NotePage(id: 'p', objects: [_stroke('o')]));
    for (final key in encoded.records.keys) {
      for (var fault = 0; fault < 3; fault++) {
        final raw = _BatchMemory()..records.addAll(encoded.records);
        final bytes = Uint8List.fromList(raw.records[key]!);
        if (fault == 0) raw.records.remove(key);
        if (fault == 1) raw.records[key] = bytes..[0] ^= 1;
        if (fault == 2) {
          raw.records[key] = Uint8List.sublistView(bytes, 0, bytes.length - 1);
        }
        await expectLater(
          codec.decode(encoded.manifest, raw.read, readMany: raw.readMany),
          throwsFormatException,
        );
        expect(raw.single, isEmpty);
      }
    }
  });

  test(
    'entire object window validates before any columns are fetched',
    () async {
      final encoded = codec.encode(
        NotePage(id: 'p', objects: [_stroke('a'), _stroke('b')]),
      );
      final root = decodeJsonMap(Uint8List.sublistView(encoded.manifest, 5));
      final refs = List<String>.from(root['objects'] as List);
      final record = decodeJsonMap(encoded.records[refs.last]!);
      for (final bad in [
        {
          ...record,
          'object': {...record['object'], 'opacity': 2},
        },
        {...record, 'pointCount': 2000001},
        {
          ...record,
          'points': [
            [
              '../escape',
              ...List<String>.from(record['points'][0] as List).skip(1),
            ],
          ],
        },
        {
          ...record,
          'object': {...record['object'], 'id': 'a'},
        },
      ]) {
        final bytes = encodeJson(bad);
        final key = '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
        final raw = _BatchMemory()
          ..records.addAll({...encoded.records, key: bytes});
        await expectLater(
          codec.decode(
            _manifest({
              ...root,
              'objects': [refs.first, key],
            }),
            raw.read,
            readMany: raw.readMany,
          ),
          throwsFormatException,
        );
        expect(raw.groups, hasLength(1));
        expect(raw.single, isEmpty);
      }
    },
  );

  test('digest-valid invalid column lengths, numerical values and totals reject in batch mode', () async {
    final encoded = codec.encode(NotePage(id: 'p', objects: [_stroke('a')]));
    final root = decodeJsonMap(Uint8List.sublistView(encoded.manifest, 5));
    final old = (root['objects'] as List).single as String;
    final record = decodeJsonMap(encoded.records[old]!);
    final original = List<String>.from(record['points'][0] as List);
    final badColumns = <Uint8List>[
      Uint8List(0),
      Uint8List(7),
      Uint8List(513 * 8),
      Uint8List(16),
      for (final value in [double.nan, double.infinity, 2.0])
        Uint8List.fromList(encoded.records[original[3]]!)
          ..buffer.asByteData().setFloat64(0, value, Endian.little),
    ];
    for (final column in badColumns) {
      final columnKey =
          '${PageBlockCodec.prefix}points/${sha256.convert(column)}';
      final group = [...original]..[3] = columnKey;
      final bytes = encodeJson({
        ...record,
        'points': [group],
      });
      final objectKey =
          '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
      final raw = _BatchMemory()
        ..records.addAll({
          ...encoded.records,
          columnKey: column,
          objectKey: bytes,
        });
      await expectLater(
        codec.decode(
          _manifest({
            ...root,
            'objects': [objectKey],
          }),
          raw.read,
          readMany: raw.readMany,
        ),
        throwsFormatException,
      );
    }
    for (final count in [31, 33]) {
      final bytes = encodeJson({...record, 'pointCount': count});
      final key = '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
      final raw = _BatchMemory()
        ..records.addAll({...encoded.records, key: bytes});
      await expectLater(
        codec.decode(
          _manifest({
            ...root,
            'objects': [key],
          }),
          raw.read,
          readMany: raw.readMany,
        ),
        throwsFormatException,
      );
    }
  });

  test('cold page and snapshot reads are batched and read-only; compaction retains all reachable blocks', () async {
    final raw = _BatchMemory();
    final initial = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy.standard,
    );
    final repo = await LibraryRepository.open(store: initial);
    final page = NotePage(
      id: 'p',
      objects: [for (var i = 0; i < 70; i++) _stroke('o$i', seed: i)],
    );
    await repo.saveNotebook(Notebook(id: 'n', title: 'cold', pages: [page]));
    final snapshot = (await repo.noteSnapshots('n')).single;
    final before = raw.commitCount;
    final cold = await PageBlockStore.open(raw);
    raw.readOnly = true;
    raw.groups.clear();
    raw.single.clear();
    expect((await cold.readPage('page/n/p'))!.toJson(), page.toJson());
    expect(raw.groups, isNotEmpty);
    expect(
      raw.single.where((k) => k.contains('/object/') || k.contains('/points/')),
      isEmpty,
    );
    raw.groups.clear();
    expect(
      (await cold.readNoteSnapshot(
        'n',
        snapshot.id,
      )).notebook.pages.single.toJson(),
      page.toJson(),
    );
    expect(raw.groups, isNotEmpty);
    expect(raw.commitCount, before);
    // No new garbage: this must not write even to a read-only backing store.
    final keys = raw.records.keys.toSet();
    expect(await cold.compact(), 0);
    expect(raw.records.keys.toSet(), keys);
    await cold.close();
  });
}

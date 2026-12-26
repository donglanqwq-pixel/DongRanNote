import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

const _codec = PageBlockCodec();

NoteObject _stroke(String id, int count) => NoteObject(
  id: id,
  type: ObjectType.ink,
  points: List.generate(
    count,
    (i) => InkPoint(
      i * .125,
      -i * .375,
      time: i * 3.125,
      pressure: .875,
      tilt: .123456789,
      orientation: -2.3456789,
    ),
  ),
);

void _sameEncoding(PageBlockEncoding actual, PageBlockEncoding expected) {
  expect(actual.manifest, orderedEquals(expected.manifest));
  expect(actual.records.keys, orderedEquals(expected.records.keys));
  for (final entry in expected.records.entries) {
    expect(
      actual.records[entry.key],
      orderedEquals(entry.value),
      reason: entry.key,
    );
  }
  expect(actual.encodedObjects, expected.encodedObjects);
  expect(actual.encodedPointChunks, expected.encodedPointChunks);
}

class _ObservedPoint extends InkPoint {
  _ObservedPoint({this.slow = false}) : super(1, 2);
  final bool slow;
  int encodings = 0;

  @override
  List<double> toJson() {
    encodings++;
    if (slow) {
      final watch = Stopwatch()..start();
      while (watch.elapsedMicroseconds < 5000) {
        // Force the first completed chunk beyond the slice budget, independent
        // of the test machine's speed. Production uses ordinary InkPoint data.
      }
    }
    return super.toJson();
  }
}

class _BadPoint extends InkPoint {
  const _BadPoint(this.kind) : super(1, 2);
  final String kind;

  @override
  List<double> toJson() {
    if (kind == 'type') throw TypeError();
    if (kind == 'range') return [1, 2, 0];
    return [double.nan, 2, 0, .5, 0, 0];
  }
}

void main() {
  test('remapped snapshot metadata reuses validated samples but not changed point lists', () async {
    final original = NotePage(id: 'old', objects: [_stroke('ink', 1400)]);
    final encoded = _codec.encode(original);
    final decoded = await _codec.decode(
      encoded.manifest,
      (key) async => encoded.records[key],
    );
    final source = decoded.state.pointSources.single;
    final remapped = decoded.page.copyWith(
      id: 'new',
      objects: [decoded.page.objects.single.copyWith(id: 'new-ink')],
    );
    final copy = await _codec.encodeCooperatively(
      remapped,
      reusedPoints: {source.points: source},
    );
    final cold = _codec.encode(remapped);
    expect(copy.manifest, cold.manifest);
    expect(copy.encodedPointChunks, 0);
    expect(copy.encodedObjects, 1);
    expect(copy.records.keys.any((k) => k.contains('/points/')), isFalse);
    final read = await _codec.decode(
      copy.manifest,
      (key) async => copy.records[key] ?? encoded.records[key],
    );
    expect(read.page.id, 'new');
    expect(read.page.objects.single.id, 'new-ink');
    expect(
      read.page.objects.single.points.map((p) => p.toJson()),
      original.objects.single.points.map((p) => p.toJson()),
    );
    final changed = remapped.copyWith(
      objects: [
        remapped.objects.single.copyWith(points: [const InkPoint(99, 88)]),
      ],
    );
    final changedCopy = await _codec.encodeCooperatively(
      changed,
      reusedPoints: {changed.objects.single.points: source},
    );
    expect(changedCopy.encodedPointChunks, greaterThan(0));
    expect(changedCopy.manifest, _codec.encode(changed).manifest);
  });

  test('cooperative cold records and manifests are byte-identical', () async {
    for (final kind in BackgroundKind.values) {
      final page = NotePage(
        id: 'p',
        label: '完整六列与元数据',
        background: PageBackground(
          kind: kind,
          color: 0xff112233,
          markdownRange: kind == BackgroundKind.markdown
              ? (firstBlock: 2, firstLine: 3, lastBlock: 4, endLine: 5)
              : null,
        ),
        objects: [
          for (final type in ObjectType.values)
            _stroke(type.name, 1025).copyWith(
              type: type,
              position: const Offset(-10.125, 30.75),
              rotation: -.75,
              scaleX: -1.5,
              color: 0xff123456,
              text: '冬闲\nnotes',
              imageBorder: true,
            ),
        ],
      );
      final sync = _codec.encode(page);
      final cooperative = await _codec.encodeCooperatively(page);
      _sameEncoding(cooperative, sync);
      final decoded = await _codec.decode(
        cooperative.manifest,
        (key) async => cooperative.records[key],
      );
      expect(decoded.page.toJson(), page.toJson());
      final unchanged = await _codec.encodeCooperatively(
        decoded.page,
        previous: decoded.state,
      );
      expect(unchanged.records, isEmpty);
      expect(unchanged.encodedObjects, 0);
      expect(unchanged.encodedPointChunks, 0);
    }
    _sameEncoding(
      await _codec.encodeCooperatively(NotePage(id: 'empty')),
      _codec.encode(NotePage(id: 'empty')),
    );
  });

  test(
    'warm append, transform and local edits share bytes and reuse state',
    () async {
      final observed = _ObservedPoint();
      final old = NoteObject(
        id: 'old',
        type: ObjectType.ink,
        points: [observed],
      );
      final long = _stroke('long', 4096);
      final page = NotePage(id: 'p', objects: [old, long]);
      final first = _codec.encode(page);
      expect(observed.encodings, 1);
      final appended = page.copyWith(
        objects: [old, long, _stroke('new', 1025)],
      );
      final sync = _codec.encode(appended, previous: first.state);
      final cooperative = await _codec.encodeCooperatively(
        appended,
        previous: first.state,
      );
      _sameEncoding(cooperative, sync);
      expect(cooperative.encodedObjects, 1);
      expect(observed.encodings, 1);

      final changed = page.copyWith(
        objects: [
          old.copyWith(rotation: .75),
          long.copyWith(points: long.points.sublist(1)),
        ],
      );
      _sameEncoding(
        await _codec.encodeCooperatively(changed, previous: cooperative.state),
        _codec.encode(changed, previous: sync.state),
      );
      expect(observed.encodings, 1);
      final unchanged = await _codec.encodeCooperatively(
        appended,
        previous: cooperative.state,
      );
      expect(unchanged.records, isEmpty);
      expect(unchanged.encodedObjects, 0);
      expect(unchanged.encodedPointChunks, 0);
      expect(observed.encodings, 1);
    },
  );

  test(
    'one large stroke yields to event timers during encode and decode',
    () async {
      final page = NotePage(id: 'p', objects: [_stroke('large', 100000)]);
      var encodingDone = false;
      var timerDuringEncode = false;
      final encodeTimer = Timer(
        Duration.zero,
        () => timerDuringEncode = !encodingDone,
      );
      final encoded = await _codec.encodeCooperatively(page);
      encodingDone = true;
      encodeTimer.cancel();
      expect(timerDuringEncode, isTrue);

      var decodingDone = false;
      var timerDuringDecode = false;
      final decodeTimer = Timer(
        Duration.zero,
        () => timerDuringDecode = !decodingDone,
      );
      final decoded = await _codec.decode(
        encoded.manifest,
        (key) async => encoded.records[key],
      );
      decodingDone = true;
      decodeTimer.cancel();
      expect(timerDuringDecode, isTrue);
      expect(decoded.page.toJson(), page.toJson());
    },
  );

  test(
    'encode errors after a yield preserve FormatException and publish nothing',
    () async {
      for (final kind in ['type', 'range', 'finite']) {
        final raw = MemoryKeyValueStore();
        final store = await PageBlockStore.open(raw);
        final repo = await LibraryRepository.open(store: store);
        final original = Notebook(
          id: 'n',
          title: '已保存',
          pages: [NotePage(id: 'p')],
        );
        await repo.saveNotebook(original);
        final before = {
          for (final entry in raw.records.entries)
            entry.key: Uint8List.fromList(entry.value),
        };
        final commits = raw.commitCount;
        final points = <InkPoint>[
          _ObservedPoint(slow: true),
          ..._stroke('samples', 1024).points,
          _BadPoint(kind),
        ];
        final invalid = original.copyWith(
          pages: [
            NotePage(
              id: 'p',
              objects: [
                NoteObject(id: 'bad', type: ObjectType.ink, points: points),
              ],
            ),
          ],
        );
        expect(
          () => _codec.encode(invalid.pages.single),
          throwsFormatException,
        );
        var timerRan = false;
        final timer = Timer(Duration.zero, () => timerRan = true);
        await expectLater(repo.saveNotebook(invalid), throwsFormatException);
        timer.cancel();
        expect(timerRan, isTrue);
        expect(raw.records, before);
        expect(raw.commitCount, commits);
        expect(repo.notebook('n'), same(original));
        expect(await store.readPage('page/n/p'), same(original.pages.single));
        await repo.close();
      }
    },
  );

  test(
    'decode failures after a yielded stroke retain format normalization',
    () async {
      final page = NotePage(
        id: 'p',
        objects: [_stroke('large', 100000), _stroke('missing', 1)],
      );
      final encoded = _codec.encode(page);
      final refs =
          decodeJsonMap(Uint8List.sublistView(encoded.manifest, 5))['objects']
              as List;
      for (final kind in ['missing', 'type', 'range']) {
        var timerRan = false;
        final timer = Timer(Duration.zero, () => timerRan = true);
        await expectLater(
          _codec.decode(encoded.manifest, (key) async {
            if (key == refs.last) {
              if (kind == 'type') throw TypeError();
              if (kind == 'range') throw RangeError('bad read');
              return null;
            }
            return encoded.records[key];
          }),
          throwsFormatException,
        );
        timer.cancel();
        expect(timerRan, isTrue);
      }
    },
  );

  test(
    'failed cooperative commit retries without adopting provisional identity',
    () async {
      final raw = MemoryKeyValueStore();
      final store = await PageBlockStore.open(raw);
      final repo = await LibraryRepository.open(store: store);
      final original = Notebook(
        id: 'n',
        title: '已保存',
        pages: [NotePage(id: 'p')],
      );
      await repo.saveNotebook(original);
      final point = _ObservedPoint(slow: true);
      final changed = original.copyWith(
        pages: [
          NotePage(
            id: 'p',
            objects: [
              NoteObject(id: 'new', type: ObjectType.ink, points: [point]),
            ],
          ),
        ],
      );
      final before = {
        for (final entry in raw.records.entries)
          entry.key: Uint8List.fromList(entry.value),
      };
      raw.failNextCommit = true;
      await expectLater(repo.saveNotebook(changed), throwsStateError);
      expect(raw.records, before);
      expect(await store.readPage('page/n/p'), same(original.pages.single));
      await repo.saveNotebook(changed);
      expect(point.encodings, 2);
      expect(await store.readPage('page/n/p'), same(changed.pages.single));
      expect((await repo.checkIntegrity()).isValid, isTrue);
      await repo.close();
    },
  );
}

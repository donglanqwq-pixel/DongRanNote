import 'dart:typed_data';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

const codec = PageBlockCodec();
NoteObject stroke(String id, [int count = 3]) => NoteObject(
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
Map<String, dynamic> manifestJson(Uint8List bytes) =>
    decodeJsonMap(Uint8List.sublistView(bytes, 5));
Uint8List manifest(Map<String, dynamic> json) =>
    Uint8List.fromList([68, 78, 80, 66, 1, ...encodeJson(json)]);
Future<PageBlockDecoding> decode(PageBlockEncoding e) =>
    codec.decode(e.manifest, (key) async => e.records[key]);

class _ObservedPoint extends InkPoint {
  _ObservedPoint() : super(1, 2);
  int encodings = 0;
  @override
  List<double> toJson() {
    encodings++;
    return super.toJson();
  }
}

void main() {
  test('real eraser rebasing reuses untouched sensor columns', () async {
    final old = NoteObject(
      id: 'o',
      type: ObjectType.ink,
      width: 4095,
      height: 2,
      points: List.generate(
        4096,
        (i) => InkPoint(i.toDouble(), 2, time: i * 4.0),
      ),
    );
    final page = NotePage(id: 'p', objects: [old]);
    final before = codec.encode(page);
    final erased = eraseInkObjects([old], [const Offset(0, 2)], radius: 3);
    expect(erased.changed, isTrue);
    final changed = page.copyWith(objects: erased.objects);
    final after = codec.encode(changed, previous: before.state);
    final oldRefs = before.records.keys.toSet();
    final fresh = after.records.entries.where((e) => !oldRefs.contains(e.key));
    final pointBytes = fresh
        .where((e) => e.key.contains('/points/'))
        .fold<int>(0, (n, e) => n + e.value.length);
    final totalBytes = fresh.fold<int>(
      after.manifest.length,
      (n, e) => n + e.value.length,
    );
    expect(pointBytes, lessThan(old.points.length * 48 ~/ 2));
    final disk = {...before.records, ...after.records};
    final decoded = await codec.decode(
      after.manifest,
      (key) async => disk[key],
    );
    expect(decoded.page.toJson(), changed.toJson());
    // ignore: avoid_print
    print('real-eraser newPointBytes=$pointBytes totalWriteBytes=$totalBytes');
  });

  test('hot saves never serialize old point payloads', () {
    final point = _ObservedPoint();
    final old = NoteObject(id: 'old', type: ObjectType.ink, points: [point]);
    final page = NotePage(id: 'p', objects: [old]);
    final first = codec.encode(page);
    expect(point.encodings, 1);
    final added = codec.encode(
      page.copyWith(objects: [old, stroke('new')]),
      previous: first.state,
    );
    expect(point.encodings, 1);
    codec.encode(
      page.copyWith(objects: [old.copyWith(rotation: .75)]),
      previous: added.state,
    );
    expect(point.encodings, 1);
  });

  test(
    'all object types, backgrounds, transforms and six point fields roundtrip',
    () async {
      for (final kind in BackgroundKind.values) {
        final objects = [
          for (final type in ObjectType.values)
            stroke(type.name).copyWith(
              type: type,
              position: const Offset(-10.125, 30.75),
              width: 133.5,
              height: 227.125,
              rotation: -2.75,
              scaleX: -1.5,
              scaleY: .75,
              locked: true,
              groupId: 'group',
              crossPageId: 'cross',
              opacity: .875,
              color: 0xff123456,
              strokeWidth: 4.125,
              brush: BrushKind.pencil,
              pressureEnabled: false,
              speedEnabled: false,
              tiltEnabled: false,
              tiltShading: true,
              inkVersion: 2,
              smoothing: .375,
              text: '冬闲\nnotes',
              fontSize: 27.5,
              fontFamily: 'serif',
              bold: true,
              textAlign: 'right',
              shape: ShapeKind.triangle,
              fillColor: 0x88112233,
              assetId: 'original-asset',
              crop: const Rect.fromLTWH(.125, .25, .5, .625),
              imageBorder: true,
            ),
        ];
        final page = NotePage(
          id: 'page',
          width: 810,
          height: 1080,
          bookmarked: true,
          label: '保留',
          automaticBlank: true,
          objects: objects,
          background: PageBackground(
            kind: kind,
            color: 0xff112233,
            assetId: 'original-background',
            sourcePage: 7,
            markdownRange: kind == BackgroundKind.markdown
                ? (firstBlock: 2, firstLine: 3, lastBlock: 4, endLine: 5)
                : null,
            crop: const Rect.fromLTWH(.125, .25, .5, .5),
          ),
        );
        final original = page.toJson();
        final encoded = codec.encode(page);
        final decoded = await decode(encoded);
        expect(decoded.page.toJson(), original);
        expect(page.toJson(), original);
        expect(encoded.encodedObjects, 4);
        expect(encoded.encodedPointChunks, 4);
        expect(
          encoded.records.keys.every(
            (key) => key.startsWith(PageBlockCodec.prefix),
          ),
          isTrue,
        );
        final unchanged = codec.encode(decoded.page, previous: decoded.state);
        expect(unchanged.records, isEmpty);
        expect(unchanged.encodedObjects, 0);
        expect(unchanged.encodedPointChunks, 0);
      }
    },
  );

  test(
    'append, transform, decode append and undo reuse durable object refs',
    () async {
      final first = stroke('one', 1025);
      final page = NotePage(id: 'p', objects: [first]);
      final initial = codec.encode(page);
      expect(initial.encodedPointChunks, greaterThanOrEqualTo(3));
      final pointBlocks = initial.records.entries.where(
        (e) => e.key.contains('/points/'),
      );
      expect(
        pointBlocks.every(
          (e) => e.value.length <= 512 * 8 && e.value.length % 8 == 0,
        ),
        isTrue,
      );
      final objectRef =
          (manifestJson(initial.manifest)['objects'] as List).single;
      final groups =
          decodeJsonMap(initial.records[objectRef]!)['points'] as List;
      expect(groups.every((g) => (g as List).length == 6), isTrue);
      expect(
        groups.fold<int>(
          0,
          (sum, group) => sum + initial.records[group[0]]!.length ~/ 8,
        ),
        1025,
      );
      expect(
        pointBlocks.fold<int>(0, (sum, e) => sum + e.value.length),
        lessThanOrEqualTo(1025 * 48),
      );
      final appended = page.copyWith(objects: [first, stroke('two')]);
      final hot = codec.encode(appended, previous: initial.state);
      expect(hot.encodedObjects, 1);
      expect(hot.encodedPointChunks, 1);
      expect(hot.records.length, inInclusiveRange(2, 7));
      expect(
        manifestJson(hot.manifest)['objects'][0],
        manifestJson(initial.manifest)['objects'][0],
      );
      final moved = first.copyWith(position: const Offset(33, 77));
      expect(identical(first.points, moved.points), isTrue);
      final transformed = codec.encode(
        page.copyWith(objects: [moved]),
        previous: hot.state,
      );
      expect(transformed.encodedObjects, 1);
      expect(transformed.encodedPointChunks, 0);
      expect(transformed.records.length, 1);
      final disk = {...initial.records, ...hot.records, ...transformed.records};
      final loaded = await codec.decode(hot.manifest, (key) async => disk[key]);
      final again = codec.encode(
        loaded.page.copyWith(
          objects: [...loaded.page.objects, stroke('three')],
        ),
        previous: loaded.state,
      );
      expect(again.encodedObjects, 1);
      expect(again.encodedPointChunks, 1);
      final undo = codec.encode(
        loaded.page.copyWith(objects: [loaded.page.objects.first]),
        previous: again.state,
      );
      expect(undo.records, isEmpty);
      expect(
        manifestJson(undo.manifest)['objects'],
        manifestJson(initial.manifest)['objects'],
      );
      expect(first.points[0].toJson(), [
        0.0,
        0.0,
        0.0,
        .875,
        .123456789,
        -2.3456789,
      ]);
    },
  );

  test('source lists cannot mutate persisted identities', () {
    final points = [const InkPoint(1, 2)];
    final object = NoteObject(id: 'o', type: ObjectType.ink, points: points);
    final page = NotePage(id: 'p', objects: [object]);
    final before = codec.encode(page);
    points.clear();
    expect(object.points.length, 1);
    expect(() => object.points.clear(), throwsUnsupportedError);
    expect(codec.encode(page, previous: before.state).records, isEmpty);
  });

  test('content anchors preserve unchanged tail blocks after local edits', () async {
    final original = stroke('long', 4096);
    final page = NotePage(id: 'p', objects: [original]);
    final first = codec.encode(page);
    final root = manifestJson(first.manifest);
    final objectKey = (root['objects'] as List).single as String;
    final oldGroups =
        (decodeJsonMap(first.records[objectKey]!)['points'] as List);
    final oldRefs = oldGroups.expand((g) => (g as List).cast<String>()).toSet();
    final edits = <List<InkPoint>>[
      original.points.sublist(1),
      [...original.points.take(1500), ...original.points.skip(1501)],
      [
        ...original.points.take(1500),
        const InkPoint(123.456, 789.123),
        ...original.points.skip(1500),
      ],
      [...original.points, const InkPoint(17.125, 88.75)],
    ];
    for (var i = 0; i < edits.length; i++) {
      final changed = page.copyWith(
        objects: [original.copyWith(points: edits[i])],
      );
      final encoded = codec.encode(changed, previous: first.state);
      final objectKey =
          (manifestJson(encoded.manifest)['objects'] as List).single as String;
      final newGroups =
          (decodeJsonMap(encoded.records[objectKey]!)['points'] as List);
      final newRefs = newGroups
          .expand((g) => (g as List).cast<String>())
          .toList();
      final reused = newRefs.where(oldRefs.contains).length;
      expect(
        reused,
        greaterThanOrEqualTo(oldRefs.length ~/ 2),
        reason: 'edit $i should retain most old blocks',
      );
      if (i < 3) {
        expect(
          newGroups.last,
          oldGroups.last,
          reason: 'edit $i tail must resynchronize',
        );
      }
      expect(
        encoded.records.keys
            .where((k) => k.contains('/points/'))
            .any(oldRefs.contains),
        isFalse,
      );
      final disk = {...first.records, ...encoded.records};
      final loaded = await codec.decode(
        encoded.manifest,
        (key) async => disk[key],
      );
      expect(loaded.page.toJson(), changed.toJson());
      final newBytes = encoded.records.entries
          .where((e) => e.key.contains('/points/'))
          .fold<int>(0, (n, e) => n + e.value.length);
      // This fixture permits at most two maximum-size changed blocks.
      expect(
        newBytes,
        lessThanOrEqualTo(1024 * 48),
        reason: 'edit $i rewrites only a local region',
      );
      // ignore: avoid_print
      print(
        'content-anchor edit=$i oldBlocks=${oldRefs.length} reused=$reused newPointBytes=$newBytes',
      );
    }
  });

  test(
    'bad magic, unknown version, malformed JSON and truncated manifest reject',
    () async {
      final e = codec.encode(NotePage(id: 'p', objects: [stroke('o')]));
      final unknown = Uint8List.fromList(e.manifest)..[4] = 2;
      expect(PageBlockCodec.isManifest(unknown), isTrue);
      for (final bytes in [
        Uint8List(5),
        unknown,
        Uint8List.fromList([68, 78, 80, 66]),
        Uint8List.sublistView(e.manifest, 0, e.manifest.length - 1),
        manifest({'page': [], 'objects': []}),
        manifest({
          'page': {'id': 'p'},
          'objects': 'wrong',
        }),
      ]) {
        await expectLater(
          codec.decode(bytes, (key) async => e.records[key]),
          throwsFormatException,
        );
      }
    },
  );

  test('missing, corrupt and truncated records reject', () async {
    final e = codec.encode(NotePage(id: 'p', objects: [stroke('o')]));
    for (final key in e.records.keys) {
      for (final mode in [0, 1, 2]) {
        final records = {...e.records};
        final bytes = Uint8List.fromList(records[key]!);
        if (mode == 0) {
          records.remove(key);
        }
        if (mode == 1) {
          bytes[0] ^= 1;
          records[key] = bytes;
        }
        if (mode == 2) {
          records[key] = Uint8List.sublistView(bytes, 0, bytes.length - 1);
        }
        await expectLater(
          codec.decode(e.manifest, (key) async => records[key]),
          throwsFormatException,
        );
      }
    }
  });

  test(
    'duplicate IDs, invalid refs and object limits reject before reads',
    () async {
      final e = codec.encode(NotePage(id: 'p', objects: [stroke('o')]));
      final root = manifestJson(e.manifest);
      final ref = (root['objects'] as List).single;
      await expectLater(
        codec.decode(
          manifest({
            ...root,
            'objects': [ref, ref],
          }),
          (key) async => e.records[key],
        ),
        throwsFormatException,
      );
      var reads = 0;
      for (final refs in [
        ['../escape'],
        [ref.toUpperCase()],
        ['$ref/../escape'],
        List.filled(20001, ref),
      ]) {
        await expectLater(
          codec.decode(manifest({...root, 'objects': refs}), (key) async {
            reads++;
            return e.records[key];
          }),
          throwsFormatException,
        );
      }
      expect(reads, 0);
      expect(
        () => codec.encode(
          NotePage(id: 'p', objects: [stroke('o'), stroke('o')]),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'digest-valid malicious lengths, counts and model fields reject',
    () async {
      final e = codec.encode(NotePage(id: 'p', objects: [stroke('o')]));
      final root = manifestJson(e.manifest);
      final objectKey = (root['objects'] as List).single as String;
      final object = decodeJsonMap(e.records[objectKey]!);
      Future<void> badObject(
        Map<String, dynamic> json, {
        Map<String, Uint8List> extra = const {},
      }) async {
        final bytes = encodeJson(json);
        final key = '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
        final records = {...e.records, ...extra, key: bytes};
        await expectLater(
          codec.decode(
            manifest({
              ...root,
              'objects': [key],
            }),
            (key) async => records[key],
          ),
          throwsFormatException,
        );
      }

      for (final count in [-1, 2000001, 512, 0, 2, 4, 3.5]) {
        await badObject({...object, 'pointCount': count});
      }
      for (final metadata in [
        {...object['object'], 'width': -1},
        {...object['object'], 'opacity': 2},
        {...object['object'], 'color': -1},
        {...object['object'], 'points': []},
        {...object['object'], 'id': ''},
      ]) {
        await badObject({...object, 'object': metadata});
      }
      for (final value in [double.nan, double.infinity, 1e20, 2.0]) {
        final group = List<String>.from(object['points'][0] as List);
        final bytes = Uint8List.fromList(e.records[group[3]]!);
        ByteData.sublistView(bytes).setFloat64(0, value, Endian.little);
        final key = '${PageBlockCodec.prefix}points/${sha256.convert(bytes)}';
        group[3] = key;
        await badObject(
          {
            ...object,
            'points': [group],
          },
          extra: {key: bytes},
        );
      }
      final overlong = Uint8List(513 * 8);
      final key = '${PageBlockCodec.prefix}points/${sha256.convert(overlong)}';
      await badObject(
        {
          ...object,
          'points': [
            [key, ...List<String>.from(object['points'][0] as List).skip(1)],
          ],
        },
        extra: {key: overlong},
      );
      for (final length in [0, 7, 9, 16]) {
        final bytes = Uint8List(length);
        final key = '${PageBlockCodec.prefix}points/${sha256.convert(bytes)}';
        await badObject(
          {
            ...object,
            'points': [
              [key, ...List<String>.from(object['points'][0] as List).skip(1)],
            ],
          },
          extra: {key: bytes},
        );
      }
      for (final group in [
        [],
        (object['points'][0] as List).take(5).toList(),
        [...object['points'][0], object['points'][0][0]],
        ['../escape', ...(object['points'][0] as List).skip(1)],
      ]) {
        await badObject({
          ...object,
          'points': [group],
        });
      }
    },
  );

  test('page and encode model bounds reject rather than clamp', () async {
    final e = codec.encode(NotePage(id: 'p'));
    final root = manifestJson(e.manifest);
    for (final page in [
      {...root['page'], 'width': 20001},
      {...root['page'], 'objects': []},
      {...root['page'], 'background': []},
    ]) {
      await expectLater(
        codec.decode(manifest({...root, 'page': page}), (key) async => null),
        throwsFormatException,
      );
    }
    expect(
      () => codec.encode(
        NotePage(id: 'p', objects: [stroke('o').copyWith(opacity: 2)]),
      ),
      throwsFormatException,
    );
    expect(
      () => codec.encode(
        NotePage(
          id: 'p',
          objects: [
            NoteObject(
              id: 'o',
              type: ObjectType.ink,
              points: [const InkPoint(double.nan, 2)],
            ),
          ],
        ),
      ),
      throwsFormatException,
    );
  });

  test(
    'aggregate metadata plus declared samples rejects before point reads',
    () async {
      final e = codec.encode(NotePage(id: 'p', objects: [stroke('o')]));
      final root = manifestJson(e.manifest);
      final oldKey = (root['objects'] as List).single as String;
      final object = decodeJsonMap(e.records[oldKey]!);
      final bytes = encodeJson({
        ...object,
        'object': {...object['object'], 'text': 'a' * (5 * 1024 * 1024)},
        'pointCount': 2000000,
      });
      final key = '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
      var pointReads = 0;
      await expectLater(
        codec.decode(
          manifest({
            ...root,
            'objects': [key],
          }),
          (ref) async {
            if (ref == key) return bytes;
            pointReads++;
            return null;
          },
        ),
        throwsFormatException,
      );
      expect(pointReads, 0);
    },
  );

  test('identical constant columns share physical records', () async {
    final points = List.generate(
      1025,
      (_) =>
          const InkPoint(1, 1, time: 1, pressure: 1, tilt: 1, orientation: 1),
    );
    final page = NotePage(
      id: 'p',
      objects: [NoteObject(id: 'o', type: ObjectType.ink, points: points)],
    );
    final encoded = codec.encode(page);
    final objectKey =
        (manifestJson(encoded.manifest)['objects'] as List).single;
    final groups = decodeJsonMap(encoded.records[objectKey]!)['points'] as List;
    expect(groups.every((g) => (g as List).toSet().length == 1), isTrue);
    final logicalBytes = groups.fold<int>(
      0,
      (n, g) => n + encoded.records[g[0]]!.length * 6,
    );
    expect(logicalBytes, 1025 * 48);
    final physicalBytes = encoded.records.entries
        .where((e) => e.key.contains('/points/'))
        .fold<int>(0, (n, e) => n + e.value.length);
    expect(physicalBytes, lessThanOrEqualTo(1025 * 8));
    expect((await decode(encoded)).page.toJson(), page.toJson());
  });
}

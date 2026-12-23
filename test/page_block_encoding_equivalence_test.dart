import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

// Independent reference for the original on-disk point splitting algorithm.
// Keep the unconditional fingerprint and fixed-size buffers here so changes
// to the optimized encoder cannot silently change anchors or emitted bytes.
List<List<String>> _referenceGroups(
  List<InkPoint> points,
  Map<String, Uint8List> records,
) {
  var columns = List.generate(6, (_) => Uint8List(512 * 8));
  var data = columns.map(ByteData.sublistView).toList();
  var count = 0;
  final groups = <List<String>>[];
  for (var i = 0; i < points.length; i++) {
    final values = points[i].toJson();
    for (var j = 0; j < 6; j++) {
      data[j].setFloat64(count * 8, values[j], Endian.little);
    }
    var hash = 0;
    for (var j = 4; j < 12; j++) {
      hash =
          ((hash * 31) ^
              data[j ~/ 2].getUint32(count * 8 + (j % 2) * 4, Endian.little)) &
          0xffffffff;
    }
    final fingerprint = (hash ^ (hash >>> 16)) & 0xffffffff;
    count++;
    if (count == 512 ||
        (count >= 64 && fingerprint & 255 == 0) ||
        i == points.length - 1) {
      final group = <String>[];
      for (final column in columns) {
        final bytes = Uint8List.sublistView(column, 0, count * 8);
        final key = '${PageBlockCodec.prefix}points/${sha256.convert(bytes)}';
        group.add(key);
        records[key] = bytes;
      }
      groups.add(group);
      columns = List.generate(6, (_) => Uint8List(512 * 8));
      data = columns.map(ByteData.sublistView).toList();
      count = 0;
    }
  }
  return groups;
}

void main() {
  const codec = PageBlockCodec();
  test(
    'optimized cold encoding retains original bytes and chunk boundaries',
    () async {
      for (var pattern = 0; pattern < 4; pattern++) {
        final objects = <NoteObject>[];
        for (final count in [0, 1, 63, 64, 65, 511, 512, 513, 1025, 4096]) {
          objects.add(
            NoteObject(
              id: 'o$count',
              type: ObjectType.ink,
              points: List.generate(count, (i) {
                if (pattern == 0) return const InkPoint(1, -0.0);
                return InkPoint(
                  pattern == 1 ? 1 : i * .125,
                  pattern == 1 ? 2 : -i * .375,
                  time: pattern == 1 ? 0 : i * 3.125,
                  pressure: pattern == 3 ? (i % 101) / 100 : .875,
                  tilt: pattern == 2 ? .123456789 : (i % 97) * .01,
                  orientation: pattern == 3 ? (i % 137) * -.025 : -2.3456789,
                );
              }),
            ),
          );
        }
        final page = NotePage(id: 'p', objects: objects);
        final expectedRecords = <String, Uint8List>{};
        final objectRefs = <String>[];
        var chunks = 0;
        for (final object in objects) {
          final groups = _referenceGroups(object.points, expectedRecords);
          chunks += groups.length;
          final metadata = object.copyWith(points: const []).toJson()
            ..remove('points');
          final bytes = encodeJson({
            'object': metadata,
            'points': groups,
            'pointCount': object.points.length,
          });
          final ref = '${PageBlockCodec.prefix}object/${sha256.convert(bytes)}';
          expectedRecords[ref] = bytes;
          objectRefs.add(ref);
        }
        final metadata = page.copyWith(objects: const []).toJson()
          ..remove('objects');
        final expectedManifest = [
          68,
          78,
          80,
          66,
          1,
          ...encodeJson({'page': metadata, 'objects': objectRefs}),
        ];
        for (final encoded in [
          codec.encode(page),
          await codec.encodeCooperatively(page),
        ]) {
          expect(
            encoded.manifest,
            orderedEquals(expectedManifest),
            reason: 'pattern $pattern',
          );
          expect(encoded.records.keys, orderedEquals(expectedRecords.keys));
          for (final entry in expectedRecords.entries) {
            expect(
              encoded.records[entry.key],
              orderedEquals(entry.value),
              reason: entry.key,
            );
          }
          expect(encoded.encodedPointChunks, chunks);
          expect(encoded.encodedObjects, objects.length);
        }
      }
    },
  );

  test(
    'cold point reuse preserves exact bytes across nonadjacent columns',
    () async {
      final points = List.generate(
        42,
        (i) => InkPoint(i / 8, 0.0, time: i * 1.5),
      );
      final first = NoteObject(
        id: 'first',
        type: ObjectType.ink,
        points: points,
      );
      final different = [...points];
      // This sample is outside the digest lookup's three sampled positions,
      // and positive/negative zero differ only in the binary representation.
      different[1] = different[1].copyWith(y: -0.0);
      final page = NotePage(
        id: 'p',
        objects: [
          first,
          first.copyWith(id: 'collision', points: different),
          first.copyWith(id: 'copy', position: const Offset(20, 40)),
        ],
      );
      final pointRecords = <String, Uint8List>{};
      final refs = [
        for (final o in page.objects) _referenceGroups(o.points, pointRecords),
      ];
      expect(refs[0], refs[2]);
      expect(refs[0][0][1], isNot(refs[1][0][1]));
      for (final encoded in [
        codec.encode(page),
        await codec.encodeCooperatively(page),
      ]) {
        final actual = Map.fromEntries(
          encoded.records.entries.where((e) => e.key.contains('/points/')),
        );
        expect(actual, pointRecords);
        expect(encoded.encodedPointChunks, 2);
        expect(encoded.encodedObjects, 3);
        final roundTrip = await codec.decode(
          encoded.manifest,
          (key) async => encoded.records[key],
        );
        expect(roundTrip.page.objects[1].points[1].y.isNegative, isTrue);
        expect(roundTrip.page.objects[2].points[1].y.isNegative, isFalse);
        expect(roundTrip.page.objects[2].position, const Offset(20, 40));
      }
    },
  );

  test('previous-column reuse does not suppress new-object repair records', () {
    final points = List.generate(1025, (i) => InkPoint(i * .125, 2));
    final old = NoteObject(id: 'old', type: ObjectType.ink, points: points);
    final page = NotePage(id: 'p', objects: [old]);
    final before = codec.encode(page);
    final changed = old.copyWith(
      points: points.map((p) => p.copyWith()).toList(),
    );
    final added = old.copyWith(
      id: 'new',
      points: points.map((p) => p.copyWith()).toList(),
    );
    final after = codec.encode(
      page.copyWith(objects: [changed, added]),
      previous: before.state,
    );
    final expectedPoints = <String, Uint8List>{};
    final groups = _referenceGroups(points, expectedPoints);
    expect(after.encodedPointChunks, groups.length);
    for (final entry in expectedPoints.entries) {
      expect(after.records[entry.key], orderedEquals(entry.value));
    }
  });
}

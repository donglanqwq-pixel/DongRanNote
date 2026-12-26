import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/safe_archive.dart';

void main() {
  test(
    'ratio repair preserves compressed entries and validates restored bytes',
    () async {
      final varied = Uint8List(2 * 1024 * 1024);
      var state = 1234567;
      for (var i = 0; i < varied.length; i++) {
        state ^= (state << 13) & 0xffffffff;
        state ^= state >> 17;
        state ^= (state << 5) & 0xffffffff;
        state &= 0xffffffff;
        varied[i] = state & 255;
      }
      final payloads = {'varied': varied, 'repeated': Uint8List(varied.length)};
      final snapshot = LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'fixture',
            title: 'Generated archive',
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  NoteObject(
                    id: 'ink',
                    type: ObjectType.ink,
                    points: const [
                      InkPoint(
                        1,
                        2,
                        pressure: .25,
                        time: 12,
                        tilt: .5,
                        orientation: 1,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
        folders: [],
        settings: {},
        assets: {
          for (final entry in payloads.entries)
            entry.key: AssetRecord(
              id: entry.key,
              filename: '${entry.key}.bin',
              mimeType: 'application/octet-stream',
              size: entry.value.length,
              sha256: sha256.convert(entry.value).toString(),
            ),
        },
        assetBytes: payloads,
      );
      const codec = SafeArchiveCodec(
        limits: ArchiveLimits(maxExpansionRatio: 100),
      );
      final times = <int>[];
      late Uint8List encoded;
      for (var i = 0; i < 3; i++) {
        final watch = Stopwatch()..start();
        encoded = codec.encode(snapshot, backup: true);
        times.add(watch.elapsedMicroseconds);
      }
      final archive = ZipDecoder().decodeBytes(encoded, verify: true);
      expect(
        (archive.findFile('assets/repeated')!.rawContent as ZipFile)
            .compressionMethod,
        CompressionType.none,
      );
      expect(
        (archive.findFile('assets/varied')!.rawContent as ZipFile)
            .compressionMethod,
        CompressionType.deflate,
      );
      final decoded = codec.decode(encoded, expectBackup: true);
      expect(decoded.summary.noteCount, 1);
      expect(
        decoded.snapshot.notebooks.single.toJson(),
        snapshot.notebooks.single.toJson(),
      );
      for (final entry in payloads.entries) {
        final restored = decoded.snapshot.assetBytes[entry.key]!;
        expect(restored.length, entry.value.length);
        for (var i = 0; i < restored.length; i++) {
          if (restored[i] != entry.value[i]) {
            fail('${entry.key}: mismatch at $i');
          }
        }
      }
      const tooSmall = SafeArchiveCodec(
        limits: ArchiveLimits(
          maxExpansionRatio: 100,
          maxCompressedBytes: 3 * 1024 * 1024,
        ),
      );
      expect(
        () => tooSmall.encode(snapshot, backup: true),
        throwsFormatException,
      );
      final report = Directory('artifacts/reports/verification/cleanup-media');
      await report.create(recursive: true);
      const phase = String.fromEnvironment(
        'MEDIA_ARCHIVE_PHASE',
        defaultValue: 'after',
      );
      await File('${report.path}/ratio-repair-$phase.json').writeAsString(
        jsonEncode({
          'encodeMicroseconds': times,
          'encodedBytes': encoded.length,
          'variedBytes': varied.length,
          'repeatedBytes': varied.length,
          'restoredEveryByte': true,
        }),
      );
      await File('${report.path}/generated-ratio-repair.dlbackup')
          .writeAsBytes(encoded);
    },
  );
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/archive_digest_stub.dart'
    if (dart.library.js_interop) 'package:lightweight_notes/data/archive_digest_web.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Uint8List _rewrite(
  Uint8List bytes,
  void Function(Map<String, Uint8List>) edit,
) {
  final files = {
    for (final file in ZipDecoder().decodeBytes(bytes))
      file.name: Uint8List.fromList(file.content),
  };
  edit(files);
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test(
    'native digest skips small entries and hashes exact typed-data views',
    () async {
      expect(startArchiveDigest(Uint8List(100)), isNull);
      final bytes = Uint8List.fromList(List.generate(70000, (i) => i % 251));
      final view = Uint8List.sublistView(bytes, 3, bytes.length - 5);
      final pending = startArchiveDigest(view);
      // Flutter's browser test runner serves localhost, a secure context.
      expect(pending, kIsWeb ? isNotNull : isNull);
      if (pending != null) {
        expect(await pending, sha256.convert(view).toString());
      }
    },
  );

  test(
    'async archive keeps sync validation for large notebook and asset',
    () async {
      final data = Uint8List.fromList(List.generate(70000, (i) => i % 251));
      final snapshot = LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'note',
            title: 'large',
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  NoteObject(
                    id: 'text',
                    type: ObjectType.text,
                    text: 'x' * 70000,
                  ),
                  NoteObject(
                    id: 'image',
                    type: ObjectType.image,
                    assetId: 'asset',
                  ),
                ],
              ),
            ],
          ),
        ],
        folders: [],
        settings: {},
        assets: {
          'asset': AssetRecord(
            id: 'asset',
            filename: 'synthetic',
            mimeType: 'application/octet-stream',
            size: data.length,
            sha256: sha256.convert(data).toString(),
          ),
        },
        assetBytes: {'asset': data},
      );
      const codec = SafeArchiveCodec();
      final bytes = codec.encode(snapshot, backup: false);
      final decoded = await decodeArchiveAsync(bytes, expectBackup: false);
      expect(
        decoded.snapshot.notebooks.single.toJson(),
        codec.decode(bytes).snapshot.notebooks.single.toJson(),
      );
      expect(decoded.snapshot.assetBytes['asset'], orderedEquals(data));

      final invalid = <Uint8List>[
        _rewrite(bytes, (files) => files['assets/asset']![123] ^= 1),
        _rewrite(bytes, (files) {
          final manifest =
              jsonDecode(utf8.decode(files['manifest.json']!)) as Map;
          manifest['files']['notebooks/note.json']['sha256'] = '0' * 64;
          files['manifest.json'] = Uint8List.fromList(
            utf8.encode(jsonEncode(manifest)),
          );
        }),
        _rewrite(bytes, (files) {
          final library =
              jsonDecode(utf8.decode(files['library.json']!)) as Map;
          library['assets'][0]['sha256'] = '0' * 64;
          files['library.json'] = Uint8List.fromList(
            utf8.encode(jsonEncode(library)),
          );
          final manifest =
              jsonDecode(utf8.decode(files['manifest.json']!)) as Map;
          manifest['files']['library.json'] = {
            'size': files['library.json']!.length,
            'sha256': sha256.convert(files['library.json']!).toString(),
          };
          files['manifest.json'] = Uint8List.fromList(
            utf8.encode(jsonEncode(manifest)),
          );
        }),
        bytes.sublist(0, bytes.length - 5),
      ];
      for (final bad in invalid) {
        expect(() => codec.decode(bad), throwsFormatException);
        await expectLater(decodeArchiveAsync(bad), throwsFormatException);
      }
      await expectLater(
        decodeArchiveAsync(bytes, expectBackup: true),
        throwsFormatException,
      );
    },
  );
}

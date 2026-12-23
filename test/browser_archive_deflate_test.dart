@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/archive_deflate_web.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:web/web.dart' as web;

LibrarySnapshot fixture({bool invalidDigest = false, bool repetitive = false}) {
  final bytes = repetitive
      ? Uint8List(2 * 1024 * 1024)
      : Uint8List.fromList(List.generate(80000, (i) => i % 251));
  return LibrarySnapshot(
    notebooks: [
      Notebook(
        id: 'note',
        title: 'large',
        pages: [
          NotePage(
            id: 'page',
            objects: [
              NoteObject(id: 'text', type: ObjectType.text, text: 'x' * 100000),
              NoteObject(id: 'image', type: ObjectType.image, assetId: 'asset'),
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
        size: bytes.length,
        sha256: invalidDigest ? '0' * 64 : sha256.convert(bytes).toString(),
      ),
    },
    assetBytes: {'asset': bytes},
  );
}

void main() {
  test('native raw deflate uses the exact offset view', () async {
    expect(startArchiveDeflate(Uint8List(100)), isNull);
    final padded = Uint8List.fromList(List.generate(100007, (i) => i % 251));
    final view = Uint8List.sublistView(padded, 3, 100003);
    final compressed = await startArchiveDeflate(view)!;
    expect(
      ZLibDecoder().decodeBytes(compressed, raw: true),
      orderedEquals(view),
    );
  });
  test('unavailable worker preserves a large offset view', () async {
    final key = 'Worker'.toJS;
    final saved = web.window.getProperty<JSAny?>(key);
    try {
      web.window.setProperty(key, null);
      final padded = Uint8List.fromList(List.generate(550017, (i) => i % 251));
      final view = Uint8List.sublistView(padded, 11, 550007);
      final compressed = await startArchiveDeflate(view)!;
      expect(ZLibDecoder().decodeBytes(compressed, raw: true), view);
    } finally {
      web.window.setProperty(key, saved);
    }
  });
  test(
    'async ZIP preserves files, store-only ratio safety and sync import',
    () async {
      final snapshot = fixture();
      final bytes = await encodeArchiveAsync(snapshot, backup: true);
      final decoded = const SafeArchiveCodec().decode(
        bytes,
        expectBackup: true,
      );
      expect(
        decoded.snapshot.notebooks.single.toJson(),
        snapshot.notebooks.single.toJson(),
      );
      expect(
        decoded.snapshot.assetBytes['asset'],
        orderedEquals(snapshot.assetBytes['asset']!),
      );
      expect(
        await decodeArchiveAsync(bytes, expectBackup: true),
        isA<DecodedNoteArchive>(),
      );
      await expectLater(
        encodeArchiveAsync(fixture(invalidDigest: true), backup: true),
        throwsFormatException,
      );
    },
  );
  test('over-compressed asset is stored and unchanged on readback', () async {
    final snapshot = fixture(repetitive: true);
    final bytes = await encodeArchiveAsync(snapshot, backup: true);
    final zip = ZipDecoder().decodeBytes(bytes, verify: true);
    expect(zip.findFile('assets/asset')!.compression, CompressionType.none);
    final decoded = await decodeArchiveAsync(bytes, expectBackup: true);
    expect(
      decoded.snapshot.assetBytes['asset'],
      orderedEquals(snapshot.assetBytes['asset']!),
    );
  });
  test(
    'missing WebCrypto retains export; rejected digest fails closed',
    () async {
      final subtle = web.window.crypto.subtle;
      final key = 'digest'.toJS;
      final saved = subtle.getProperty<JSAny?>(key);
      try {
        subtle.setProperty(key, null);
        final snapshot = fixture();
        final bytes = await encodeArchiveAsync(snapshot, backup: true);
        expect(
          const SafeArchiveCodec().decode(bytes).snapshot.assetBytes['asset'],
          orderedEquals(snapshot.assetBytes['asset']!),
        );
        subtle.setProperty(
          key,
          ((JSAny? algorithm, JSAny? data) => Future<JSAny?>.error(
            StateError('synthetic digest failure'),
          ).toJS).toJS,
        );
        await expectLater(
          encodeArchiveAsync(snapshot, backup: true),
          throwsA(anything),
        );
      } finally {
        subtle.setProperty(key, saved);
      }
    },
  );
  test(
    'missing browser compressor retains safe Dart export and readback',
    () async {
      final key = 'CompressionStream'.toJS;
      final saved = web.window.getProperty<JSAny?>(key);
      try {
        web.window.setProperty(key, null);
        expect(startArchiveDeflate(Uint8List(100000)), isNull);
        final snapshot = fixture();
        final bytes = await encodeArchiveAsync(snapshot, backup: false);
        final decoded = const SafeArchiveCodec().decode(
          bytes,
          expectBackup: false,
        );
        expect(
          decoded.snapshot.notebooks.single.toJson(),
          snapshot.notebooks.single.toJson(),
        );
        expect(
          decoded.snapshot.assetBytes['asset'],
          orderedEquals(snapshot.assetBytes['asset']!),
        );
      } finally {
        web.window.setProperty(key, saved);
      }
    },
  );
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/page_blocks.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

Uint8List _catalog(String ref) => encodeJson({
  'version': PageBlockStore.physicalVersion,
  'format': PageBlockStore.format,
  'catalog': {'version': 1, 'notebooks': [], 'assets': []},
  'pages': <String, String>{},
  'media': {'asset/original': ref},
});

Future<Directory> _fixture() async {
  final parent = await Directory(
    'build/tool-temp/verification/asset-verified-read',
  ).create(recursive: true);
  return parent.createTemp('native-');
}

Map<String, dynamic> _logicalCatalog(AssetRecord asset) => {
  'version': 1,
  'notebooks': [],
  'folders': [],
  'assets': [asset.toJson()],
};

AssetRecord _asset(String hash, int size) => AssetRecord(
  id: 'original',
  filename: 'original.bin',
  mimeType: 'application/octet-stream',
  size: size,
  sha256: hash,
);

void main() {
  test(
    'repository native mapped media returns independently owned buffers',
    () async {
      final raw = await FileKeyValueStore.open(await _fixture());
      final bytes = Uint8List.fromList(
        List.generate(128 * 1024, (i) => i % 251),
      );
      final asset = _asset(await contentDigest(bytes), bytes.length);
      final ref = '${PageBlockCodec.prefix}asset/${asset.sha256}';
      final physical = decodeJsonMap(_catalog(ref));
      physical['catalog'] = _logicalCatalog(asset);
      await raw.commit({'catalog': encodeJson(physical), ref: bytes});
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(raw),
      );
      final first = (await repo.readAsset(asset.id))!;
      expect(first, bytes);
      first[0] ^= 1;
      expect(await repo.readAsset(asset.id), bytes);
      expect(await repo.readAsset('absent'), isNull);
      await File('${raw.directory.path}/blobs/${asset.sha256}')
          .writeAsBytes(first);
      await expectLater(repo.readAsset(asset.id), throwsFormatException);
      await repo.close();
    },
  );

  for (final wrongSize in [false, true]) {
    test(
      'repository mapped media rejects ${wrongSize ? 'wrong size' : 'metadata-to-mapping mismatch'}',
      () async {
        final raw = await FileKeyValueStore.open(await _fixture());
        final bytes = Uint8List.fromList([1, 2, 3]);
        final hash = await contentDigest(bytes);
        final asset = _asset(wrongSize ? hash : 'a' * 64, wrongSize ? 4 : 3);
        final ref = '${PageBlockCodec.prefix}asset/$hash';
        final physical = decodeJsonMap(_catalog(ref));
        physical['catalog'] = _logicalCatalog(asset);
        await raw.commit({'catalog': encodeJson(physical), ref: bytes});
        final repo = await LibraryRepository.open(
          store: await PageBlockStore.open(raw),
        );
        await expectLater(repo.readAsset(asset.id), throwsFormatException);
        await repo.close();
      },
    );
  }

  for (final pageStore in [false, true]) {
    test(
      'repository ${pageStore ? 'legacy page-store' : 'plain backend'} media retains full validation',
      () async {
        final raw = MemoryKeyValueStore();
        final bytes = Uint8List.fromList([1, 2, 3]);
        final asset = _asset(await contentDigest(bytes), bytes.length);
        await raw.commit({
          'catalog': encodeJson(_logicalCatalog(asset)),
          'asset/${asset.id}': bytes,
        });
        final repo = await LibraryRepository.open(
          store: pageStore ? await PageBlockStore.open(raw) : raw,
        );
        final first = (await repo.readAsset(asset.id))!;
        first[0] ^= 1;
        expect(await repo.readAsset(asset.id), bytes);
        raw.records['asset/${asset.id}'] = Uint8List.fromList([3, 2, 1]);
        await expectLater(repo.readAsset(asset.id), throwsFormatException);
        raw.records['asset/${asset.id}'] = Uint8List.fromList([1, 2]);
        await expectLater(repo.readAsset(asset.id), throwsFormatException);
        raw.records.remove('asset/${asset.id}');
        await expectLater(repo.readAsset(asset.id), throwsFormatException);
        await repo.close();
      },
    );
  }

  test(
    'native media reads authenticate content and return owned bytes',
    () async {
      final raw = await FileKeyValueStore.open(await _fixture());
      final bytes = Uint8List.fromList(
        List.generate(128 * 1024, (i) => i % 251),
      );
      final ref = '${PageBlockCodec.prefix}asset/${await contentDigest(bytes)}';
      await raw.commit({'catalog': _catalog(ref), ref: bytes});
      final store = await PageBlockStore.open(raw);
      final first = (await store.read('asset/original'))!;
      expect(first, bytes);
      first[0] ^= 1;
      expect(await store.read('asset/original'), bytes);
      expect(
        await raw.readVerifiedDigest(
          '${PageBlockCodec.prefix}asset/${'a' * 64}',
        ),
        isNull,
      );
      await store.close();
    },
  );

  test('native verified reads reject valid physical bytes mapped to wrong key', () async {
    final raw = await FileKeyValueStore.open(await _fixture());
    final ref = '${PageBlockCodec.prefix}asset/${'a' * 64}';
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    await raw.commit({'catalog': _catalog(ref), ref: bytes});
    // Ordinary KV keys remain arbitrary; only the opt-in read checks the name.
    expect(await raw.read(ref), bytes);
    await expectLater(raw.readVerifiedDigest(ref), throwsFormatException);
    final store = await PageBlockStore.open(raw);
    await expectLater(store.read('asset/original'), throwsFormatException);
    await store.close();
  });

  for (final missing in [false, true]) {
    test(
      'native media rejects ${missing ? 'missing' : 'same-length damaged'} content and permits repair',
      () async {
        final dir = await _fixture();
        final raw = await FileKeyValueStore.open(dir);
        final bytes = Uint8List.fromList([1, 2, 3, 4]);
        final hash = await contentDigest(bytes);
        final ref = '${PageBlockCodec.prefix}asset/$hash';
        await raw.commit({'catalog': _catalog(ref), ref: bytes});
        final store = await PageBlockStore.open(raw);
        final blob = File('${dir.path}/blobs/$hash');
        if (missing) {
          await blob.delete();
        } else {
          await blob.writeAsBytes([4, 3, 2, 1]);
        }
        await expectLater(store.read('asset/original'), throwsFormatException);
        await raw.commit({ref: bytes});
        expect(await store.read('asset/original'), bytes);
        await store.close();
        final reopened = await PageBlockStore.open(
          await FileKeyValueStore.open(dir),
        );
        expect(await reopened.read('asset/original'), bytes);
        await reopened.close();
      },
    );
  }

  test(
    'backends without verified capability still check the media digest',
    () async {
      final raw = MemoryKeyValueStore();
      final bytes = Uint8List.fromList([9, 8, 7]);
      final ref = '${PageBlockCodec.prefix}asset/${await contentDigest(bytes)}';
      await raw.commit({'catalog': _catalog(ref), ref: bytes});
      final store = await PageBlockStore.open(raw);
      expect(await store.read('asset/original'), bytes);
      raw.records[ref] = Uint8List.fromList([7, 8, 9]);
      await expectLater(store.read('asset/original'), throwsFormatException);
      raw.records.remove(ref);
      await expectLater(store.read('asset/original'), throwsFormatException);
      await store.close();
    },
  );

  test('native media remains readable through prior-index recovery', () async {
    final dir = await _fixture();
    final raw = await FileKeyValueStore.open(dir);
    final bytes = Uint8List.fromList([5, 6, 7]);
    final ref = '${PageBlockCodec.prefix}asset/${await contentDigest(bytes)}';
    await raw.commit({'catalog': _catalog(ref), ref: bytes});
    await raw.commit({'marker': Uint8List(1)});
    await raw.close();
    await File('${dir.path}/index.json').writeAsString('{broken');
    final reopened = await PageBlockStore.open(
      await FileKeyValueStore.open(dir),
    );
    expect(reopened.recoveryWarning, isNotNull);
    expect(await reopened.read('asset/original'), bytes);
    await reopened.close();
  });
}

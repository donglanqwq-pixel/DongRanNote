import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'snapshot display decodes historical bytes without current asset aliases',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final source = img.Image(width: 2, height: 3);
      img.fill(source, color: img.ColorRgb8(180, 110, 60));
      final bytes = Uint8List.fromList(img.encodePng(source));
      final requests = <String>[];
      final media = MediaService(
        repo,
        readOriginal: (id) async {
          requests.add(id);
          return bytes;
        },
      );
      try {
        final decoded = await media.loadImage('historical-only');
        expect(decoded.width, 2);
        expect(decoded.height, 3);
        expect(requests, ['historical-only']);
        expect(repo.assets, isEmpty);
        expect(repo.catalogEntries, isEmpty);
      } finally {
        media.dispose();
        await repo.close();
      }
    },
  );

  test(
    'missing historical resource never falls through to a current alias',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final asset = await repo.putAsset(
        Uint8List.fromList([1, 2]),
        filename: 'current.png',
        mimeType: 'image/png',
      );
      final media = MediaService(repo, readOriginal: (_) async => null);
      try {
        await expectLater(media.bytes(asset.id), throwsFormatException);
      } finally {
        media.dispose();
        await repo.close();
      }
    },
  );
}

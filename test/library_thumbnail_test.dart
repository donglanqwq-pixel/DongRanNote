import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'thumbnail retains all 30 images independently of the editor LRU',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final objects = <NoteObject>[];
      for (var i = 0; i < 30; i++) {
        final bitmap = img.Image(width: 4, height: 4);
        img.fill(bitmap, color: img.ColorRgb8(7 * i, 255 - 6 * i, 50 + 5 * i));
        final asset = await repo.putAsset(
          Uint8List.fromList(img.encodePng(bitmap)),
          filename: 'tile-$i.png',
          mimeType: 'image/png',
        );
        objects.add(
          NoteObject(
            id: 'image_$i',
            type: ObjectType.image,
            position: Offset((i % 6) * 20, (i ~/ 6) * 20),
            width: 20,
            height: 20,
            assetId: asset.id,
          ),
        );
      }
      final page = NotePage(
        id: 'thumbnail_page',
        width: 120,
        height: 100,
        objects: objects,
      );
      final media = MediaService(repo);
      media.pinPage(page);
      final originalPins = media.pinnedKeys;
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 120,
            height: 100,
            child: PageThumbnail(page: page, media: media),
          ),
        ),
      );
      final imageFinder = find.byKey(
        const ValueKey('thumbnail-thumbnail_page'),
      );
      for (var i = 0; i < 300 && imageFinder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(imageFinder, findsOneWidget);
      final provider = tester.widget<Image>(imageFinder).image as MemoryImage;
      final raster = img.decodePng(provider.bytes)!;
      for (var i = 0; i < 30; i++) {
        final pixel = raster.getPixel((i % 6) * 20 + 10, (i ~/ 6) * 20 + 10);
        expect(pixel.r, closeTo(7 * i, 1), reason: 'image $i red channel');
        expect(
          pixel.g,
          closeTo(255 - 6 * i, 1),
          reason: 'image $i green channel',
        );
        expect(
          pixel.b,
          closeTo(50 + 5 * i, 1),
          reason: 'image $i blue channel',
        );
      }
      expect(media.pinnedKeys, originalPins);
      expect(media.cachedImageCount, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      media.dispose();
      expect(tester.takeException(), isNull);
    },
  );
}

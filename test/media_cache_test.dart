import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LibraryRepository repository;
  late MediaService media;
  setUp(() async {
    repository = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repository, pixelBudget: 128 * 1024);
  });
  tearDown(() async {
    media.dispose();
    await repository.close();
  });

  Future<List<NoteObject>> pictures(int count) async {
    final objects = <NoteObject>[];
    for (var i = 0; i < count; i++) {
      final image = img.Image(width: 64, height: 64);
      image.setPixelRgb(0, 0, i + 1, 90, 40);
      objects.add(
        await media.importImage(img.encodePng(image), 'image_$i.png'),
      );
    }
    return objects;
  }

  test(
    '40 distinct active-page images remain visible within fixed pixel budget',
    () async {
      final objects = await pictures(42);
      final page = NotePage(
        id: 'dense_page',
        objects: objects.take(40).toList(),
      );
      await media.preparePage(page);
      expect(media.pinnedKeys.length, 40);
      expect(media.cachedImageCount, 40);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      for (final object in page.objects) {
        final image = media.image(object.assetId!);
        expect(image, isNotNull);
        expect(image!.width, lessThan(64));
      }
      // Transient thumbnails must not evict any current-page image.
      await media.loadImage(objects[40].assetId!);
      await media.loadImage(objects[41].assetId!);
      for (final object in page.objects) {
        expect(media.image(object.assetId!), isNotNull);
      }
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      expect(media.cachedImageCount, lessThanOrEqualTo(41));
    },
  );

  test(
    'page switches unpin stale images and allow resolution to increase',
    () async {
      final objects = await pictures(40);
      final dense = NotePage(id: 'dense', objects: objects);
      await media.preparePage(dense);
      final lowWidth = media.image(objects.first.assetId!)!.width;
      final focused = NotePage(id: 'focused', objects: [objects.first]);
      await media.preparePage(focused);
      expect(media.pinnedKeys.length, 1);
      expect(media.image(objects.first.assetId!)!.width, greaterThan(lowWidth));
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      media.unpinPage('wrong_page');
      expect(media.pinnedKeys.length, 1);
      media.unpinPage('focused');
      expect(media.pinnedKeys, isEmpty);
      expect(
        media.cachedImageCount,
        lessThanOrEqualTo(MediaService.maxCacheEntries),
      );
    },
  );

  test(
    'concurrent requests share complete cached result and originals survive',
    () async {
      final object = (await pictures(1)).single;
      final original = await media.bytes(object.assetId!);
      final images = await Future.wait(
        List.generate(8, (_) => media.loadImage(object.assetId!)),
      );
      expect(images.every((image) => identical(image, images.first)), true);
      expect(media.cachedImageCount, 1);
      expect(await media.bytes(object.assetId!), original);
    },
  );

  test(
    'continuous visible pages share pinned resources and one cache budget',
    () async {
      final objects = await pictures(30);
      final pages = [
        NotePage(id: 'a', objects: objects.take(20).toList()),
        NotePage(id: 'b', objects: objects.skip(10).toList()),
      ];
      await media.preparePages(pages);
      expect(media.pinnedKeys, hasLength(30));
      expect(media.cachedImageCount, 30);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      for (final object in objects) {
        expect(media.image(object.assetId!), isNotNull);
      }
      await media.preparePages([pages.last]);
      expect(media.pinnedKeys, hasLength(20));
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
    },
  );

  test(
    'viewport image demand upgrades without clearing the current preview',
    () async {
      media.dispose();
      media = MediaService(repository, pixelBudget: 8 * 1024 * 1024);
      final object = await media.importImage(
        img.encodePng(img.Image(width: 1024, height: 512)),
        'detail.png',
      );
      final id = object.assetId!;
      final page = NotePage(id: 'detail', objects: [object]);
      final original = await media.bytes(id);
      await media.preparePages(
        [page],
        imageDemandsByAsset: {id: (width: 200.0, height: 100.0)},
      );
      final low = media.image(id)!;
      expect(low.width, 256);
      media.pinPages(
        [page],
        imageDemandsByAsset: {id: (width: 1000.0, height: 500.0)},
      );
      expect(identical(media.image(id), low), true);
      await media.loadImage(id);
      expect(media.image(id)!.width, 1024);
      expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
      expect(await media.bytes(id), original);
    },
  );

  test('a higher demand arriving during pending decode is not lost', () async {
    media.dispose();
    media = MediaService(repository, pixelBudget: 8 * 1024 * 1024);
    final object = await media.importImage(
      img.encodePng(img.Image(width: 1024, height: 512)),
      'pending.png',
    );
    final id = object.assetId!;
    final page = NotePage(id: 'pending', objects: [object]);
    media.pinPages(
      [page],
      imageDemandsByAsset: {id: (width: 200.0, height: 100.0)},
    );
    final first = media.loadImage(id);
    media.pinPages(
      [page],
      imageDemandsByAsset: {id: (width: 1000.0, height: 500.0)},
    );
    final second = media.loadImage(id);
    await Future.wait([first, second]);
    expect(media.image(id)!.width, 1024);
    expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
  });

  test(
    'queued display upgrade is skipped once its asset leaves the viewport',
    () async {
      media.dispose();
      media = MediaService(repository, pixelBudget: 8 * 1024 * 1024);
      final object = await media.importImage(
        img.encodePng(img.Image(width: 1024, height: 512)),
        'leaving.png',
      );
      final id = object.assetId!;
      final page = NotePage(id: 'leaving', objects: [object]);
      await media.preparePages(
        [page],
        imageDemandsByAsset: {id: (width: 200.0, height: 100.0)},
      );
      final before = media.image(id)!;
      final upgrade = media.preparePages(
        [page],
        imageDemandsByAsset: {id: (width: 1000.0, height: 500.0)},
      );
      await media.preparePages([page], imageDemandsByAsset: {});
      await upgrade;
      expect(media.image(id)!.width, before.width);
      expect(media.image(id)!.width, 256);
      expect(media.errors, isEmpty);
      expect(media.pinnedKeys, isEmpty);
    },
  );

  test(
    'decoded display image is discarded if it leaves before cache commit',
    () async {
      media.dispose();
      final decoded = Completer<void>();
      final resume = Completer<void>();
      media = MediaService(
        repository,
        pixelBudget: 8 * 1024 * 1024,
        beforeCacheCommitForTesting: () async {
          decoded.complete();
          await resume.future;
        },
      );
      final object = await media.importImage(
        img.encodePng(img.Image(width: 512, height: 256)),
        'late.png',
      );
      final id = object.assetId!;
      final page = NotePage(id: 'late', objects: [object]);
      final preparation = media.preparePages(
        [page],
        imageDemandsByAsset: {id: (width: 500.0, height: 250.0)},
      );
      await decoded.future;
      media.pinPages([page], imageDemandsByAsset: {});
      resume.complete();
      await preparation;
      expect(media.image(id), isNull);
      expect(media.cachedPixelBytes, 0);
      expect(media.errors, isEmpty);
    },
  );

  test('only visible image assets consume the pinned resource share', () async {
    final objects = await pictures(40);
    final id = objects.first.assetId!;
    final page = NotePage(id: 'offscreen', objects: objects);
    await media.preparePages(
      [page],
      imageDemandsByAsset: {id: (width: 64.0, height: 64.0)},
    );
    expect(media.pinnedKeys, {media.imageKey(id)});
    expect(media.cachedImageCount, 1);
    expect(media.image(id)!.width, 64);
  });

  test('bad image crop is rejected before adding a repository asset', () async {
    final image = img.Image(width: 16, height: 16);
    await expectLater(
      media.importImage(
        img.encodePng(image),
        'image.png',
        crop: const Rect.fromLTWH(-.1, 0, 1, 1),
      ),
      throwsFormatException,
    );
    expect(repository.assets, isEmpty);
  });
}

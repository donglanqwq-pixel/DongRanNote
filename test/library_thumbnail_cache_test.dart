import 'dart:async';
import 'dart:typed_data';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

class _CountingStore extends MemoryKeyValueStore {
  int assetReads = 0;
  bool failNextAsset = false;
  Completer<void>? gateNextAssetRead;
  @override
  Future<Uint8List?> read(String key) async {
    if (key.startsWith('asset/')) {
      assetReads++;
      final gate = gateNextAssetRead;
      gateNextAssetRead = null;
      if (gate != null) await gate.future;
      if (failNextAsset) {
        failNextAsset = false;
        throw StateError('temporary asset read failure');
      }
    }
    return super.read(key);
  }
}

Future<NotePage> imagePage(LibraryRepository repo) async {
  final bitmap = img.Image(width: 8, height: 8);
  img.fill(bitmap, color: img.ColorRgb8(220, 30, 40));
  final asset = await repo.putAsset(
    Uint8List.fromList(img.encodePng(bitmap)),
    filename: 'red.png',
    mimeType: 'image/png',
  );
  return NotePage(
    id: 'cover',
    width: 64,
    height: 64,
    objects: [
      NoteObject(
        id: 'image',
        type: ObjectType.image,
        assetId: asset.id,
        width: 32,
        height: 32,
      ),
    ],
  );
}

Widget host(
  NotePage page,
  MediaService media, {
  VoidCallback? ready,
  bool libraryCover = false,
}) => MaterialApp(
  home: Center(
    child: SizedBox(
      width: 64,
      height: 64,
      child: PageThumbnail(
        page: page,
        media: media,
        onPaintReady: ready,
        libraryCover: libraryCover,
      ),
    ),
  ),
);

Future<Uint8List> pixels(WidgetTester tester, NotePage page) async {
  final finder = find.byKey(ValueKey('thumbnail-${page.id}'));
  for (var i = 0; i < 300 && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.pump();
  }
  expect(finder, findsOneWidget);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 5)),
  );
  await tester.pumpAndSettle();
  return (tester.widget<Image>(finder).image as MemoryImage).bytes;
}

void main() {
  {
    testWidgets('decoded cover fades as one complete image', (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      final media = MediaService(repo);
      final gate = Completer<void>();
      store.gateNextAssetRead = gate;
      var paints = 0;
      await tester.pumpWidget(
        host(page, media, libraryCover: true, ready: () => paints++),
      );
      final image = find.byKey(ValueKey('thumbnail-${page.id}'));
      expect(image, findsNothing);
      expect(find.byIcon(LucideIcons.fileText), findsNothing);
      expect(paints, 0);
      gate.complete();
      final opacity = find.descendant(
        of: image,
        matching: find.byType(Opacity),
      );
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
        if (image.evaluate().isNotEmpty && tester.binding.hasScheduledFrame) {
          break;
        }
      }
      expect(image, findsOneWidget);
      {
        expect(paints, 0);
        await tester.pump(const Duration(milliseconds: 45));
        expect(find.byIcon(LucideIcons.fileText), findsNothing);
        expect(
          tester
              .widgetList<Opacity>(opacity)
              .any((entry) => entry.opacity > 0 && entry.opacity < 1),
          isTrue,
        );
      }
      await tester.pumpAndSettle();
      expect(paints, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      await repo.close();
    });
  }
  testWidgets('library ink covers reuse raster bytes on remount', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final page = NotePage(
      id: 'handwriting',
      objects: [
        NoteObject(
          id: 'stroke',
          type: ObjectType.ink,
          position: const Offset(30, 30),
          points: const [InkPoint(0, 20), InkPoint(10, 10), InkPoint(20, 20)],
        ),
      ],
    );
    await tester.pumpWidget(host(page, media, libraryCover: true));
    final cold = await pixels(tester, page);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host(page, media, libraryCover: true));
    final cached = tester.widget<Image>(
      find.byKey(const ValueKey('thumbnail-handwriting')),
    );
    expect(identical((cached.image as MemoryImage).bytes, cold), isTrue);
    final changed = page.copyWith(
      objects: [page.objects.single.copyWith(color: 0xff0055aa)],
    );
    await tester.pumpWidget(host(changed, media, libraryCover: true));
    final refreshed = await pixels(tester, changed);
    expect(identical(refreshed, cold), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    media.dispose();
    await repo.close();
  });

  testWidgets(
    'remount and MediaService replacement reuse flattened PNG and readiness',
    (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      final media = MediaService(repo);
      final cold = Stopwatch()..start();
      await tester.pumpWidget(host(page, media));
      final first = await pixels(tester, page);
      cold.stop();
      expect(store.assetReads, 1);
      final warm = Stopwatch()..start();
      var ready = 0;
      for (var i = 0; i < 10; i++) {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(host(page, media, ready: () => ready++));
        expect(identical(await pixels(tester, page), first), isTrue);
      }
      final replacement = MediaService(repo);
      await tester.pumpWidget(host(page, replacement));
      expect(identical(await pixels(tester, page), first), isTrue);
      warm.stop();
      expect(
        store.assetReads,
        1,
        reason: 'warm covers must skip rendering/encoding',
      );
      expect(ready, greaterThan(0));
      // ignore: avoid_print
      print(
        'thumbnail: cold=${cold.elapsedMicroseconds}us; '
        '11 warm displays=${warm.elapsedMicroseconds}us; source reads=1; PNG identities=1',
      );
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      replacement.dispose();
      await repo.close();
    },
  );

  testWidgets(
    'same ID edited page and another repository cannot reuse stale pixels',
    (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      final media = MediaService(repo);
      await tester.pumpWidget(host(page, media));
      final first = await pixels(tester, page);
      final edited = page.copyWith(
        background: const PageBackground(color: 0xff112233),
      );
      await tester.pumpWidget(host(edited, media));
      final changed = await pixels(tester, edited);
      expect(identical(changed, first), isFalse);
      final pixel = img.decodePng(changed)!.getPixel(60, 60);
      expect([pixel.r, pixel.g, pixel.b], [17, 34, 51]);
      expect(store.assetReads, 2);
      final otherStore = _CountingStore();
      final other = await LibraryRepository.open(store: otherStore);
      await imagePage(other);
      final otherMedia = MediaService(other);
      await tester.pumpWidget(host(page, otherMedia));
      expect(identical(await pixels(tester, page), first), isFalse);
      expect(otherStore.assetReads, 1);
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      otherMedia.dispose();
      await repo.close();
      await other.close();
    },
  );

  testWidgets(
    'simultaneous consumers share generation and failure remains retryable',
    (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      final media = MediaService(repo);
      store.failNextAsset = true;
      await tester.pumpWidget(host(page, media));
      for (
        var i = 0;
        i < 200 && find.byTooltip('重试缩略图').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
      }
      expect(find.byTooltip('重试缩略图'), findsOneWidget);
      await tester.tap(find.byTooltip('重试缩略图'));
      await pixels(tester, page);
      expect(store.assetReads, 2);
      final fresh = page.copyWith(label: 'new identity');
      await tester.pumpWidget(
        MaterialApp(
          home: Row(
            children: [
              SizedBox(
                width: 64,
                height: 64,
                child: PageThumbnail(page: fresh, media: media),
              ),
              SizedBox(
                width: 64,
                height: 64,
                child: PageThumbnail(page: fresh, media: media),
              ),
            ],
          ),
        ),
      );
      for (
        var i = 0;
        i < 300 && find.byType(Image).evaluate().length != 2;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
      }
      final covers = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(covers, hasLength(2));
      expect(
        identical(
          (covers[0].image as MemoryImage).bytes,
          (covers[1].image as MemoryImage).bytes,
        ),
        isTrue,
      );
      expect(store.assetReads, 3);
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      await repo.close();
    },
  );

  testWidgets('LRU evicts old covers without clearing visible pixels', (
    tester,
  ) async {
    final store = _CountingStore();
    final repo = await LibraryRepository.open(store: store);
    final page = await imagePage(repo);
    final media = MediaService(repo);
    await tester.pumpWidget(host(page, media));
    final first = await pixels(tester, page);
    for (var i = 0; i < 25; i++) {
      final next = page.copyWith(id: 'page-$i');
      await tester.pumpWidget(
        MaterialApp(
          home: Row(
            children: [
              SizedBox(
                width: 64,
                height: 64,
                child: PageThumbnail(page: page, media: media),
              ),
              SizedBox(
                width: 64,
                height: 64,
                child: PageThumbnail(page: next, media: media),
              ),
            ],
          ),
        ),
      );
      await pixels(tester, next);
      final visible = tester.widget<Image>(
        find.byKey(const ValueKey('thumbnail-cover')),
      );
      expect(identical((visible.image as MemoryImage).bytes, first), isTrue);
    }
    expect(store.assetReads, 26);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host(page, media));
    final rebuilt = await pixels(tester, page);
    expect(store.assetReads, 27);
    expect(identical(rebuilt, first), isFalse);
    expect(rebuilt, first);
    await tester.pumpWidget(const SizedBox());
    media.dispose();
    await repo.close();
  });

  testWidgets(
    'PDF covers reuse PNG while brightness changes rasterize fresh content',
    (tester) async {
      final cache = Directory('build/test_thumbnail_pdf_cache');
      await tester.runAsync(() => cache.create(recursive: true));
      Pdfrx.cacheDirectoryPath = cache.absolute.path;
      for (final path in [
        'build/native_assets/windows/pdfium.dll',
        'build/native_assets/linux/libpdfium.so',
        'build/native_assets/macos/libpdfium.dylib',
      ]) {
        if (File(path).existsSync()) {
          Pdfrx.pdfiumModulePath = File(path).absolute.path;
          break;
        }
      }
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final media = MediaService(repo);
      final data = (await tester.runAsync(() async {
        await media.initializePdf();
        final document = pdf.PdfDocument();
        final canvas = pdf.PdfPage(
          document,
          pageFormat: const pdf.PdfPageFormat(64, 64, marginAll: 0),
        ).getGraphics();
        canvas.setFillColor(pdf.PdfColors.white);
        canvas.drawRect(0, 0, 64, 64);
        canvas.fillPath();
        return document.save();
      }))!;
      final asset = await repo.putAsset(
        data,
        filename: 'white.pdf',
        mimeType: 'application/pdf',
      );
      final page = NotePage(
        id: 'pdf-cover',
        width: 64,
        height: 64,
        background: PageBackground(kind: BackgroundKind.pdf, assetId: asset.id),
      );
      final reads = store.assetReads;
      final cold = Stopwatch()..start();
      await tester.pumpWidget(host(page, media));
      final first = await pixels(tester, page);
      cold.stop();
      final renderReads = store.assetReads - reads;
      expect(renderReads, 1);
      final warm = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(host(page, media));
        expect(identical(await pixels(tester, page), first), isTrue);
      }
      warm.stop();
      expect(store.assetReads - reads, renderReads);
      final dark = page.copyWith(
        background: page.background.copyWith(pdfBrightnessInverted: true),
      );
      await tester.pumpWidget(host(dark, media));
      final changed = await pixels(tester, dark);
      expect(identical(changed, first), isFalse);
      expect(img.decodePng(first)!.getPixel(32, 32).r, 255);
      expect(img.decodePng(changed)!.getPixel(32, 32).r, 0);
      expect(store.assetReads - reads, 2);
      // ignore: avoid_print
      print(
        'PDF thumbnail: cold=${cold.elapsedMicroseconds}us; '
        '10 warm displays=${warm.elapsedMicroseconds}us; initial source reads=$renderReads',
      );
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      await tester.runAsync(repo.close);
    },
  );

  testWidgets(
    'restore during rasterization never publishes old bytes before widget update',
    (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      await tester.runAsync(
        () => repo.saveNotebook(
          Notebook(id: 'book', title: 'book', pages: [page]),
        ),
      );
      final backup = (await tester.runAsync(repo.exportBackup))!;
      final media = MediaService(repo);
      final gate = Completer<void>();
      store.gateNextAssetRead = gate;
      // Reusing this exact widget keeps its element mounted without invoking
      // didUpdateWidget when the sentinel is added after restoration.
      final held = SizedBox(
        width: 64,
        height: 64,
        child: PageThumbnail(page: page, media: media),
      );
      Widget scene([NotePage? sentinel]) => MaterialApp(
        home: Row(
          children: [
            held,
            if (sentinel != null)
              SizedBox(
                width: 64,
                height: 64,
                child: PageThumbnail(page: sentinel, media: media),
              ),
          ],
        ),
      );
      await tester.pumpWidget(scene());
      expect(store.gateNextAssetRead, isNull);
      expect(find.byKey(const ValueKey('thumbnail-cover')), findsNothing);
      final epoch = repo.restoreEpoch;
      await tester.runAsync(() => repo.restoreBackup(backup, replace: true));
      expect(repo.restoreEpoch, epoch + 1);
      gate.complete();
      final sentinel = page.copyWith(id: 'after-restore');
      await tester.pumpWidget(scene(sentinel));
      // The serial queue must finish the old job before the sentinel can paint.
      await pixels(tester, sentinel);
      expect(find.byKey(const ValueKey('thumbnail-cover')), findsNothing);
      await tester.pumpWidget(host(page, media));
      await pixels(tester, page);
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      await tester.runAsync(repo.close);
    },
  );

  testWidgets(
    'replacement restore invalidates same immutable page even in mounted state',
    (tester) async {
      final store = _CountingStore();
      final repo = await LibraryRepository.open(store: store);
      final page = await imagePage(repo);
      await tester.runAsync(
        () => repo.saveNotebook(
          Notebook(id: 'book', title: 'book', pages: [page]),
        ),
      );
      final backup = (await tester.runAsync(repo.exportBackup))!;
      final media = MediaService(repo);
      await tester.pumpWidget(host(page, media));
      final first = await pixels(tester, page);
      final epoch = repo.restoreEpoch;
      await tester.runAsync(() => repo.restoreBackup(backup, replace: true));
      expect(repo.restoreEpoch, epoch + 1);
      final reads = store.assetReads;
      await tester.pumpWidget(host(page, media));
      final after = await pixels(tester, page);
      expect(identical(after, first), isFalse);
      expect(store.assetReads, reads + 1);
      await tester.pumpWidget(const SizedBox());
      media.dispose();
      await tester.runAsync(repo.close);
    },
  );
}

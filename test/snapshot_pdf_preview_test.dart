import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

Future<Uint8List> _originalPdf() async {
  final document = pdf.PdfDocument();
  for (final color in [
    const pdf.PdfColor(.8, .4, .2),
    const pdf.PdfColor(.2, .4, .8),
  ]) {
    final canvas = pdf.PdfPage(
      document,
      pageFormat: const pdf.PdfPageFormat(400, 300, marginAll: 0),
    ).getGraphics();
    canvas.setFillColor(color);
    canvas.drawRect(0, 0, 400, 300);
    canvas.fillPath();
  }
  return document.save();
}

Future<List<int>> _centerRgb(ui.Image image) async {
  final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final offset = 4 * ((image.height ~/ 2) * image.width + image.width ~/ 2);
  return [
    for (var channel = 0; channel < 3; channel++)
      rgba.getUint8(offset + channel),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final cache = Directory('artifacts/reports/verification/snapshot-pdf-preview/cache');
    await cache.create(recursive: true);
    Pdfrx.cacheDirectoryPath = cache.absolute.path;
    for (final path in [
      'build/native_assets/linux/libpdfium.so',
      'build/native_assets/macos/libpdfium.dylib',
      'build/native_assets/windows/pdfium.dll',
    ]) {
      if (File(path).existsSync()) {
        Pdfrx.pdfiumModulePath = File(path).absolute.path;
        break;
      }
    }
  });

  test(
    'historical PDF previews stay bounded and restore with exact source bytes',
    () async {
      final repo = await LibraryRepository.open(
        store: await PageBlockStore.open(
          MemoryKeyValueStore(),
          snapshots: AutomaticSnapshotPolicy.standard,
        ),
      );
      final source = await _originalPdf();
      final asset = await repo.putAsset(
        source,
        filename: 'history.pdf',
        mimeType: 'application/pdf',
      );
      final pages = [
        for (var page = 0; page < 2; page++)
          NotePage(
            id: 'pdf-$page',
            width: 400,
            height: 300,
            background: PageBackground(
              kind: BackgroundKind.pdf,
              assetId: asset.id,
              sourcePage: page,
            ),
          ),
      ];
      await repo.saveNotebook(Notebook(id: 'n', title: '历史PDF', pages: pages));
      final version = (await repo.noteSnapshots('n')).single;
      await repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '当前',
          pages: [NotePage(id: 'current')],
        ),
      );
      expect(await repo.collectUnusedAssets(), 1);
      expect(await repo.readAsset(asset.id), isNull);

      var originalReads = 0;
      final media = MediaService(
        repo,
        reuseSourcePdf: true,
        pixelBudget: 512 * 1024,
        readOriginal: (id) {
          originalReads++;
          return repo.noteSnapshotAsset('n', version.id, id);
        },
      );
      try {
        for (var index = 0; index < 2; index++) {
          final page = await repo.noteSnapshotPage(
            'n',
            version.id,
            'pdf-$index',
          );
          await media.preparePage(page, pixels: 320);
          final image = media.background(page, pixels: 320)!;
          final rgb = await _centerRgb(image);
          final expected = index == 0 ? [204, 102, 51] : [51, 102, 204];
          for (var channel = 0; channel < 3; channel++) {
            expect(rgb[channel], closeTo(expected[channel], 2));
          }
          expect(media.cachedPixelBytes, lessThanOrEqualTo(media.pixelBudget));
        }
        expect(
          originalReads,
          1,
          reason: 'one source PDF is reused across historical pages',
        );
        expect(
          repo.assets,
          isEmpty,
          reason: 'preview cannot recreate current aliases',
        );
      } finally {
        media.dispose();
      }
      expect(media.cachedImageCount, 0);
      expect(media.cachedPixelBytes, 0);
      await expectLater(
        media.loadBackground(pages.first, pixels: 320),
        throwsStateError,
      );

      final copy = await repo.copyNoteSnapshot('n', version.id);
      expect(copy.pages.map((page) => page.background.sourcePage), [0, 1]);
      expect(
        await repo.readAsset(copy.pages.first.background.assetId!),
        source,
      );
      final taken = await repo.recoverNoteSnapshotPages('n', version.id, {
        'pdf-1',
      });
      expect(repo.notebook('n')!.pages.map((page) => page.id), [
        'current',
        'pdf-1',
      ]);
      expect(repo.notebook('n')!.pages.last.background.sourcePage, 1);
      expect(
        await repo.readAsset(
          repo.notebook('n')!.pages.last.background.assetId!,
        ),
        source,
      );
      await repo.undoNoteSnapshotRestore(taken);
      final restored = await repo.restoreNoteSnapshot('n', version.id);
      expect(
        repo.notebook('n')!.pages.map((page) => page.background.sourcePage),
        [0, 1],
      );
      expect(
        await repo.readAsset(
          repo.notebook('n')!.pages.first.background.assetId!,
        ),
        source,
      );
      await repo.undoNoteSnapshotRestore(restored);
      expect(repo.notebook('n')!.pages.single.id, 'current');
      expect((await repo.checkIntegrity()).isValid, isTrue);
      await repo.close();
    },
  );

  test(
    'closing during a real PDF render never publishes its late raster',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final source = await _originalPdf();
      final rendered = Completer<void>(), release = Completer<void>();
      final media = MediaService(
        repo,
        reuseSourcePdf: true,
        readOriginal: (_) async => source,
        beforeCacheCommitForTesting: () async {
          rendered.complete();
          await release.future;
        },
      );
      final page = NotePage(
        id: 'pdf',
        width: 400,
        height: 300,
        background: const PageBackground(
          kind: BackgroundKind.pdf,
          assetId: 'historical-only',
        ),
      );
      final loading = media.preparePage(page, pixels: 320);
      final rejected = expectLater(loading, throwsStateError);
      await rendered.future;
      media.dispose();
      release.complete();
      await rejected;
      expect(media.cachedImageCount, 0);
      expect(media.cachedPixelBytes, 0);
      expect(repo.assets, isEmpty);
      await repo.close();
    },
  );
}

import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_sync_merge.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_merge_dialog.dart';
import 'package:lightweight_notes/ui/note_merge_paper.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

import 'support/font_fixtures.dart';

Future<Uint8List> source(bool isPdf) async {
  if (isPdf) {
    final document = pdf.PdfDocument();
    final graphics = pdf.PdfPage(
      document,
      pageFormat: const pdf.PdfPageFormat(400, 560, marginAll: 0),
    ).getGraphics();
    graphics.setFillColor(const pdf.PdfColor(.96, .94, .87));
    graphics.drawRect(0, 0, 400, 560);
    graphics.fillPath();
    for (var y = 40; y < 520; y += 40) {
      graphics.setFillColor(const pdf.PdfColor(.18, .35, .48));
      graphics.drawRect(30, y.toDouble(), 340, 3);
      graphics.fillPath();
    }
    return document.save();
  }
  final bitmap = image.Image(width: 800, height: 1120);
  for (var y = 0; y < bitmap.height; y++) {
    for (var x = 0; x < bitmap.width; x++) {
      final line = y % 80 < 6 && x >= 60 && x < 740;
      bitmap.setPixelRgb(
        x,
        y,
        line ? 45 : 230,
        line ? 96 : 242,
        line ? 115 : 246,
      );
    }
  }
  return Uint8List.fromList(image.encodePng(bitmap));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final cache = Directory('artifacts/reports/verification/merge-media/cache');
    await cache.create(recursive: true);
    Pdfrx.cacheDirectoryPath = cache.absolute.path;
    Pdfrx.pdfiumModulePath = File('build/native_assets/windows/pdfium.dll')
        .absolute
        .path;
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    try {
      await media.initializePdf();
    } finally {
      media.dispose();
      await repo.close();
    }
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> capture(WidgetTester tester, GlobalKey key, String label) async {
    await tester.runAsync(() async {
      final raster =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 1);
      try {
        final bytes = (await raster.toByteData(
          format: ui.ImageByteFormat.png,
        ))!;
        final bitmap = image.decodePng(bytes.buffer.asUint8List())!;
        await File('artifacts/reports/verification/merge-media/$label.jpg')
            .writeAsBytes(image.encodeJpg(bitmap, quality: 86));
      } finally {
        raster.dispose();
      }
    });
  }

  for (final isPdf in [false, true]) {
    final label = isPdf ? 'pdf' : 'image';
    testWidgets('merge original $label background and zoom', (tester) async {
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.dispose);
      late Uint8List bytes;
      await tester.runAsync(() async {
        bytes = await source(isPdf);
      });
      final asset = await repo.putAsset(
        bytes,
        filename: 'original.$label',
        mimeType: isPdf ? 'application/pdf' : 'image/png',
      );
      final object = NoteObject(
        id: 'conflict',
        type: ObjectType.shape,
        shape: ShapeKind.rectangle,
        position: const Offset(60, 80),
        width: 180,
        height: 70,
        color: 0xff3b82f6,
        strokeWidth: 4,
      );
      NoteSyncProjection projection(bool remote) =>
          NoteSyncProjection.fromSnapshot(
            LibrarySnapshot(
              notebooks: [
                Notebook(
                  id: 'n',
                  title: '底稿合并',
                  pages: [
                    NotePage(
                      id: 'p',
                      width: 400,
                      height: 560,
                      background: PageBackground(
                        kind: isPdf ? BackgroundKind.pdf : BackgroundKind.image,
                        assetId: asset.id,
                      ),
                      objects: [
                        remote
                            ? object.copyWith(position: const Offset(90, 100))
                            : object,
                      ],
                    ),
                  ],
                ),
              ],
              folders: [],
              settings: {},
              assets: {asset.id: asset},
              assetBytes: {asset.id: bytes},
            ),
          );
      final plan = NoteMergePlan(
        local: projection(false),
        remote: projection(true),
        base: null,
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showNoteMergeDialog(
                    context,
                    repository: repo,
                    plan: plan,
                    title: '底稿合并',
                  ),
                  child: const Text('打开合并'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开合并'));
      await settle(tester);
      expect(find.byType(NoteMergePaper), findsOneWidget);
      final paper = tester.widget<NoteMergePaper>(find.byType(NoteMergePaper));
      final painter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((e) => e.painter)
          .whereType<NotePainter>()
          .single;
      expect(
        paper.media.background(paper.page, pixels: painter.pdfPixels),
        isNotNull,
      );
      expect(paper.media.errors, isEmpty);
      expect(plan.readAsset(asset.id), orderedEquals(bytes));
      await capture(tester, boundary, '$label-merge-loaded');
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      final controller = viewer.transformationController!;
      final before = controller.value.getMaxScaleOnAxis();
      final center = tester.getCenter(find.byType(NoteMergePaper));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, -120),
        ),
      );
      await settle(tester);
      expect(controller.value.getMaxScaleOnAxis(), greaterThan(before));
      expect(
        paper.media.background(paper.page, pixels: painter.pdfPixels),
        isNotNull,
      );
      await capture(tester, boundary, '$label-merge-zoom');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets(
      'missing $label keeps conflict selectable and retry restores source',
      (tester) async {
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        addTearDown(repo.dispose);
        late Uint8List bytes;
        await tester.runAsync(() async {
          bytes = await source(isPdf);
        });
        var available = false;
        var reads = 0;
        final media = MediaService(
          repo,
          readOriginal: (id) async {
            reads++;
            return available ? bytes : null;
          },
        );
        addTearDown(media.dispose);
        final page = NotePage(
          id: 'p',
          width: isPdf ? 800 : 400,
          height: isPdf ? 400 : 560,
          background: PageBackground(
            kind: isPdf ? BackgroundKind.pdf : BackgroundKind.image,
            assetId: 'original',
            color: isPdf ? 0xff101820 : 0xfffffefa,
          ),
          objects: [
            NoteObject(
              id: 'ink',
              type: ObjectType.shape,
              shape: ShapeKind.rectangle,
              position: const Offset(60, 80),
              width: 180,
              height: 70,
              color: 0xff3b82f6,
              strokeWidth: 4,
            ),
          ],
        );
        final boundary = GlobalKey();
        String? selected;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.dark),
              home: Scaffold(
                body: NoteMergePaper(
                  page: page,
                  media: media,
                  regions: const {'conflict': Rect.fromLTWH(60, 80, 180, 70)},
                  selectedKey: null,
                  resolvedKeys: const {},
                  onSelect: (key) => selected = key,
                  focusRevision: 0,
                ),
              ),
            ),
          ),
        );
        await settle(tester);
        expect(find.text('重新加载原稿'), findsOneWidget);
        final retry = tester.getRect(find.byType(FilledButton));
        final surface = tester.getRect(find.byType(NoteMergePaper));
        expect(retry.left - surface.left, greaterThanOrEqualTo(12));
        expect(surface.right - retry.right, greaterThanOrEqualTo(12));
        expect(surface.bottom - retry.bottom, greaterThanOrEqualTo(12));
        expect(media.errors, isNotEmpty);
        final controller = tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!;
        final origin = tester.getTopLeft(find.byType(NoteMergePaper));
        await tester.tapAt(
          origin +
              MatrixUtils.transformPoint(
                controller.value,
                const Offset(150, 115),
              ),
        );
        expect(selected, 'conflict');
        await capture(tester, boundary, '$label-missing-selectable');
        available = true;
        await tester.tap(find.text('重新加载原稿'));
        await settle(tester);
        expect(find.text('重新加载原稿'), findsNothing);
        final painter = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((e) => e.painter)
            .whereType<NotePainter>()
            .single;
        expect(media.background(page, pixels: painter.pdfPixels), isNotNull);
        final currentKey = media.backgroundKey(page, pixels: painter.pdfPixels);
        expect(media.errors.containsKey(currentKey), isFalse);
        await tester.runAsync(
          () => File('artifacts/reports/verification/merge-media/$label-recovery.json')
              .writeAsString(
                jsonEncode({
                  'currentKey': currentKey,
                  'sourceReads': reads,
                  'currentBackgroundReady': true,
                  'remainingErrors': media.errors,
                }),
              ),
        );
        expect(reads, greaterThanOrEqualTo(2));
        await capture(tester, boundary, '$label-recovered');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}

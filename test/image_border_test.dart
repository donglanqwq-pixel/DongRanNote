import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final output = Directory('artifacts/reports/verification/library-reference/image-border');
  setUpAll(() async => output.create(recursive: true));

  test(
    'image border defaults off and survives clone, crop, undo and archives',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = MediaService(repository);
      addTearDown(media.dispose);
      final pixels = Uint8List.fromList(
        img.encodePng(img.Image(width: 20, height: 20)),
      );
      final image = await media.importImage(pixels, 'original.png');
      expect(image.imageBorder, isFalse);
      final oldJson = image.toJson()..remove('imageBorder');
      expect(NoteObject.fromJson(oldJson).imageBorder, isFalse);
      final editor = EditorController(
        Notebook(
          id: 'border-note',
          title: 'Border',
          pages: [
            NotePage(id: 'border-page', objects: [image]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      final bordered = image.copyWith(
        imageBorder: true,
        color: 0xfff0486e,
        strokeWidth: 6,
      );
      editor.updateObject(bordered);
      editor.undo();
      expect(editor.page.objects.single.imageBorder, isFalse);
      editor.redo();
      editor.selectIds([image.id]);
      editor.cropSelection(const ui.Rect.fromLTWH(.1, .2, .6, .7));
      editor.copySelection();
      editor.paste();
      expect(editor.page.objects.length, 2);
      expect(editor.page.objects.map((o) => o.id).toSet().length, 2);
      for (final object in editor.page.objects) {
        expect(object.imageBorder, isTrue);
        expect(object.color, 0xfff0486e);
        expect(object.strokeWidth, 6);
        expect(object.crop, const ui.Rect.fromLTWH(.1, .2, .6, .7));
        expect(object.assetId, image.assetId);
      }
      expect(bordered.clone().imageBorder, isTrue);
      expect(bordered.copyWith(imageBorder: false).imageBorderWidth, 0);
      await repository.saveNotebook(editor.notebook);
      for (final bytes in [
        await repository.exportNative(editor.notebook.id),
        await repository.exportBackup(),
      ]) {
        final snapshot = const SafeArchiveCodec().decode(bytes).snapshot;
        for (final object in snapshot.notebooks.single.pages.single.objects) {
          expect(object.imageBorder, isTrue);
          expect(object.strokeWidth, 6);
          expect(object.color, 0xfff0486e);
        }
        expect(snapshot.assetBytes[image.assetId], orderedEquals(pixels));
      }
      expect(await repository.readAsset(image.assetId!), orderedEquals(pixels));
    },
  );

  for (final rotation in [0.0, .4]) {
    test(
      'inside image border matches PNG/JPG/PDF with crop, alpha and transform $rotation',
      () async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final media = MediaService(repo);
        addTearDown(media.dispose);
        Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache')
            .absolute
            .path;
        Pdfrx.pdfiumModulePath = File('build/native_assets/windows/pdfium.dll')
            .absolute
            .path;
        final pixels = img.Image(width: 80, height: 40);
        img.fill(pixels, color: img.ColorRgb8(20, 170, 60));
        final original = await media.importImage(
          Uint8List.fromList(img.encodePng(pixels)),
          'crop.png',
        );
        final object = original.copyWith(
          position: const ui.Offset(30, 30),
          width: 80,
          height: 40,
          imageBorder: true,
          color: 0xccff0000,
          strokeWidth: 8,
          opacity: .8,
          rotation: rotation,
          scaleX: -1,
          scaleY: 1.2,
          crop: const ui.Rect.fromLTWH(.2, .1, .6, .7),
        );
        final note = Notebook(
          id: 'note',
          title: 'Border',
          pages: [
            NotePage(
              id: 'page',
              width: 140,
              height: 100,
              background: const PageBackground(color: 0xffffffff),
              objects: [object],
            ),
          ],
        );
        final export = ExportService(media);
        final png = img.decodePng(
          (await export.export(
            note,
            const ExportOptions(format: ExportFormat.png, scale: 1),
          )).bytes,
        )!;
        final jpg = img.decodeJpg(
          (await export.export(
            note,
            const ExportOptions(
              format: ExportFormat.jpg,
              quality: 100,
              scale: 1,
            ),
          )).bytes,
        )!;
        final pdf = await export.export(note, const ExportOptions(scale: 1));
        await media.initializePdf();
        final doc = await PdfDocument.openData(pdf.bytes);
        try {
          final raster = (await doc.pages.first.render(
            width: 140,
            height: 100,
          ))!;
          var difference = 0.0;
          for (var y = 0; y < 100; y++) {
            for (var x = 0; x < 140; x++) {
              final p = png.getPixel(x, y), offset = (y * 140 + x) * 4;
              difference +=
                  (p.r - raster.pixels[offset + 2]).abs() +
                  (p.g - raster.pixels[offset + 1]).abs() +
                  (p.b - raster.pixels[offset]).abs();
            }
          }
          expect(difference / (140 * 100 * 3), lessThan(3));
          raster.dispose();
        } finally {
          await doc.dispose();
        }
        if (rotation == 0) {
          // The transformed image spans x30..110, y26..74. Nothing leaks outside.
          expect(png.getPixel(28, 50).r, 255);
          expect(png.getPixel(28, 50).g, 255);
          expect(png.getPixel(33, 50).r, greaterThan(175));
          expect(png.getPixel(33, 50).g, lessThan(90));
          expect(png.getPixel(70, 50).g, greaterThan(180));
          expect(jpg.getPixel(33, 50).r, greaterThan(160));
          final borderless = note.copyWith(
            pages: [
              note.pages.single.copyWith(
                objects: [object.copyWith(imageBorder: false)],
              ),
            ],
          );
          final plain = img.decodePng(
            (await export.export(
              borderless,
              const ExportOptions(format: ExportFormat.png, scale: 1),
            )).bytes,
          )!;
          expect(plain.getPixel(33, 50).r, lessThan(100));
        }
        await File('${output.path}/canvas-$rotation.jpg')
            .writeAsBytes(img.encodeJpg(png, quality: 85));
        await File('${output.path}/border-$rotation.pdf')
            .writeAsBytes(pdf.bytes);
      },
    );
  }

  EditorController selectImage(NoteObject image) => EditorController(
    Notebook(
      id: 'image-properties',
      title: '图片笔记',
      pages: [
        NotePage(id: 'page', objects: [image]),
      ],
    ),
  )..selectIds([image.id]);

  for (final theme in Brightness.values) {
    for (final width in [390.0, 1180.0]) {
      testWidgets(
        'properties glass wraps content, edits border and dismisses $theme $width',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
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
          late BuildContext context;
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(theme),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 24, bottom: 24),
                    textScaler: TextScaler.linear(width == 390 ? 1.6 : 1),
                  ),
                  child: child!,
                ),
                home: Builder(
                  builder: (value) {
                    context = value;
                    return const Scaffold(body: Center(child: Text('图片笔记')));
                  },
                ),
              ),
            ),
          );
          final image = NoteObject(
            id: 'image',
            type: ObjectType.image,
            rotation: -5 * math.pi / 2,
          );
          final editor = selectImage(image);
          addTearDown(editor.dispose);
          final future = showImageProperties(context, editor, image);
          await tester.pumpAndSettle();
          final angle = tester.widget<Slider>(
            find.byKey(const ValueKey('object-rotation')),
          );
          expect(angle.min, 0);
          expect(angle.max, 360);
          expect(angle.value, closeTo(270, 1e-9));
          angle.onChanged!(360);
          await tester.pumpAndSettle();
          expect(editor.selectedObjects.single.rotation, 0);
          tester
              .widget<Slider>(find.byKey(const ValueKey('object-rotation')))
              .onChanged!(270);
          await tester.pumpAndSettle();
          final compactHeight = tester
              .getSize(find.byType(NoteGlassSurface))
              .height;
          expect(compactHeight, lessThan(650));
          await tester.tap(find.byKey(const ValueKey('image-border-enabled')));
          await tester.pumpAndSettle();
          final swatch = find.byKey(const ValueKey('object-color-8'));
          await tester.ensureVisible(swatch);
          await tester.tap(swatch);
          await tester.pumpAndSettle();
          final cell = tester.getSize(swatch);
          expect(cell.width, closeTo(cell.height, .01));
          final widthSlider = tester.widget<Slider>(
            find.byKey(const ValueKey('object-stroke-width')),
          );
          widthSlider.onChanged!(7);
          await tester.pumpAndSettle();
          expect(find.text('线宽'), findsOneWidget);
          expect(find.text('7.0'), findsOneWidget);
          expect(editor.selectedObjects.single.strokeWidth, 7);
          expect(find.text('应用'), findsNothing);
          expect(find.text('取消'), findsNothing);
          final dialogRect = tester.getRect(find.byType(NoteGlassSurface));
          expect(dialogRect.left, greaterThanOrEqualTo(16));
          expect(dialogRect.right, lessThanOrEqualTo(width - 16));
          expect(dialogRect.top, greaterThanOrEqualTo(48));
          expect(dialogRect.bottom, lessThanOrEqualTo(844 - 48));
          expect(tester.takeException(), isNull);
          final scroll = tester.state<ScrollableState>(
            find.descendant(
              of: find.byType(NoteDialog),
              matching: find.byType(Scrollable),
            ),
          );
          scroll.position.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final decoded = img.decodePng(bytes)!;
            await File('${output.path}/properties-${theme.name}-$width.jpg')
                .writeAsBytes(img.encodeJpg(decoded, quality: 82));
            image.dispose();
          });
          await tester.ensureVisible(
            find.byKey(const ValueKey('object-rotation')),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            final capture =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final data = await capture.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File('${output.path}/rotation-${theme.name}-$width.jpg')
                .writeAsBytes(
                  img.encodeJpg(
                    img.decodePng(data!.buffer.asUint8List())!,
                    quality: 82,
                  ),
                );
            capture.dispose();
          });
          // Outside only closes. Both canvas values and undo remain available.
          await tester.tapAt(const Offset(4, 400));
          await tester.pumpAndSettle();
          await future;
          final result = editor.selectedObjects.single;
          expect(result.imageBorder, isTrue);
          expect(result.color, noteColorPalette[8]);
          expect(result.strokeWidth, 7);
          expect(find.byType(NoteDialog), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('invalid image target retains a disabled frame until dismissal', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    final object = NoteObject(
      id: 'image',
      type: ObjectType.image,
      imageBorder: true,
    );
    final editor = selectImage(object);
    addTearDown(editor.dispose);
    final showing = showImageProperties(context, editor, object);
    await tester.pumpAndSettle();
    editor.clearSelection();
    await tester.pump();
    final dialog = find.byType(NoteDialog);
    expect(dialog, findsOneWidget);
    expect(
      tester
          .widgetList<IgnorePointer>(
            find.ancestor(of: dialog, matching: find.byType(IgnorePointer)),
          )
          .any((widget) => widget.ignoring),
      isTrue,
    );
    expect(
      tester
          .widgetList<ExcludeFocus>(
            find.ancestor(of: dialog, matching: find.byType(ExcludeFocus)),
          )
          .any((widget) => widget.excluding),
      isTrue,
    );
    expect(
      tester
          .widgetList<ExcludeSemantics>(
            find.ancestor(of: dialog, matching: find.byType(ExcludeSemantics)),
          )
          .any((widget) => widget.excluding),
      isTrue,
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(dialog, findsOneWidget);
    expect(find.byKey(const ValueKey('object-stroke-width')), findsOneWidget);
    await tester.pumpAndSettle();
    await showing;
    expect(dialog, findsNothing);
    expect(editor.undoCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live HSL and width use one undo step after the panel closes', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    final object = NoteObject(
      id: 'image',
      type: ObjectType.image,
      imageBorder: true,
    );
    final editor = selectImage(object);
    addTearDown(editor.dispose);
    final future = showImageProperties(context, editor, object);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final fade = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.byType(NoteDialog),
            matching: find.byType(FadeTransition),
          ),
        )
        .where((f) => f.opacity.value > 0 && f.opacity.value < 1);
    expect(fade, isNotEmpty);
    await tester.pumpAndSettle();
    void set(String channel, double value) => tester
        .widget<Slider>(find.byKey(ValueKey('object-$channel')))
        .onChanged!(value);
    set('lightness', 0);
    await tester.pump();
    set('hue', 210);
    await tester.pump();
    set('saturation', .8);
    await tester.pump();
    set('lightness', .5);
    await tester.pump();
    expect(
      tester.widget<NoteColorControls>(find.byType(NoteColorControls)).color,
      HSLColor.fromAHSL(1, 210, .8, .5).toColor().toARGB32(),
    );
    final width = find.byKey(const ValueKey('object-stroke-width'));
    await tester.ensureVisible(width);
    final bounds = tester.getRect(width);
    final gesture = await tester.startGesture(
      Offset(bounds.left + 20, bounds.center.dy),
    );
    await gesture.moveBy(const Offset(45, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final finalWidth = editor.selectedObjects.single.strokeWidth;
    expect(finalWidth, greaterThan(object.strokeWidth));
    expect(editor.undoCount, 0);
    expect(editor.committedRevision, 0);
    await tester.tap(find.byTooltip('关闭对象属性'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(NoteDialog), findsOneWidget);
    await tester.pumpAndSettle();
    await future;
    expect(editor.undoCount, 1);
    expect(editor.committedRevision, 1);
    editor.undo();
    expect(editor.selectedObjects.single.strokeWidth, object.strokeWidth);
    expect(editor.selectedObjects.single.color, object.color);
    editor.redo();
    expect(editor.selectedObjects.single.strokeWidth, finalWidth);
    expect(
      editor.selectedObjects.single.color,
      HSLColor.fromAHSL(1, 210, .8, .5).toColor().toARGB32(),
    );
    final before = editor.selectedObjects.single;
    final unchanged = showImageProperties(context, editor, before);
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('image-border-enabled'));
    for (var i = 0; i < 2; i++) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
    await tester.tapAt(const Offset(2, 300));
    await tester.pumpAndSettle();
    await unchanged;
    expect(editor.undoCount, 1);
    expect(editor.selectedObjects.single.imageBorder, before.imageBorder);
  });
}

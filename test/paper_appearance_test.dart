import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/paper_appearance.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/export_preferences.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'lightness adaptation preserves hue saturation alpha and stored object',
    () {
      const color = 0x99cc9966;
      final changed = withPaperLightness(color, .25);
      final a = HSLColor.fromColor(const Color(color)),
          b = HSLColor.fromColor(Color(changed));
      expect(b.hue, closeTo(a.hue, 1));
      expect(b.saturation, closeTo(a.saturation, .02));
      expect(changed >> 24, color >> 24);
      final object = NoteObject(
        id: 'ink',
        type: ObjectType.ink,
        color: 0xff223366,
        points: const [InkPoint(0, 0), InkPoint(10, 10)],
      );
      final bg = const PageBackground(theme: PaperTheme.dark);
      final before = jsonEncode(object.toJson());
      final view = paperAppearanceObject(object, bg);
      expect(
        paperLightness(view.color),
        greaterThan(paperLightness(object.color)),
      );
      expect(view.points, same(object.points));
      expect(paperAppearanceObject(object, bg), same(view));
      expect(jsonEncode(object.toJson()), before);
      expect(
        paperAppearanceObject(
          object,
          bg,
          const PaperRenderOptions(adaptInkLightness: false),
        ),
        same(object),
      );
      final image = NoteObject(
        id: 'photo',
        type: ObjectType.image,
        color: color,
      );
      expect(paperAppearanceObject(image, bg), same(image));
    },
  );
  test('export preferences keep appearance but never a delivery checkbox', () {
    final prefs = ExportPreferences(
      options: const ExportOptions(
        paperTheme: PaperTheme.dark,
        adaptInkLightness: false,
        adjustPdfBackground: true,
      ),
    );
    final result = ExportPreferences.fromJson(prefs.toJson());
    expect(result.options.paperTheme, PaperTheme.dark);
    expect(result.options.adaptInkLightness, isFalse);
    expect(result.options.adjustPdfBackground, isTrue);
    expect(result.toJson().containsKey('share'), isFalse);
  });
  test(
    'image background and optional PDF transformation have separate semantics',
    () {
      const o = PaperRenderOptions(theme: PaperTheme.dark);
      const pdf = PageBackground(kind: BackgroundKind.pdf);
      const photo = PageBackground(kind: BackgroundKind.image);
      expect(o.pdfLightness(pdf), PdfLightness.original);
      expect(o.inkColor(0xffeeeeee, pdf), 0xffeeeeee);
      expect(o.paperColor(photo), photo.color);
      expect(o.inkColor(0xff222222, photo), 0xff222222);
      expect(
        const PaperRenderOptions(
          theme: PaperTheme.dark,
          adjustPdfBackground: true,
        ).pdfLightness(pdf),
        PdfLightness.dark,
      );
      expect(
        const PaperRenderOptions().pdfLightness(
          pdf.copyWith(pdfBrightnessInverted: true),
        ),
        PdfLightness.inverted,
      );
    },
  );
  test('Canvas and PNG export adapt ink, retain image pixels, invalidate warm batches on theme change', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final media = MediaService(repo);
    final service = ExportService(media);
    final cache = InkRenderCache();
    addTearDown(() async {
      cache.dispose();
      media.dispose();
      await repo.close();
    });
    final photo = img.Image(width: 12, height: 12);
    img.fill(photo, color: img.ColorRgb8(230, 130, 40));
    final image = (await media.importImage(
      Uint8List.fromList(img.encodePng(photo)),
      'sample.png',
    )).copyWith(position: const Offset(65, 15), width: 20, height: 20);
    final ink = createInkStroke(const [
      InkPoint(12, 50),
      InkPoint(80, 50),
    ], const BrushPreset(width: 6, color: 0xff233355));
    final page = NotePage(
      id: 'p',
      width: 100,
      height: 80,
      objects: [ink, image],
    );
    final original = jsonEncode(page.toJson());
    Future<img.Image> paint(NotePage p) async {
      await media.preparePage(p);
      final rec = ui.PictureRecorder();
      NotePainter(
        page: p,
        media: media,
        inkCache: cache,
      ).paint(Canvas(rec), const Size(100, 80));
      final picture = rec.endRecording();
      final bitmap = await picture.toImage(100, 80);
      picture.dispose();
      final raw = (await bitmap.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final out = img.Image.fromBytes(
        width: 100,
        height: 80,
        bytes: raw.buffer,
        bytesOffset: raw.offsetInBytes,
        numChannels: 4,
      );
      bitmap.dispose();
      return out;
    }

    final light = await paint(page);
    final darkPage = page.copyWith(
      background: page.background.copyWith(theme: PaperTheme.dark),
    );
    final dark = await paint(darkPage);
    expect(light.getPixel(2, 2).r, greaterThan(240));
    expect(dark.getPixel(2, 2).r, lessThan(70));
    expect(dark.getPixel(40, 50).b, greaterThan(light.getPixel(40, 50).b));
    expect(dark.getPixel(70, 20).r, light.getPixel(70, 20).r);
    final bytes = await service.renderImage(
      darkPage,
      const ExportOptions(format: ExportFormat.png, scale: 1),
    );
    final exported = img.decodePng(bytes)!;
    expect(exported.getPixel(40, 50).b, dark.getPixel(40, 50).b);
    expect(exported.getPixel(70, 20).r, 230);
    final output = Directory('artifacts/reports/verification/paper-theme-20261117/render');
    await output.create(recursive: true);
    await File('${output.path}/light.jpg')
        .writeAsBytes(img.encodeJpg(light, quality: 88));
    await File('${output.path}/dark.jpg')
        .writeAsBytes(img.encodeJpg(dark, quality: 88));
    final restored = await paint(page);
    expect(restored.getPixel(40, 50).b, light.getPixel(40, 50).b);
    expect(jsonEncode(page.toJson()), original);
  });
}

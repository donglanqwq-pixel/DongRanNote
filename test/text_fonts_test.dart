import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/text_fonts.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

const _black = Color(0xFF000000);

Future<Uint8List> _renderText(
  TextStyle style, {
  String text = '永',
  int width = 240,
  int height = 140,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(canvas, const Offset(24, 24));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  picture.dispose();
  return Uint8List.fromList(
    data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
}

int _inkPixels(Uint8List rgba) {
  var ink = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 3] > 0) ink++;
  }
  return ink;
}

double _difference(Uint8List a, Uint8List b) {
  var changed = 0;
  for (var i = 0; i < a.length; i += 4) {
    if (a[i] != b[i] ||
        a[i + 1] != b[i + 1] ||
        a[i + 2] != b[i + 2] ||
        a[i + 3] != b[i + 3]) {
      changed++;
    }
  }
  return changed / (a.length / 4);
}

TextStyle _style(String family, {double fontSize = 72}) =>
    noteTextStyle(storedFamily: family, fontSize: fontSize, color: _black);

double _advance(String family, String text, {double fontSize = 100}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: noteTextStyle(storedFamily: family, fontSize: fontSize),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final advance = painter.width;
  painter.dispose();
  return advance;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final family in noteFontAssets.keys) {
      final data = await loadFontFixture(noteFontAssets[family]!);
      final loader = FontLoader(family)..addFont(Future.value(data));
      await loader.load();
      final generic = FontLoader(noteFontFamily(family))
        ..addFont(Future.value(data));
      await generic.load();
    }
  });

  test('native stored families map to system generics and unknown names stay intact', () {
    expect(
      noteFontAssets.keys,
      containsAll(['NotoSansSC', 'NotoSerifSC', 'NotoSansMono']),
    );
    expect(noteFontFamily('sans-serif'), 'sans-serif');
    expect(noteFontFamily(noteSansFont), 'sans-serif');
    expect(noteFontFamily('serif'), 'serif');
    expect(noteFontFamily('monospace'), 'monospace');
    expect(noteFontFamily(noteSerifFont), 'serif');
    expect(noteFontFamily(noteMonoFont), 'monospace');
    expect(noteFontLabel(noteSansFont), '默认');
    expect(noteFontLabel(noteSerifFont), '衬线');
    expect(noteFontLabel(noteMonoFont), '等宽');
    expect(noteFontFamily('手写体'), '手写体');
    expect(noteFontFamily(''), '');
    expect(noteFontFallback('sans-serif'), isEmpty);
    expect(noteFontFallback(noteSansFont), isEmpty);
    for (final stored in ['serif', 'monospace', '手写体', '']) {
      expect(noteFontFallback(stored), ['sans-serif']);
    }
  });

  test('shared style exposes the same family and fallback used by canvas and export', () {
    final sans = noteTextStyle(
      storedFamily: 'sans-serif',
      fontSize: 20,
      height: 1.4,
      fontWeight: FontWeight.bold,
      color: const Color(0xFF243346),
    );
    expect(sans.fontFamily, 'sans-serif');
    expect(sans.fontFamilyFallback, isEmpty);

    final serif = noteTextStyle(
      storedFamily: 'serif',
      fontSize: 22,
      height: 1.4,
    );
    expect(serif.fontFamily, 'serif');
    expect(serif.fontFamilyFallback, ['sans-serif']);

    final mono = noteTextStyle(storedFamily: 'monospace', fontSize: 22);
    expect(mono.fontFamily, 'monospace');
    expect(mono.fontFamilyFallback, ['sans-serif']);

    final unknown = noteTextStyle(storedFamily: 'MysteryHand', fontSize: 22);
    expect(unknown.fontFamily, 'MysteryHand');
    expect(unknown.fontFamilyFallback, ['sans-serif']);
  });

  test(
    'stored font family is preserved without copy, clone or JSON changes',
    () {
      final object = NoteObject(
        id: 'text',
        type: ObjectType.text,
        text: '衬线中文',
        fontFamily: 'serif',
      );
      expect(object.fontFamily, 'serif');
      expect(object.copyWith(text: '修改后的文字').fontFamily, 'serif');
      expect(object.clone().fontFamily, 'serif');
      expect(NoteObject.fromJson(object.toJson()).fontFamily, 'serif');
      expect(noteFontFamily(object.fontFamily), 'serif');
    },
  );

  test(
    'serif Chinese renders its own glyphs instead of the sans fallback',
    () async {
      final sans = await _renderText(_style('sans-serif'));
      final serif = await _renderText(_style('serif'));
      final missing = await _renderText(
        const TextStyle(
          fontFamily: 'NoSuchFamily',
          fontSize: 72,
          color: _black,
        ),
      );
      expect(_inkPixels(sans), greaterThan(100));
      expect(_inkPixels(serif), greaterThan(100));
      expect(_difference(sans, serif), greaterThan(0.02));
      expect(_difference(missing, serif), greaterThan(0.02));
    },
  );

  test(
    'monospace Chinese falls back to real NotoSansSC glyphs, not tofu',
    () async {
      final mono = await _renderText(_style('monospace'));
      final sans = await _renderText(_style('sans-serif'));
      final tofu = await _renderText(
        const TextStyle(
          fontFamily: 'NotoSansMono',
          fontSize: 72,
          color: _black,
        ),
      );
      final monoInk = _inkPixels(mono);
      final sansInk = _inkPixels(sans);
      expect(monoInk, greaterThan(100));
      expect((monoInk - sansInk).abs() / sansInk, lessThan(0.15));
      final tofuInk = _inkPixels(tofu);
      expect((tofuInk - monoInk).abs() / monoInk, greaterThan(0.2));
    },
  );

  test('monospace ASCII i and W advance equally', () {
    expect(
      _advance('monospace', 'i'),
      closeTo(_advance('monospace', 'W'), 0.01),
    );
    expect(
      _advance('monospace', 'iii'),
      closeTo(_advance('monospace', 'WWW'), 0.01),
    );
    expect(_advance('monospace', 'i'), greaterThan(0));
    expect(_advance('sans-serif', 'i'), lessThan(_advance('sans-serif', 'W')));
  });

  test(
    'serif and monospace PNG/PDF exports render real glyphs end to end',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = MediaService(repository);
      final service = ExportService(media);
      await Directory('build/test_pdf_cache').create(recursive: true);
      Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache')
          .absolute
          .path;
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
      final outputDir = Directory(
        'artifacts/reports/verification/native-system-fonts/exports',
      )..createSync(recursive: true);
      final rendered = <String, Uint8List>{};
      try {
        await media.initializePdf();
        for (final entry in {
          'serif': '衬线中文',
          'monospace': '等宽 iW 中文',
        }.entries) {
          final note = Notebook(
            id: entry.key,
            title: entry.key,
            pages: [
              NotePage(
                id: entry.key,
                width: 300,
                height: 120,
                objects: [
                  NoteObject(
                    id: 'text-${entry.key}',
                    type: ObjectType.text,
                    text: entry.value,
                    fontFamily: entry.key,
                    fontSize: 40,
                    color: 0xff202020,
                    width: 260,
                    height: 80,
                    position: const ui.Offset(20, 20),
                  ),
                ],
              ),
            ],
          );
          final original = jsonEncode(note.toJson());
          final png = await service.export(
            note,
            const ExportOptions(format: ExportFormat.png, scale: 2),
          );
          final pdf = await service.export(
            note,
            const ExportOptions(format: ExportFormat.pdf, scale: 2),
          );
          expect(jsonEncode(note.toJson()), original);
          final decoded = img.decodePng(png.bytes)!;
          expect(decoded.width, 600);
          expect(decoded.height, 240);
          File('${outputDir.path}/export-${entry.key}.png')
              .writeAsBytesSync(png.bytes);
          expect(String.fromCharCodes(pdf.bytes.take(4)), '%PDF');
          expect(
            RegExp(r'/Subtype\s*/Image').hasMatch(latin1.decode(pdf.bytes)),
            isTrue,
          );
          final document = await PdfDocument.openData(pdf.bytes);
          try {
            final raster = (await document.pages.single.render(
              width: 600,
              height: 240,
              fullWidth: 600,
              fullHeight: 240,
            ))!;
            var difference = 0.0;
            for (var y = 0; y < 240; y++) {
              for (var x = 0; x < 600; x++) {
                final p = decoded.getPixel(x, y);
                final offset = (y * 600 + x) * 4;
                difference +=
                    (p.r - raster.pixels[offset + 2]).abs() +
                    (p.g - raster.pixels[offset + 1]).abs() +
                    (p.b - raster.pixels[offset]).abs();
              }
            }
            expect(difference / (600 * 240 * 3), lessThan(2));
            raster.dispose();
          } finally {
            await document.dispose();
          }
          rendered[entry.key] = png.bytes;
        }
        expect(rendered['serif'], isNot(equals(rendered['monospace'])));
      } finally {
        media.dispose();
      }
    },
  );

  test('production canvas paints serif and monospace Chinese at both widths and themes', () async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final media = MediaService(repository);
    final outputDir = Directory(
      'artifacts/reports/verification/native-system-fonts/renders',
    )..createSync(recursive: true);
    const themes = {
      'light': (background: 0xffffffff, foreground: 0xff1f2933),
      'dark': (background: 0xff15171a, foreground: 0xffe8eaed),
    };
    const fonts = {'serif': '衬线中文 永 汉 字 体', 'monospace': '等宽中文 iW 永 汉 0123'};
    try {
      for (final theme in themes.entries) {
        for (final viewport in [const Size(390, 844), const Size(1180, 900)]) {
          final narrow = viewport.width < 600;
          for (final font in fonts.entries) {
            final page = NotePage(
              id: '${font.key}-${viewport.width.round()}-${theme.key}',
              width: viewport.width,
              height: viewport.height,
              background: PageBackground(color: theme.value.background),
              objects: [
                NoteObject(
                  id: 'text',
                  type: ObjectType.text,
                  text: font.value,
                  fontFamily: font.key,
                  fontSize: narrow ? 34 : 44,
                  color: theme.value.foreground,
                  width: viewport.width - 60,
                  height: 160,
                  position: const ui.Offset(30, 80),
                ),
              ],
            );
            final recorder = ui.PictureRecorder();
            final canvas = Canvas(recorder);
            NotePainter(page: page, media: media).paint(canvas, viewport);
            final picture = recorder.endRecording();
            final image = await picture.toImage(
              viewport.width.round(),
              viewport.height.round(),
            );
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            image.dispose();
            picture.dispose();
            final bytes = data!.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
            final name =
                'render-${font.key}-${narrow ? 'narrow' : 'wide'}-${theme.key}.png';
            File('${outputDir.path}/$name').writeAsBytesSync(bytes);
            final decoded = img.decodePng(bytes)!;
            final background = img.ColorRgb8(
              (theme.value.background >> 16) & 0xff,
              (theme.value.background >> 8) & 0xff,
              theme.value.background & 0xff,
            );
            var contrast = 0;
            for (final pixel in decoded) {
              if ((pixel.r - background.r).abs() > 60 ||
                  (pixel.g - background.g).abs() > 60 ||
                  (pixel.b - background.b).abs() > 60) {
                contrast++;
              }
            }
            expect(contrast, greaterThan(500), reason: name);
          }
        }
      }
    } finally {
      media.dispose();
    }
  });
}

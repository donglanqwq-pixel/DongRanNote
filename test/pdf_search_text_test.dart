import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/pdf_search_text.dart';

Future<Uint8List> _fixture() async {
  final document = pdf.PdfDocument();
  final font = pdf.PdfFont.helvetica(document);
  for (final rotation in pdf.PdfPageRotation.values) {
    final page = pdf.PdfPage(
      document,
      pageFormat: const pdf.PdfPageFormat(400, 300, marginAll: 0),
      rotate: rotation,
    );
    page.getGraphics()
      ..drawString(font, 18, 'needle first', 60, 210)
      ..drawString(font, 18, 'needle second', 210, 90);
  }
  final last = pdf.PdfPage(
    document,
    pageFormat: const pdf.PdfPageFormat(200, 500, marginAll: 0),
  );
  last.getGraphics().drawString(font, 18, 'needle tall', 20, 400);
  return document.save();
}

void _expectRect(Rect actual, Rect expected) {
  expect(actual.left, closeTo(expected.left, .001));
  expect(actual.top, closeTo(expected.top, .001));
  expect(actual.right, closeTo(expected.right, .001));
  expect(actual.bottom, closeTo(expected.bottom, .001));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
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
    'UTF16 offsets and JSON preserve surrogate glyphs and invisible bounds',
    () {
      const glyph = Rect.fromLTWH(10, 20, 4, 8);
      final bounds = pdfCharacterBoundsUtf16('A😀B', [glyph, glyph, Rect.zero]);
      expect(bounds, [glyph, glyph, glyph, Rect.zero]);
      expect(pdfCharacterBoundsUtf16('A😀B', bounds), bounds);
      final value = PdfSearchText(text: 'A😀B', characterBounds: bounds);
      final decoded = PdfSearchText.fromJson(
        jsonDecode(jsonEncode(value.toJson())),
      );
      expect(decoded.text, value.text);
      expect(decoded.characterBounds, bounds);
      expect(
        () => pdfCharacterBoundsUtf16('ABC', [glyph]),
        throwsFormatException,
      );
      expect(
        () => PdfSearchText.fromJson({
          'text': 'a',
          'characterBounds': [
            [0, 0, -1, 2],
          ],
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'crop mapping uses independent axes, clips partial and hidden glyphs',
    () {
      Rect map(Rect r) => pdfSearchRectToPaper(
        r,
        sourceSize: const Size(400, 300),
        crop: const Rect.fromLTWH(.25, .2, .5, .6),
        paperSize: const Size(600, 900),
      );
      _expectRect(
        map(const Rect.fromLTWH(120, 90, 40, 30)),
        const Rect.fromLTWH(60, 150, 120, 150),
      );
      _expectRect(
        map(const Rect.fromLTWH(80, 40, 40, 40)),
        const Rect.fromLTWH(0, 0, 60, 100),
      );
      expect(map(const Rect.fromLTWH(0, 0, 40, 40)), Rect.zero);
    },
  );

  test(
    'real PDF extracts both hits with all rotations, mixed sizes and crop',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final media = MediaService(repository);
      try {
        final pages = await media.importPdf(
          await _fixture(),
          'search-fixture.pdf',
        );
        final texts = <PdfSearchText>[];
        for (final page in pages) {
          texts.add((await media.readPdfSearchText(page))!);
        }
        for (final text in texts.take(4)) {
          expect(RegExp('needle').allMatches(text.text).length, 2);
          expect(text.characterBounds.length, text.text.length);
        }
        final baseIndex = texts[0].text.indexOf('needle');
        final r = texts[0].characterBounds[baseIndex];
        final expected = [
          r,
          Rect.fromLTRB(300 - r.bottom, r.left, 300 - r.top, r.right),
          Rect.fromLTRB(
            400 - r.right,
            300 - r.bottom,
            400 - r.left,
            300 - r.top,
          ),
          Rect.fromLTRB(r.top, 400 - r.right, r.bottom, 400 - r.left),
        ];
        for (var i = 0; i < 4; i++) {
          final index = texts[i].text.indexOf('needle');
          _expectRect(texts[i].characterBounds[index], expected[i]);
        }
        expect(pages[4].size, const Size(200, 500));
        final tallFirst =
            texts[4].characterBounds[texts[4].text.indexOf('needle')];
        expect(tallFirst.left, closeTo(20, 2));
        expect(tallFirst.top, inInclusiveRange(80, 110));
        final page = pages[0].copyWith(
          width: 800,
          height: 900,
          background: pages[0].background.copyWith(
            crop: const Rect.fromLTWH(.1, .1, .4, .4),
          ),
        );
        final cropped = (await media.readPdfSearchText(page))!;
        final first = cropped.text.indexOf('needle');
        final second = cropped.text.indexOf('needle', first + 1);
        _expectRect(
          cropped.characterBounds[first],
          Rect.fromLTRB(
            (r.left - 40) * 5,
            (r.top - 30) * 7.5,
            (r.right - 40) * 5,
            (r.bottom - 30) * 7.5,
          ),
        );
        expect(cropped.characterBounds[second], Rect.zero);
        expect(media.pdfRenderCount, 0);
        expect(media.cachedImageCount, 0);
        expect(await media.readPdfSearchText(NotePage(id: 'plain')), isNull);
        await expectLater(
          media.readPdfSearchText(
            pages[0].copyWith(
              background: pages[0].background.copyWith(sourcePage: 99),
            ),
          ),
          throwsFormatException,
        );
      } finally {
        media.dispose();
        await repository.close();
      }
    },
  );
}

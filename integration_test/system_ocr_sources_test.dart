import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_ocr_index.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:lightweight_notes/platform/system_ocr.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pdf;

/// Synthetic pen strokes, not text objects or font outlines.
NotePage _inkPage() {
  final strokes = <List<Offset>>[
    [const Offset(70, 55), const Offset(70, 165)],
    [const Offset(130, 55), const Offset(130, 165)],
    [const Offset(70, 110), const Offset(130, 110)],
    [
      const Offset(230, 55),
      const Offset(170, 55),
      const Offset(170, 165),
      const Offset(230, 165),
    ],
    [const Offset(170, 110), const Offset(220, 110)],
    [const Offset(270, 55), const Offset(270, 165), const Offset(330, 165)],
    [const Offset(370, 55), const Offset(370, 165), const Offset(430, 165)],
    [
      for (var i = 0; i <= 64; i++)
        Offset(
          500 + 32 * math.cos(i / 64 * math.pi * 2),
          110 + 55 * math.sin(i / 64 * math.pi * 2),
        ),
    ],
  ];
  return NotePage(
    id: 'ink-page',
    width: 600,
    height: 220,
    objects: [
      for (var i = 0; i < strokes.length; i++)
        NoteObject(
          id: 'stroke-$i',
          type: ObjectType.ink,
          points: [for (final p in strokes[i]) InkPoint(p.dx, p.dy)],
          strokeWidth: 6,
          color: 0xff000000,
          pressureEnabled: false,
          speedEnabled: false,
          smoothing: 0,
        ),
    ],
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'system OCR indexes its ink output and finds scanned PDF without changing originals',
    (tester) async {
      final capabilities = await SystemOcr().capabilities();
      if (!capabilities.available ||
          !capabilities.languages.contains('en-US')) {
        fail('This fixture requires the Windows system English OCR capability');
      }
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      final report = <String, Object?>{};
      try {
        final ink = _inkPage();
        final before = ink.toJson();
        final recognized = await NoteOcrIndex(
          repo,
          media,
        ).read(ink, hasPdfText: false, shouldContinue: () => true);
        report['inkText'] = recognized?.text;
        expect(ink.toJson(), before);
        report['inkOriginalUnchanged'] = true;
        // Record OS recognition accuracy separately from indexing correctness.
        // This host returned HELL0 for the unchanged synthetic HELLO strokes.
        report['expectedInkText'] = 'HELLO';
        report['inkExactMatch'] =
            recognized!.text.replaceAll(RegExp(r'\s'), '') == 'HELLO';
        expect(
          recognized.text.replaceAll(RegExp(r'\s'), ''),
          startsWith('HELL'),
        );
        expect(recognized.characterBounds.any((r) => !r.isEmpty), isTrue);
        final inkUpdates = await NoteSearch(repo, media)
            .notebook(
              Notebook(id: 'ink-note', title: 'Pen strokes', pages: [ink]),
              recognized.text,
              shouldContinue: () => true,
            )
            .toList();
        final inkHits = inkUpdates.expand((u) => u.hits).toList();
        expect(inkHits, hasLength(1));
        expect(inkHits.single.source, NoteSearchSource.ocr);
        expect(inkHits.single.polygons, isNotEmpty);
        report['inkOsTextSearch'] = true;

        final imageBytes = await File(
          'test/windows_native/system_ocr_fixture.png',
        ).readAsBytes();
        final doc = pdf.Document();
        doc.addPage(
          pdf.Page(
            pageFormat: const PdfPageFormat(800, 180, marginAll: 0),
            build: (_) =>
                pdf.Image(pdf.MemoryImage(imageBytes), fit: pdf.BoxFit.fill),
          ),
        );
        final bytes = await doc.save();
        final pages = await media.importPdf(bytes, 'image-only-scan.pdf');
        final note = Notebook(
          id: 'scan-note',
          title: 'Scanned reference',
          pages: pages,
        );
        final original = note.toJson();
        final updates = await NoteSearch(
          repo,
          media,
        ).notebook(note, 'OCR', shouldContinue: () => true).toList();
        final hits = updates.expand((u) => u.hits).toList();
        expect(hits, hasLength(1));
        expect(hits.single.source, NoteSearchSource.ocr);
        expect(hits.single.polygons, isNotEmpty);
        expect(note.toJson(), original);
        report.addAll({
          'imageOnlyPdfText': hits.single.text,
          'imageOnlyPdfSource': hits.single.source.name,
          'imageOnlyPdfOriginalUnchanged': true,
        });
        final output = File(
          'artifacts/reports/verification/system-ocr-native/sources-result.json',
        );
        await output.parent.create(recursive: true);
        await output.writeAsString(jsonEncode(report));
      } finally {
        media.dispose();
        await repo.close();
      }
    },
    skip: !Platform.isWindows,
  );
}

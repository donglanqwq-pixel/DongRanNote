import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/note_search.dart';
import 'package:flutter/rendering.dart';

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/platform/system_ocr.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows system OCR channel recognizes fixture without embedded models',
    (tester) async {
      final output = File(
        'artifacts/reports/verification/system-ocr-native/channel-result.json',
      );
      final ocr = SystemOcr();
      final capabilities = await ocr.capabilities();
      final report = <String, Object>{
        'available': capabilities.available,
        'languages': capabilities.languages,
        'maxImageDimension': capabilities.maxImageDimension,
        'recognizedFixture': false,
      };
      if (capabilities.languages.contains('en-US')) {
        final bytes = await File('test/windows_native/system_ocr_fixture.png')
            .readAsBytes();
        for (var attempt = 0; attempt < 2; attempt++) {
          // Query again between requests to exercise the native worker lifetime.
          expect((await ocr.capabilities()).available, isTrue);
          final text = (await ocr.recognize(bytes, language: 'en-US'))!;
          expect(text.text, 'SYSTEM OCR 123');
          expect(text.lines.single.words.map((word) => word.text), [
            'SYSTEM',
            'OCR',
            '123',
          ]);
          expect(text.size.width, 800);
          expect(text.size.height, 180);
        }
        report['recognizedFixture'] = true;
        report['repeatedQueryAndRecognition'] = true;
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final media = MediaService(repo);
        try {
          final image = (await media.importImage(
            bytes,
            'system-ocr-fixture.png',
          )).copyWith(position: Offset.zero, width: 800, height: 180);
          final note = Notebook(
            id: 'ocr-fixture',
            title: 'Image search',
            pages: [
              NotePage(
                id: 'image-page',
                width: 800,
                height: 180,
                objects: [image],
              ),
            ],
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
          expect(hits.single.text, contains('SYSTEM OCR 123'));
          expect(note.toJson(), original);
          report['renderToSystemRecognitionToSearch'] = true;
          report['sourceUnchanged'] = true;
          await repo.saveNotebook(note);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: NotesApp(repository: repo),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> capture(String stage) async {
            final frame =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final data = (await frame.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            await File(
              'artifacts/reports/verification/system-ocr-native/windows-$stage.png',
            ).writeAsBytes(data);
            frame.dispose();
          }

          await tester.tap(find.byTooltip('搜索'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'OCR');
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pumpAndSettle(
            const Duration(milliseconds: 100),
            EnginePhase.sendSemanticsUpdate,
            const Duration(seconds: 30),
          );
          expect(find.text('第 1 页 · 识别文字'), findsOneWidget);
          await capture('results');
          await tester.tap(find.byKey(const ValueKey('search-hit-0')));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<NoteCanvas>(find.byType(NoteCanvas))
                .searchHit!
                .source,
            NoteSearchSource.ocr,
          );
          await capture('located');
          report['nativeSearchUiAndNavigation'] = true;
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
        } finally {
          media.dispose();
          await repo.close();
        }
      }
      await output.parent.create(recursive: true);
      await output.writeAsString(jsonEncode(report));
    },
    skip: !Platform.isWindows,
  );
}

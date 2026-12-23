import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/text_fonts.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late ByteData sansData, serifData, monoData;
  late bool failMono;
  late int serifRequests;

  setUpAll(() async {
    sansData = await loadFontFixture(noteFontAssets[noteSansFont]!);
    serifData = await loadFontFixture(noteFontAssets[noteSerifFont]!);
    monoData = await loadFontFixture(noteFontAssets[noteMonoFont]!);
  });

  setUp(() {
    failMono = false;
    serifRequests = 0;
    binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (
      message,
    ) async {
      final key = utf8.decode(
        message!.buffer.asUint8List(
          message.offsetInBytes,
          message.lengthInBytes,
        ),
      );
      if (key == noteFontAssets[noteSansFont]) return sansData;
      if (key == noteFontAssets[noteSerifFont]) {
        serifRequests++;
        return serifData;
      }
      if (key == noteFontAssets[noteMonoFont]) {
        return failMono ? null : monoData;
      }
      return null;
    });
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      null,
    );
  });

  Future<ExportResult> exportText(ExportService service, String family) {
    final note = Notebook(
      id: family,
      title: family,
      pages: [
        NotePage(
          id: 'page',
          width: 120,
          height: 60,
          objects: [
            NoteObject(
              id: 'text',
              type: ObjectType.text,
              text: family == 'monospace' ? '等宽 iW' : '中文',
              fontFamily: family,
              fontSize: 14,
              width: 100,
              height: 40,
              position: const ui.Offset(10, 10),
            ),
          ],
        ),
      ],
    );
    return service.export(
      note,
      const ExportOptions(format: ExportFormat.png, scale: 1),
    );
  }

  test(
    'Web startup font failure propagates, retries and reuses success',
    () async {
      failMono = true;
      await expectLater(loadWebNoteFonts(), throwsA(anything));
      expect(serifRequests, 1);
      failMono = false;
      await loadWebNoteFonts();
      await loadWebNoteFonts();
      expect(serifRequests, 1);
    },
  );

  test('native exports never request Web-only font assets', () async {
    final repository = await LibraryRepository.open(
      store: MemoryKeyValueStore(),
    );
    final media = MediaService(repository);
    final service = ExportService(media);
    try {
      failMono = true;
      for (final family in ['serif', 'monospace', 'sans-serif']) {
        expect((await exportText(service, family)).bytes, isNotEmpty);
      }
      expect(serifRequests, 0);
    } finally {
      media.dispose();
    }
  });
}

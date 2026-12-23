import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_busy_overlay.dart';

import 'support/font_fixtures.dart';

class _GatedStore extends MemoryKeyValueStore {
  Completer<void>? gate;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await gate?.future;
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  setUpAll(() async {
    for (final entry in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(loadFontFixture(entry.value))).load();
    }
  });
  for (final (size, brightness, scale) in [
    (const Size(1373, 954), Brightness.dark, 1.0),
    (const Size(1024, 768), Brightness.light, 1.0),
    (const Size(768, 1024), Brightness.dark, 1.0),
    (const Size(390, 844), Brightness.light, 1.6),
  ]) {
    testWidgets('delete overlay covers content safe edges $size $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final raw = _GatedStore();
      final repo = await LibraryRepository.open(store: raw);
      final note = await repo.createNotebook('课堂笔记');
      await repo.createFolder('课堂资料');
      final capture = GlobalKey();
      try {
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness)
                  .copyWith(platform: TargetPlatform.iOS),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: const EdgeInsets.fromLTRB(8, 32, 12, 24),
                  textScaler: TextScaler.linear(scale),
                ),
                child: child!,
              ),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        for (
          var i = 0;
          i < 100 &&
              find
                  .descendant(
                    of: find.byKey(
                      const ValueKey('library-background-current'),
                    ),
                    matching: find.byType(Image),
                  )
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 30));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        await tester.pumpAndSettle();
        final card = find.byKey(ValueKey('note-card-${note.id}'));
        if (size.width >= 600) {
          final rect = tester.getRect(card);
          expect(rect.height, greaterThan(rect.width));
          expect(rect.width, lessThanOrEqualTo(140));
        }
        await tester.tap(find.text('选择').last);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pumpAndSettle();
        final dir = Directory('artifacts/reports/verification/delete-overlay-20261123');
        Future<img.Image> frame(
          String phase,
        ) async => (await tester.runAsync(() async {
          await dir.create(recursive: true);
          final image =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final output = img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: data!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            await File(
              '${dir.path}/${size.width.toInt()}-${brightness.name}-$phase.jpg',
            ).writeAsBytes(img.encodeJpg(output, quality: 82));
            return output;
          } finally {
            image.dispose();
          }
        }))!;
        final before = await frame('before');
        raw.gate = Completer<void>();
        await tester.tap(find.text('删除').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        final overlay = find.byKey(const ValueKey('library-opening-overlay'));
        final region = tester.getRect(
          find.byKey(const ValueKey('library-content-region')),
        );
        expect(tester.getRect(overlay), region);
        expect(region.top, 0);
        expect(region.bottom, size.height);
        expect(region.left, size.width >= 880 ? 238 : 0);
        expect(region.right, size.width);
        final surface = tester.getRect(
          find.byKey(const ValueKey('library-content')),
        );
        expect(surface.top, 32, reason: 'controls retain their safe area');
        final after = await frame('busy');
        final x = (region.left + 2).toInt();
        for (final y in [1, size.height.toInt() - 2]) {
          final a = before.getPixel(x, y), b = after.getPixel(x, y);
          expect(a.r + a.g + a.b, greaterThan(10));
          for (var channel = 0; channel < 3; channel++) {
            expect(b[channel], closeTo(a[channel] * (1 - 68 / 255), 3));
          }
        }
        if (size.width >= 880) {
          expect(
            after.getPixel(2, 2).toList(),
            before.getPixel(2, 2).toList(),
            reason: 'sidebar remains outside the scrim',
          );
        }
        raw.gate!.complete();
        raw.gate = null;
        await tester.pumpAndSettle();
        expect(find.byType(NoteBusyOverlay), findsOneWidget);
        expect(
          tester.widget<NoteBusyOverlay>(find.byType(NoteBusyOverlay)).visible,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      } finally {
        if (raw.gate case final pending?) {
          if (!pending.isCompleted) pending.complete();
          raw.gate = null;
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    });
  }
}

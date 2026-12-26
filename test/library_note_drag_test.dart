import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/library_note_drag.dart';

void main() {
  testFlutterDragWidgets(
    'touch moves folders and the complete mixed selection together',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final a = await repo.createFolder('A');
      final b = await repo.createFolder('B');
      final c = await repo.createFolder('C');
      final n = await repo.createNotebook('One');
      final m = await repo.createNotebook('Two');
      final root = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      Future<void> ready() async {
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
      }

      await ready();
      Finder folder(String id) => find.byKey(ValueKey('folder-card-$id'));
      Future<void> move(Finder from, Finder to) async {
        final drag = await tester.startGesture(tester.getCenter(from));
        await tester.pump(const Duration(milliseconds: 540));
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsNothing,
        );
        await drag.moveBy(const Offset(24, 0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsOneWidget,
        );
        await drag.moveTo(tester.getCenter(to));
        await tester.pumpAndSettle();
        await drag.up();
        await ready();
      }

      await move(folder(a.id), folder(b.id));
      expect(repo.folder(a.id)!.parentId, b.id);
      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      for (final key in [
        'folder-select-${b.id}',
        'note-select-${n.id}',
        'note-select-${m.id}',
      ]) {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      await move(find.byKey(ValueKey('note-card-${m.id}')), folder(c.id));
      expect(repo.folder(a.id)!.parentId, b.id);
      expect(repo.folder(b.id)!.parentId, c.id);
      expect(repo.catalogEntry(n.id)!.folderId, c.id);
      expect(repo.catalogEntry(m.id)!.folderId, c.id);
    },
  );
  test(
    'paper-relative hotspot preserves .2 and .8 across scroll and resize',
    () {
      for (final rect in [
        const Rect.fromLTWH(120, 80, 200, 300),
        const Rect.fromLTWH(60, -40, 100, 150),
      ]) {
        for (final fraction in [.2, .8]) {
          expect(
            libraryNoteDragAnchor(
              rect.topLeft +
                  Offset(rect.width * fraction, rect.height * fraction),
              rect,
              const Size(64, 96),
            ),
            Offset(64 * fraction, 96 * fraction),
          );
        }
        expect(
          libraryNoteDragAnchor(
            rect.topLeft - const Offset(20, 20),
            rect,
            const Size(64, 96),
          ),
          Offset.zero,
        );
        expect(
          libraryNoteDragAnchor(
            rect.bottomRight + const Offset(20, 20),
            rect,
            const Size(64, 96),
          ),
          const Offset(64, 96),
        );
      }
    },
  );

  testFlutterDragWidgets(
    'drag reuses painted paper pixels at .2 and .8 without building another thumbnail',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('Snapshot source');
      final pixels = img.Image(width: 16, height: 24);
      img.fill(pixels, color: img.ColorRgb8(210, 90, 60));
      final asset = await repo.putAsset(
        img.encodePng(pixels),
        filename: 'paper.png',
        mimeType: 'image/png',
      );
      await repo.saveNotebook(
        note.copyWith(
          pages: [
            NotePage(
              id: 'raster-paper',
              width: 160,
              height: 240,
              background: PageBackground(
                kind: BackgroundKind.image,
                assetId: asset.id,
              ),
            ),
          ],
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(home: LibraryScreen(repository: repo)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      final bitmapFinder = find.byKey(const ValueKey('thumbnail-raster-paper'));
      for (var i = 0; i < 100 && bitmapFinder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(bitmapFinder, findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      final originalPixels =
          (tester.widget<Image>(bitmapFinder).image as MemoryImage).bytes;
      final paper = tester.getRect(find.byType(PageThumbnail));
      ui.Image? first;
      for (final fraction in [.2, .8]) {
        final start =
            paper.topLeft +
            Offset(paper.width * fraction, paper.height * fraction);
        final mouse = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        await mouse.moveBy(const Offset(35, -30));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        final preview = find.byKey(const ValueKey('library-drag-preview'));
        expect(tester.getSize(preview).width, 64);
        final expected =
            start +
            const Offset(35, -30) -
            Offset(64 * fraction, 64 * paper.height / paper.width * fraction);
        expect((tester.getTopLeft(preview) - expected).distance, lessThan(.01));
        expect(find.byType(PageThumbnail), findsOneWidget);
        final image = tester
            .widget<RawImage>(
              find.descendant(of: preview, matching: find.byType(RawImage)),
            )
            .image;
        expect(image, isNotNull);
        if (first == null) {
          first = image!.clone();
        } else {
          expect(image!.isCloneOf(first), true);
        }
        for (var i = 0; i < 8; i++) {
          await mouse.moveBy(const Offset(5, 1));
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.byType(PageThumbnail), findsOneWidget);
          expect(
            identical(
              (tester.widget<Image>(bitmapFinder).image as MemoryImage).bytes,
              originalPixels,
            ),
            true,
          );
        }
        if (fraction == .8) {
          await tester.runAsync(() async {
            final shot =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = await shot.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final raster = img.Image.fromBytes(
              width: shot.width,
              height: shot.height,
              bytes: bytes!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            final file = File(
              'artifacts/reports/verification/web-native-note-drag/flutter-fallback-drag.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(img.encodeJpg(raster, quality: 72));
            shot.dispose();
          });
        }
        await mouse.cancel();
        await tester.pump();
        expect(
          find.byWidgetPredicate(
            (w) => w is RawImage && w.image?.isCloneOf(first!) == true,
          ),
          findsOneWidget,
          reason: 'cancel return owns a cloned snapshot',
        );
        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate(
            (w) => w is RawImage && w.image?.isCloneOf(first!) == true,
          ),
          findsNothing,
        );
      }
      first!.dispose();
      expect(repo.notebooks.single.folderId, isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testFlutterDragWidgets(
    'removing a dragged source cancels its avatar without a late folder move',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('Target');
      final note = await repo.createNotebook('Removed source');
      await tester.pumpWidget(
        MaterialApp(home: LibraryScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      final mouse = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey('note-card-${note.id}'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(35, 0));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('library-drag-preview')),
        findsOneWidget,
      );
      await repo.trashNotebooks([note.id]);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      await mouse.moveTo(
        tester.getCenter(find.byKey(ValueKey('folder-card-${folder.id}'))),
      );
      await mouse.up();
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.deletedAt, isNotNull);
      expect(repo.notebook(note.id)!.folderId, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
}

// These assertions inspect Flutter avatars, not an operating-system drag session.
void testFlutterDragWidgets(
  String description,
  Future<void> Function(WidgetTester) body,
) {
  testWidgets(description, (tester) async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = previous;
    }
  });
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  test(
    'deletion time orders metadata without hydrating or pinned priority',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final recent = await repo.createNotebook('最近删除');
      final older = await repo.createNotebook('较早删除但已置顶');
      await repo.setPinned(older.id, true);
      await repo.trashNotebooks([older.id]);
      await repo.trashNotebooks([recent.id]);
      expect(
        repo
            .queryCatalog(
              trash: true,
              allFolders: true,
              sort: LibrarySort.deleted,
            )
            .map((e) => e.id),
        [recent.id, older.id],
      );
      final earlierFolder = await repo.createFolder('A 目录');
      final laterFolder = await repo.createFolder('Z 目录');
      await repo.trashFolder(earlierFolder.id);
      await repo.trashFolder(laterFolder.id);
      expect(
        repo
            .queryFolders(trash: true, recentlyDeletedFirst: true)
            .map((e) => e.id),
        [laterFolder.id, earlierFolder.id],
      );
      expect(repo.queryFolders(trash: true).map((e) => e.id), [
        earlierFolder.id,
        laterFolder.id,
      ]);
      await repo.restoreNotebooks([recent.id]);
      await repo.trashNotebooks([recent.id]);
      expect(
        repo.queryCatalog(trash: true, sort: LibrarySort.deleted).first.id,
        recent.id,
      );
      await repo.close();
    },
  );

  for (final width in [390.0, 1180.0]) {
    testWidgets(
      'trash defaults to latest deletion with independent sort $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 950);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final liveA = await repo.createNotebook('A 在用');
        final liveB = await repo.createNotebook('Z 在用');
        final recent = await repo.createNotebook('Z 最近删除');
        final older = await repo.createNotebook('A 较早删除');
        await repo.setPinned(older.id, true);
        await repo.trashNotebooks([older.id]);
        await repo.trashNotebooks([recent.id]);
        final earlierFolder = await repo.createFolder('A 目录');
        final laterFolder = await repo.createFolder('Z 目录');
        await repo.trashFolder(earlierFolder.id);
        await repo.trashFolder(laterFolder.id);
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(
                width == 390 ? Brightness.dark : Brightness.light,
              ),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> chooseSort(String label) async {
          await tester.tap(find.byTooltip('排序'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        Future<void> navigateTrash() async {
          if (width < 760) {
            await tester.tap(find.byTooltip('打开导航'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text('回收站').first);
          if (width >= 760) {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 80));
            for (final name in [
              'library-trash-presence',
              'library-create-presence',
            ]) {
              final transition = find.descendant(
                of: find.byKey(ValueKey(name)),
                matching: find.byType(FadeTransition),
              );
              expect(
                tester.widget<FadeTransition>(transition).opacity.value,
                inExclusiveRange(0, 1),
              );
              expect(
                tester
                    .widget<IgnorePointer>(
                      find.descendant(
                        of: find.byKey(ValueKey(name)),
                        matching: find.byType(IgnorePointer),
                      ),
                    )
                    .ignoring,
                isTrue,
              );
            }
            expect(find.byType(NotePresence), findsWidgets);
          }
          await tester.pumpAndSettle();
          if (width < 760) {
            await tester.tapAt(Offset(width - 4, 500));
            await tester.pumpAndSettle();
          }
        }

        Rect card(String kind, String id) =>
            tester.getRect(find.byKey(ValueKey('$kind-card-$id')));
        void expectBefore(Rect first, Rect second) {
          expect(
            first.top < second.top ||
                (first.top == second.top && first.left < second.left),
            isTrue,
          );
        }

        await tester.tap(find.byTooltip('排序'));
        await tester.pumpAndSettle();
        expect(find.text('最近删除'), findsNothing);
        await tester.tap(find.text('名称'));
        await tester.pumpAndSettle();
        expectBefore(card('note', liveA.id), card('note', liveB.id));
        await navigateTrash();
        expectBefore(card('note', recent.id), card('note', older.id));
        expectBefore(
          card('folder', laterFolder.id),
          card('folder', earlierFolder.id),
        );
        await tester.tap(find.byTooltip('排序'));
        await tester.pumpAndSettle();
        expect(find.text('最近删除'), findsOneWidget);
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final frame = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: bytes!.buffer,
            numChannels: 4,
          );
          image.dispose();
          final outputFile = File(
            'artifacts/reports/verification/note-snapshots-ui/trash-sort-$width.jpg',
          );
          await outputFile.parent.create(recursive: true);
          await outputFile.writeAsBytes(img.encodeJpg(frame, quality: 83));
        });
        await tester.tap(find.text('名称'));
        await tester.pumpAndSettle();
        expectBefore(card('note', older.id), card('note', recent.id));
        expectBefore(
          card('folder', earlierFolder.id),
          card('folder', laterFolder.id),
        );
        await chooseSort('最近删除');
        expectBefore(card('note', recent.id), card('note', older.id));
        if (width < 760) {
          await tester.tap(find.byTooltip('打开导航'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(const ValueKey('sidebar-root-folder')));
        await tester.pumpAndSettle();
        expectBefore(card('note', liveA.id), card('note', liveB.id));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }
}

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

import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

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
  for (final (name, size, brightness, scale) in [
    ('desktop-light', const Size(1180, 850), Brightness.light, 1.0),
    ('desktop-dark', const Size(1180, 850), Brightness.dark, 1.0),
    ('narrow-light', const Size(320, 850), Brightness.light, 1.6),
    ('narrow-dark', const Size(320, 850), Brightness.dark, 1.6),
  ]) {
    testWidgets('restore destination and deleted location $name', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final parent = await repo.createFolder('课程');
      final deleted = await repo.createFolder('180', parentId: parent.id);
      final note = await repo.createNotebook(
        'NotePath1808',
        folderId: deleted.id,
      );
      final other = await repo.createNotebook('其他回收项');
      await repo.trashFolder(deleted.id);
      await repo.trashNotebooks([other.id]);
      final live = await repo.createFolder('远端将删除', parentId: parent.id);
      final child = await repo.createFolder('当前子目录', parentId: live.id);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness).copyWith(
              platform: size.width < 600
                  ? TargetPlatform.android
                  : TargetPlatform.windows,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                padding: const EdgeInsets.fromLTRB(7, 28, 9, 20),
              ),
              child: child!,
            ),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> sidebar(String key) async {
        if (size.width < 880) await tap(find.byTooltip('打开导航'));
        await tap(find.byKey(ValueKey(key)));
      }

      Finder card(String kind, String id) =>
          find.byKey(ValueKey('$kind-card-$id'));
      Future<void> capture(String stage) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final file = File(
          'artifacts/reports/verification/library-restore-location/$name-$stage.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(
          img.encodeJpg(
            img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: bytes!.buffer,
              numChannels: 4,
            ),
            quality: 88,
          ),
        );
        image.dispose();
      });
      await sidebar('sidebar-trash');
      await tap(card('folder', deleted.id));
      await openLibraryCardMenu(tester, card('note', note.id));
      await tap(find.text('恢复'));
      expect(repo.catalogEntry(note.id)!.deletedAt, isNull);
      expect(repo.catalogEntry(note.id)!.folderId, isNull);
      expect(repo.hasTrash, isTrue);
      expect(find.text('文件夹是空的'), findsOneWidget);
      expect(find.text('回收站是空的'), findsNothing);
      expect(find.text('已恢复到「主文件夹」'), findsOneWidget);
      await capture('restored');
      await tap(find.byKey(const ValueKey('library-folder-up')));
      expect(card('note', other.id), findsOneWidget);
      await sidebar('sidebar-root-folder');
      expect(card('note', note.id), findsOneWidget);
      // The same repository notification used by remote application invalidates
      // only the live folder. Browsing its deleted version above stayed valid.
      await tester.pumpAndSettle();
      await tap(card('folder', parent.id));
      await tap(card('folder', live.id));
      await tap(card('folder', child.id));
      await tap(find.byTooltip('搜索'));
      await tester.enterText(find.byType(TextFormField), '旧查询');
      // Delete during an in-flight full-text query, before its asynchronous
      // platform search completes. The invalid location must cancel it.
      await tester.pump(const Duration(milliseconds: 250));
      await repo.trashFolder(live.id);
      await tester.pumpAndSettle();
      expect(find.text('课程').hitTestable(), findsWidgets);
      expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField))
            .controller!
            .text,
        isEmpty,
      );
      expect(card('folder', live.id), findsNothing);
      await capture('valid-parent');
      await tap(find.byTooltip('新建笔记').last);
      await tester.enterText(
        find.byKey(const ValueKey('new-note-name')),
        '新目录结果',
      );
      // Delete the remaining parent while the creation dialog is still open.
      await repo.trashFolder(parent.id);
      await tester.pumpAndSettle();
      await tap(find.widgetWithText(FilledButton, '开始写'));
      expect(
        repo.catalogEntries.singleWhere((n) => n.title == '新目录结果').folderId,
        isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

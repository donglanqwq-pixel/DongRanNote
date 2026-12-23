import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_background.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final (width, scale) in [
    (320.0, 1.6),
    (390.0, 1.6),
    (1366.0, 1.0),
    (1366.0, 1.6),
  ]) {
    for (final dark in [false, true]) {
      testWidgets(
        'library and settings wallpaper $width dark=$dark scale=$scale',
        (tester) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            for (final font in {
              'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
              'packages/lucide_icons_flutter/Lucide':
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
            }.entries) {
              await (FontLoader(
                font.key,
              )..addFont(loadFontFixture(font.value))).load();
            }
          });
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final note = await repo.createNotebook('冬日里的手写笔记');
          await repo.saveNotebook(
            note.copyWith(
              pages: [
                NotePage(
                  id: note.pages.first.id,
                  objects: [
                    NoteObject(
                      id: 'visual-ink',
                      type: ObjectType.ink,
                      points: [InkPoint(80, 120), InkPoint(360, 160)],
                    ),
                  ],
                ),
              ],
            ),
          );
          final folder = await repo.createFolder('窗边资料');
          final preferences = repo.settings;
          final capture = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: capture,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light)
                    .copyWith(
                      platform: width >= 880
                          ? TargetPlatform.windows
                          : TargetPlatform.android,
                      textTheme: buildNoteTheme(
                        dark ? Brightness.dark : Brightness.light,
                      ).textTheme.apply(fontFamily: 'NotoSansSC'),
                    ),
                builder: (context, child) => MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 900),
                    padding: const EdgeInsets.only(top: 24, bottom: 20),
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
                        const ValueKey('library-background-transition'),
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
          expect(find.byType(LibraryBackground), findsOneWidget);
          expect(repo.settings, same(preferences));
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('library-background-current')),
              matching: find.byType(Image),
            ),
            findsOneWidget,
          );
          final wallpaper = tester.widget<Image>(
            find.descendant(
              of: find.byKey(const ValueKey('library-background-current')),
              matching: find.byType(Image),
            ),
          );
          expect(wallpaper.alignment, Alignment.topCenter);
          expect(
            tester.getRect(find.byKey(const ValueKey('library-workspace'))),
            Rect.fromLTWH(0, 0, width, 900),
          );
          final content = tester.getRect(
            find.byKey(const ValueKey('library-content')),
          );
          expect(content.top, 24);
          expect(content.bottom, 880);
          expect(content.right, width);
          if (width >= 880) {
            final sidebar = tester.getRect(
              find.byKey(const ValueKey('library-sidebar')),
            );
            expect(sidebar.top, 0);
            expect(sidebar.bottom, 900);
            expect(sidebar.right, content.left);
            final frame = find.byKey(ValueKey('note-cover-frame-${note.id}'));
            final cover = find.descendant(
              of: frame,
              matching: find.byType(PageThumbnail),
            );
            expect(cover, findsOneWidget);
            final ratio = note.pages.first.width / note.pages.first.height;
            final noteCard = find.byKey(ValueKey('note-card-${note.id}'));
            final folderCard = find.byKey(ValueKey('folder-card-${folder.id}'));
            final cardSize = tester.getSize(noteCard);
            expect(cardSize, tester.getSize(folderCard));
            expect(cardSize.width, closeTo(127.5, 3));
            expect(cardSize.height, closeTo(168 + (scale - 1) * 36.4, .01));
            final folderIcon = find.descendant(
              of: folderCard,
              matching: find.byIcon(LucideIcons.folder),
            );
            expect(tester.getRect(folderIcon).height, closeTo(90, .01));
            expect(tester.getSize(cover).height, closeTo(98, .01));
            expect(tester.getSize(cover).aspectRatio, closeTo(ratio, .001));
            final paper = tester.getRect(cover);
            final preview = tester.getRect(frame);
            expect(
              paper.top - tester.getRect(noteCard).top,
              greaterThanOrEqualTo(12),
            );
            expect(preview.bottom - paper.bottom, greaterThanOrEqualTo(2));
            for (final card in [noteCard, folderCard]) {
              final date = find
                  .descendant(of: card, matching: find.byType(Text))
                  .last;
              expect(
                tester.getRect(card).bottom - tester.getRect(date).bottom,
                greaterThanOrEqualTo(12),
              );
            }
          }
          expect(find.byKey(ValueKey('note-card-${note.id}')), findsOneWidget);
          expect(find.byTooltip('新建笔记').hitTestable(), findsOneWidget);
          Future<void> captureScreen(String screen) => tester
              .runAsync(() async {
                final image =
                    await (capture.currentContext!.findRenderObject()
                            as RenderRepaintBoundary)
                        .toImage();
                final png = (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!.buffer.asUint8List();
                final file = File(
                  'artifacts/reports/verification/library-card-footer/$screen-$width-$dark-$scale.jpg',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(
                  img.encodeJpg(img.decodePng(png)!, quality: 86),
                );
                image.dispose();
              })
              .then((_) {});
          await captureScreen('library');
          await tester.tap(find.byKey(const ValueKey('library-select')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(ValueKey('note-select-${note.id}')).hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('library-select')));
          await tester.pumpAndSettle();
          if (width < 880) {
            await tester.tap(find.byTooltip('打开导航'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text('设置').hitTestable());
          await tester.pumpAndSettle();
          final settingsSurface = find.byKey(
            const ValueKey('library-settings-surface'),
          );
          expect(
            tester.getRect(settingsSurface),
            Rect.fromLTWH(0, 0, width, 900),
          );
          final routeWallpaper = find.ancestor(
            of: settingsSurface,
            matching: find.byType(LibraryBackground),
          );
          final settingsImage = find.descendant(
            of: routeWallpaper,
            matching: find.byKey(const ValueKey('library-background-current')),
          );
          for (
            var i = 0;
            i < 100 &&
                find
                    .descendant(of: settingsImage, matching: find.byType(Image))
                    .evaluate()
                    .isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 30));
          }
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: settingsImage, matching: find.byType(Image)),
            findsOneWidget,
          );
          final back = find.byTooltip('返回');
          final palette = find.byTooltip('主题色');
          expect(tester.getTopLeft(back).dy, greaterThanOrEqualTo(24));
          expect(tester.getTopLeft(palette).dy, greaterThanOrEqualTo(24));
          await captureScreen('settings');
          await tester.tap(palette);
          await tester.pumpAndSettle();
          expect(find.text('主题配色'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await tester.tap(back);
          await tester.pumpAndSettle();
          expect(settingsSurface, findsNothing);
          expect(find.byKey(ValueKey('note-card-${note.id}')), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        },
      );
    }
  }
}

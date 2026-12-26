import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('list panels ${brightness.name} $width large text', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = Notebook(
          id: 'panels',
          title: '面板',
          pages: [
            NotePage(id: 'first', label: '首页', bookmarked: true),
            NotePage(
              id: 'second',
              objects: [
                NoteObject(id: 'text', type: ObjectType.text, text: '课堂关键内容'),
              ],
            ),
          ],
        );
        await repo.saveNotebook(note);
        final key = GlobalKey();
        Future<void> mount(Widget child) async {
          await tester.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MaterialApp(
                theme: buildNoteTheme(brightness),
                builder: (_, child) => MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 900),
                    padding: const EdgeInsets.only(top: 24, bottom: 20),
                    textScaler: const TextScaler.linear(1.6),
                  ),
                  child: child!,
                ),
                home: child,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> capture(
          String name, {
          Finder? surface,
          double inset = 16,
        }) async {
          final glass =
              surface ??
              find.descendant(
                of: find.byType(NoteDialog),
                matching: find.byType(NoteGlassSurface),
              );
          expect(glass, findsOneWidget);
          final rect = tester.getRect(glass);
          expect(rect.left, greaterThanOrEqualTo(inset));
          expect(rect.right, lessThanOrEqualTo(width - inset));
          expect(rect.top, greaterThanOrEqualTo(24));
          expect(rect.bottom, lessThanOrEqualTo(880));
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final image =
                await (key.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/list-panels/$name-${brightness.name}-$width.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await mount(EditorScreen(repository: repo, notebook: note));
        final state = tester.state(find.byType(EditorScreen)) as dynamic;
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('笔记与页面'));
        await tester.tap(find.byTooltip('笔记与页面'));
        await tester.pumpAndSettle();
        final panel = find.byKey(const ValueKey('editor-utility-panel'));
        await tester.tap(find.byKey(const ValueKey('page-jump-next')));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        expect(editor.pageIndex, 1);
        await tester.ensureVisible(find.byTooltip('书签'));
        await tester.tap(find.byTooltip('书签'));
        await tester.pumpAndSettle();
        await capture('bookmarks', surface: panel, inset: 12);
        final bookmark = find.descendant(
          of: find.byKey(const ValueKey('page-bookmarks-section')),
          matching: find.widgetWithText(TextButton, '1 · 首页'),
        );
        await tester.ensureVisible(bookmark);
        await tester.tap(bookmark);
        await tester.pumpAndSettle();
        expect(editor.pageIndex, 0);
        expect(panel, findsOneWidget);
        await tester.ensureVisible(find.byTooltip('关闭笔记与页面'));
        await tester.tap(find.byTooltip('关闭笔记与页面'));
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        final search = state.search() as Future<void>;
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(NoteDialog),
            matching: find.byType(TextField),
          ),
          '关键',
        );
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('查找结果'), findsOneWidget);
        expect(find.text('1 处匹配'), findsOneWidget);
        await capture(
          'search',
          surface: find.byKey(const ValueKey('toolbar-property-bar')),
          inset: 8,
        );
        final result = find.byKey(const ValueKey('search-hit-0'));
        expect(
          find.descendant(of: result, matching: find.text('第 2 页 · 文字')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: result,
            matching: find.text('课堂关键内容', findRichText: true),
          ),
          findsOneWidget,
        );
        await tester.tap(result);
        await tester.pumpAndSettle();
        await search;
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor.pageIndex,
          1,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        final folder = await repo.createFolder('课堂资料');
        await mount(LibraryScreen(repository: repo));
        final library = tester.state(find.byType(LibraryScreen)) as dynamic;
        final pick =
            library.pickFolder(parents: <String?>{null}) as Future<String?>;
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        await capture(
          'move',
          surface: find.widgetWithText(FilledButton, '移到这里'),
        );
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '移到这里'))
              .onPressed,
          isNull,
        );
        await tester.tap(find.byKey(ValueKey('folder-card-${folder.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移到这里'));
        await tester.pumpAndSettle();
        expect(await pick, folder.id);
        final cancel =
            library.pickFolder(parents: <String?>{null}) as Future<String?>;
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('取消移动'));
        await tester.pumpAndSettle();
        expect(await cancel, isNull);
        expect(repo.notebook(note.id)!.folderId, isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }
}

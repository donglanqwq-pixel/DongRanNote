import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

import 'support/font_fixtures.dart';

void main() {
  testWidgets(
    'bottom horizontal toolbar keeps last settings and export above its occupied strip',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'toolbarDock': 'bottom'});
      final created = await repo.createNotebook('底部工具栏');
      final note = created.copyWith(
        pages: [
          for (var i = 0; i < 30; i++)
            NotePage(id: 'bottom-$i', bookmarked: true, label: '书签 $i'),
        ],
      );
      await repo.saveNotebook(note);
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.light).copyWith(
              textTheme: buildNoteTheme(Brightness.light).textTheme
                  .apply(fontFamily: 'NotoSansSC'),
            ),
            home: EditorScreen(repository: repo, notebook: note),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('更多工具'));
      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('editor-utility-panel'));
      final paneBounds = tester.getRect(panel);
      expect(paneBounds.top, 56);
      expect(paneBounds.bottom, 798);
      final padding = tester
          .widget<Padding>(
            find.byKey(const ValueKey('page-workspace-content-inset')),
          )
          .padding
          .resolve(TextDirection.ltr);
      expect(padding.top, 0);
      expect(padding.bottom, greaterThan(0));
      final bookmarks = find.descendant(
        of: panel,
        matching: find.byTooltip('书签'),
      );
      await tester.tap(bookmarks);
      await tester.pumpAndSettle();
      final settings = find.descendant(
        of: panel,
        matching: find.byTooltip('设置'),
      );
      await tester.ensureVisible(settings);
      await tester.pumpAndSettle();
      final outer = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('page-workspace-scroll')),
          )
          .controller!;
      expect(outer.offset, greaterThan(0));
      final toolbarBounds = tester.getRect(
        find.byKey(const ValueKey('floating-toolbar')),
      );
      expect(settings.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(settings).bottom,
        lessThanOrEqualTo(toolbarBounds.top - 8 + .01),
      );
      final export = find.descendant(
        of: panel,
        matching: find.byTooltip('导出可编辑笔记'),
      );
      expect(export.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(export).bottom,
        lessThanOrEqualTo(toolbarBounds.top - 8 + .01),
      );
      expect(tester.getRect(panel), paneBounds);
      await tester.runAsync(() async {
        final frame =
            await (capture.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        final file = File(
          'artifacts/reports/verification/fixed-sidebar-inset-20261117/bottom-390-long-content.jpg',
        );
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(
          img.encodeJpg(img.decodePng(bytes)!, quality: 85),
        );
        frame.dispose();
      });
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('editor-settings-panel')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
}

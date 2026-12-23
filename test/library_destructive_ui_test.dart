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
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

void main() {
  for (final (name, size, brightness, scale) in [
    ('light', const Size(1100, 850), Brightness.light, 1.0),
    ('dark', const Size(1100, 850), Brightness.dark, 1.0),
    ('narrow-large', const Size(390, 850), Brightness.dark, 1.6),
  ]) {
    testWidgets('destructive commands, selection and confirmation $name', (
      tester,
    ) async {
      tester.view.physicalSize = size;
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('课堂笔记');
      final folder = await repo.createFolder('课堂资料');
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24, bottom: 16),
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> capture(String stage) async {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final raster = img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: data!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            final file = File(
              'artifacts/reports/verification/command-shell-20261125/$name-$stage.jpg',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
          } finally {
            image.dispose();
          }
        });
      }

      await tester.tap(find.byKey(const ValueKey('library-select')));
      await tester.pumpAndSettle();
      final delete = find.widgetWithText(TextButton, '删除');
      final disabled = tester.widget<TextButton>(delete);
      expect(disabled.onPressed, isNull);
      final expectedDestructive = brightness == Brightness.dark
          ? noteDestructiveColor
          : noteDestructiveLightColor;
      expect(
        disabled.style!.foregroundColor!.resolve({WidgetState.disabled}),
        expectedDestructive.withValues(alpha: .38),
      );
      expect(librarySelectionCounts(0, 0), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('note-select-${note.id}')));
      await tester.pumpAndSettle();
      expect(librarySelectionCounts(1, 0), findsOneWidget);
      expect(find.textContaining('0 个文件夹'), findsNothing);
      expect(
        DefaultTextStyle.of(tester.element(find.text('删除'))).style.color,
        expectedDestructive,
      );
      await capture('note-selected');

      final selectAll = find.widgetWithText(TextButton, '全选');
      final start = tester.getCenter(selectAll);
      await tester.tap(find.byKey(ValueKey('folder-select-${folder.id}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final middle = tester.getCenter(selectAll);
      expect(tester.takeException(), isNull);
      await capture('counts-mid');
      await tester.pumpAndSettle();
      final end = tester.getCenter(selectAll);
      expect(middle.dy, closeTo(start.dy, .01));
      expect(end.dy, closeTo(start.dy, .01));
      expect(middle.dx, greaterThan(start.dx));
      expect(middle.dx, lessThan(end.dx));
      expect(librarySelectionCounts(1, 1), findsOneWidget);
      await capture('mixed-selected');
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(repo.catalogEntry(note.id)!.deletedAt, isNotNull);
      expect(find.byType(NoteDialog), findsNothing);

      if (size.width < 600) {
        await tester.tap(find.byTooltip('打开导航'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('回收站'));
      await tester.pumpAndSettle();
      if (size.width < 600) {
        await tester.tapAt(Offset(size.width - 8, size.height / 2));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('清空回收站'));
      await tester.pumpAndSettle();
      final confirm = find.descendant(
        of: find.byType(NoteDialog),
        matching: find.text('删除'),
      );
      expect(
        DefaultTextStyle.of(tester.element(confirm)).style.color,
        expectedDestructive,
      );
      await capture('confirm');
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(repo.hasTrash, false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

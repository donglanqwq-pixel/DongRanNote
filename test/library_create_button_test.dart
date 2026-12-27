import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'library_card_context_menu_test.dart' show capture;
import 'support/font_fixtures.dart';
import 'support/editor_navigation.dart';

void main() {
  for (final (name, size, brightness, scale) in [
    ('phone-light', const Size(390, 844), Brightness.light, 1.0),
    ('phone-dark-large', const Size(360, 780), Brightness.dark, 1.6),
    ('tablet-light', const Size(834, 1112), Brightness.light, 1.0),
  ]) {
    testWidgets('create primary button $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      for (var i = 0; i < 16; i++) {
        await repo.createNotebook('课堂笔记 $i');
      }
      final root = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness)
                .copyWith(platform: TargetPlatform.android),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String stage) => capture(
        tester,
        root,
        '$name-$stage',
        directory: 'artifacts/reports/verification/create71',
      );
      final fab = find.byType(FloatingActionButton);
      expect(tester.getSize(fab), const Size.square(56));
      expect(
        tester
            .widget<Icon>(
              find.descendant(of: fab, matching: find.byIcon(LucideIcons.plus)),
            )
            .size,
        26,
      );
      final bounds = tester.getRect(fab);
      expect(bounds.bottom, lessThanOrEqualTo(size.height - 24));
      expect(bounds.right, lessThan(size.width));
      await shot('home');
      await tester.drag(
        find.byType(CustomScrollView).last,
        const Offset(0, -4000),
      );
      await tester.pumpAndSettle();
      final cards = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('note-card-'),
      );
      final visible = cards
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .where((r) => r.top < size.height && r.bottom > 150);
      expect(visible, isNotEmpty);
      for (final r in visible) {
        expect(r.bottom, lessThan(bounds.top));
      }
      await shot('last-row');
      await tester.tapAt(bounds.center + const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('new-note-name')), findsOneWidget);
      await shot('naming');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(repo.catalogEntries.length, 16);
      await tester.tap(fab);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('new-note-name')),
        '新增课堂记录',
      );
      await tester.tap(find.widgetWithText(FilledButton, '开始写'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteCanvas), findsOneWidget);
      final created = repo.catalogEntries.singleWhere(
        (e) => e.title == '新增课堂记录',
      );
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(CustomScrollView).last,
        const Offset(0, 4000),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(ValueKey('note-card-${created.id}'));
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.byType(NoteCanvas), findsOneWidget);
      expect(repo.catalogEntries.length, 17);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'Android status icons follow the visible settings, paper and library '
      'when the app theme is ${dark ? 'dark' : 'light'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        const padding = FakeViewPadding(top: 28, bottom: 20);
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        await repo.createNotebook(
          '反色纸张',
          background: PageBackground(
            theme: dark ? PaperTheme.light : PaperTheme.dark,
          ),
        );

        // Sample the composited layer at the same location as RenderView,
        // rather than checking just the theme or the last platform call.
        void verify(Brightness icons, String page) {
          final style = tester.binding.renderViews.single.debugLayer!
              .find<SystemUiOverlayStyle>(const Offset(195, 14));
          expect(style?.statusBarIconBrightness, icons, reason: page);
          expect(style?.systemNavigationBarColor, isNull);
        }

        final appIcons = dark ? Brightness.light : Brightness.dark;
        await tester.pumpWidget(NotesApp(repository: repo));
        await tester.pumpAndSettle();
        verify(appIcons, 'library before opening settings');
        await tester.tap(find.byTooltip('打开导航'));
        await tester.pumpAndSettle();
        final entry = find.byKey(const ValueKey('sidebar-settings'));
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(find.text('设置与备份'), findsOneWidget);
        verify(appIcons, 'transparent app bar');
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        verify(appIcons, 'after dismissing settings');
        await tester.tap(find.text('反色纸张'));
        await tester.pumpAndSettle();
        expect(find.byType(EditorWorkspace), findsOneWidget);
        verify(dark ? Brightness.dark : Brightness.light, 'paper');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(EditorWorkspace), findsNothing);
        verify(appIcons, 'after leaving paper');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await repo.close();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}

import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';

import 'package:lightweight_notes/ui/settings_screen.dart' as base;

import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_background.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  Future<LibraryRepository> open(
    WidgetTester tester, {
    String theme = 'light',
    Size size = const Size(1100, 850),
    double scale = 1,
    GlobalKey? boundary,
  }) async {
    tester.useView(size, textScale: scale);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({...repo.settings, 'theme': theme});
    await repo.createNotebook('菜单测试');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('菜单测试'));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<ValueChanged<bool>> backgroundBusy(WidgetTester tester) async {
    final setting = find.byWidgetPredicate(
      (widget) => widget is LibraryBackgroundSetting && !widget.editorWindow,
    );
    await tester.scrollUntilVisible(
      setting,
      220,
      scrollable: find
          .descendant(
            of: find.byType(base.SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    return tester.widget<LibraryBackgroundSetting>(setting).onBusyChanged!;
  }

  Future<void> close(WidgetTester tester, LibraryRepository repo) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  }

  testWidgets('editor loads one unified intent resource', (tester) async {
    final repo = await open(tester);
    final state = tester.state(find.byType(EditorScreen)) as dynamic;
    // The asset's large UTF-8 decode may use a real isolate. Give that work
    // time, then pump its fake-zone continuations rather than awaiting the
    // already-cached fake-zone future inside runAsync.
    for (var i = 0; i < 100 && state.recognizer?.available != true; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(state.recognizer, isNotNull);
    expect(state.recognizer.available, true);
    expect(state.recognizer.modelKind, 'unified_forest');
    expect(state.recognizer.repeatedBodyAvailable, true);
    final bundled = await tester.runAsync(
      () => rootBundle.load('assets/models/scribble_intent_v2.json'),
    );
    final text = utf8.decode(
      bundled!.buffer.asUint8List(bundled.offsetInBytes, bundled.lengthInBytes),
    );
    expect(
      text == File('assets/models/scribble_intent_v2.json').readAsStringSync(),
      true,
      reason:
          'The actual bundled model must match the generated source resource',
    );
    expect(tester.takeException(), isNull);
    await close(tester, repo);
  });

  testWidgets('replacing library from panel exits stale editor safely', (
    tester,
  ) async {
    final repo = await open(tester);
    final state = tester.state(find.byType(EditorScreen)) as dynamic;
    await state.openSettings();
    await tester.pumpAndSettle();
    final settings = tester.widget<base.SettingsScreen>(
      find.byType(base.SettingsScreen),
    );
    (await backgroundBusy(tester))(true);
    final bytes = const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
      ),
      backup: true,
    );
    final restore = repo.restoreBackup(bytes, replace: true);
    for (var i = 0; i < 100 && repo.restoreEpoch == 0; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(repo.restoreEpoch, greaterThan(0));
    await restore;
    settings.onClose!();
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester, repo);
  });

  for (final width in [390.0, 1100.0, 2560.0]) {
    for (final theme in ['light', 'dark']) {
      testWidgets('editor settings stays beside canvas at $width $theme', (
        tester,
      ) async {
        await tester.runAsync(
          () => loadTestFonts([FixtureFont.lucide, FixtureFont.sans]),
        );
        final boundary = GlobalKey();
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final repo = await open(
          tester,
          size: Size(width, 850),
          scale: width < 600 ? 1.8 : 1.4,
          boundary: boundary,
          theme: theme,
        );
        final state = tester.state(find.byType(EditorScreen)) as dynamic;
        await state.openSettings();
        await tester.pumpAndSettle();
        final panel = find.byKey(const ValueKey('editor-settings-panel'));
        expect(
          tester.getSize(panel).width,
          width - 48 < base.settingsContentMaxWidth
              ? width - 48
              : base.settingsContentMaxWidth,
        );
        expect(find.byTooltip('关闭设置'), findsOneWidget);
        expect(tester.getRect(panel).left, 0);
        const corners = BorderRadius.only(
          topRight: Radius.circular(24),
          bottomRight: Radius.circular(24),
        );
        final glass = find.descendant(
          of: panel,
          matching: find.byType(NoteGlassSurface),
        );
        expect(tester.widget<NoteGlassSurface>(glass).borderRadius, corners);
        expect(
          tester
              .widget<ClipRRect>(
                find
                    .descendant(of: glass, matching: find.byType(ClipRRect))
                    .first,
              )
              .borderRadius,
          corners,
        );
        expect(
          (tester
                      .widget<Material>(
                        find
                            .descendant(
                              of: glass,
                              matching: find.byType(Material),
                            )
                            .first,
                      )
                      .shape!
                  as RoundedRectangleBorder)
              .borderRadius,
          corners,
        );
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          await saveTestFrame(
            boundary,
            'artifacts/reports/verification/ui-current-revision/settings-edge/$theme-${width.toInt()}.png',
          );
        });
        await tester.tap(find.text('双指轻点撤销'));
        await tester.pumpAndSettle();
        expect(repo.settings['twoFingerUndo'], false);
        final setBusy = await backgroundBusy(tester);
        setBusy(true);
        await tester.pump();
        final appearance = tester.widget<IconButton>(
          find.descendant(
            of: panel,
            matching: find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '主题色',
            ),
          ),
        );
        expect(appearance.onPressed, isNull);
        await tester.binding.handlePopRoute();
        // The real busy overlay has an intentionally repeating spinner.
        await tester.pump(const Duration(milliseconds: 500));
        expect(panel, findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsWidgets);
        setBusy(false);
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(find.byType(EditorScreen), findsOneWidget);
        await close(tester, repo);
      });
    }
  }
}

import 'support/font_fixtures.dart';

import 'package:lightweight_notes/ui/settings_base.dart' as base;

import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  Future<LibraryRepository> open(
    WidgetTester tester, {
    String theme = 'light',
    Size size = const Size(1100, 850),
    double scale = 1,
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
    settings.onBusyChanged!(true);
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
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/ui-current-revision/settings-edge/$theme-${width.toInt()}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        await tester.tap(find.text('双指轻点撤销'));
        await tester.pumpAndSettle();
        expect(repo.settings['twoFingerUndo'], false);
        final baseSettings = tester.widget<base.SettingsScreen>(
          find.byType(base.SettingsScreen),
        );
        baseSettings.onBusyChanged!(true);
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
        await tester.pumpAndSettle();
        expect(panel, findsOneWidget);
        baseSettings.onBusyChanged!(false);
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

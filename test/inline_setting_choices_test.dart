import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/setting_choice.dart';
import 'package:lightweight_notes/ui/settings_base.dart' as base;
import 'package:lightweight_notes/ui/tool_properties.dart';

import 'support/font_fixtures.dart';

Future<void> capture(WidgetTester tester, GlobalKey key, String name) =>
    tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final frame = await boundary.toImage();
      final bytes = await frame.toByteData(format: ui.ImageByteFormat.png);
      frame.dispose();
      final jpg = image.encodeJpg(
        image.decodePng(bytes!.buffer.asUint8List())!,
        quality: 85,
      );
      final file = File(
        'artifacts/reports/verification/frontend-toolbar-round/settings/$name.jpg',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(jpg);
    });

Finder choice(String label) => find.byWidgetPredicate(
  (widget) => widget is SettingChoice && widget.label == label,
);

void checkRow(WidgetTester tester, String label) {
  final row = choice(label);
  final labelRect = tester.getRect(
    find.descendant(of: row, matching: find.text(label)),
  );
  final button = find.descendant(of: row, matching: find.byType(TextButton));
  final buttonRect = tester.getRect(button);
  final rowRect = tester.getRect(row);
  expect(labelRect.center.dy, closeTo(buttonRect.center.dy, .01));
  expect(labelRect.right, lessThanOrEqualTo(buttonRect.left));
  expect(buttonRect.right, lessThanOrEqualTo(rowRect.right));
  expect(buttonRect.height, greaterThanOrEqualTo(44));
  expect(
    find.descendant(of: row, matching: find.byIcon(LucideIcons.chevronDown)),
    findsOneWidget,
  );
  final style = tester.widget<TextButton>(button).style;
  // Theme constrains the hit area; the actual button follows its text width.
  expect(buttonRect.width, lessThan(rowRect.width * .65));
  expect(style?.fixedSize, isNull);
}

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

  testWidgets(
    'long press assignments persist without switching the active tool',
    (tester) async {
      tester.view.physicalSize = const Size(390, 850);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': 'dark', 'toolbarDock': 'top'});
      await repo.createNotebook('长按同行');
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('长按同行'));
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final selected = canvas.coordinator.pencilTool;
      final lasso = find.byWidgetPredicate(
        (w) => w is InputToolButton && w.label == '圈选',
      );
      await tester.ensureVisible(lasso);
      await tester.longPress(lasso);
      await tester.pumpAndSettle();
      expect(canvas.coordinator.pencilTool, selected);
      checkRow(tester, 'Pencil / 鼠标');
      checkRow(tester, '单指工具');
      await capture(tester, boundary, 'long-press-dark-390-1.6');
      await tester.tap(find.byTooltip('Pencil / 鼠标'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移动').last);
      await tester.pumpAndSettle();
      expect(repo.settings['pencilTool'], 'move');
      await tester.tap(find.byTooltip('单指工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('禁用单指').last);
      await tester.pumpAndSettle();
      expect(repo.settings['fingerTool'], 'disabled');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  for (final dark in [false, true]) {
    for (final scenario in [(390.0, 1.6), (1100.0, 1.0)]) {
      final (width, scale) = scenario;
      final suffix = '${dark ? "dark" : "light"}-${width.toInt()}-$scale';
      void configure(WidgetTester tester) {
        tester.view.physicalSize = Size(width, 850);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }

      for (final drawer in [false, true]) {
        testWidgets('inline settings ${drawer ? "drawer" : "screen"} $suffix', (
          tester,
        ) async {
          configure(tester);
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
          final boundary = GlobalKey();
          if (drawer) {
            await repo.createNotebook('同行设置');
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: NotesApp(repository: repo),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('同行设置'));
            await tester.pumpAndSettle();
            final editor = tester.state(find.byType(EditorScreen)) as dynamic;
            await editor.openSettings();
          } else {
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: ThemeData(
                    brightness: dark ? Brightness.dark : Brightness.light,
                    fontFamily: 'NotoSansSC',
                  ),
                  home: base.SettingsScreen(repository: repo),
                ),
              ),
            );
          }
          await tester.pumpAndSettle();
          final prefix = '${drawer ? "drawer" : "screen"}-$suffix';
          expect(find.byTooltip('单指工具'), findsNothing);
          expect(find.byTooltip('普通橡皮擦'), findsNothing);
          for (final label in ['灵敏度', '吸附角度步长', '浮动工具栏停靠', '外观']) {
            if (choice(label).evaluate().isEmpty) {
              await tester.scrollUntilVisible(
                choice(label),
                260,
                scrollable: find
                    .descendant(
                      of: find.byType(base.SettingsScreen),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              );
            }
            await tester.ensureVisible(choice(label));
            await tester.pumpAndSettle();
            checkRow(tester, label);
          }
          await capture(tester, boundary, '$prefix-appearance');
          await tester.tap(find.byTooltip('外观'));
          await tester.pumpAndSettle();
          expect(
            find.byType(BackdropFilter),
            drawer ? findsNWidgets(3) : findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('card-menu-items')),
            findsOneWidget,
          );
          await capture(tester, boundary, '$prefix-appearance-menu');
          await tester.tap(find.text('跟随系统').last);
          await tester.pumpAndSettle();
          expect(repo.settings['theme'], 'system');
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await repo.close();
        });
      }

      testWidgets('inline tool assignments $suffix', (tester) async {
        configure(tester);
        final boundary = GlobalKey();
        final changes = <Map<String, dynamic>>[];
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                fontFamily: 'NotoSansSC',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 308,
                    child: NoteGlassSurface(
                      radius: 26,
                      child: ToolProperties(
                        tool: InputTool.lasso,
                        settings: const {},
                        pencil: InputTool.lasso,
                        finger: InputTool.disabled,
                        onChanged: changes.add,
                        onClose: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        checkRow(tester, 'Pencil / 鼠标');
        checkRow(tester, '单指工具');
        await capture(tester, boundary, 'properties-$suffix');
        await tester.tap(find.byTooltip('单指工具'));
        await tester.pumpAndSettle();
        await capture(tester, boundary, 'properties-$suffix-menu');
        await tester.tap(find.text('书写笔'));
        await tester.pumpAndSettle();
        expect(changes, [
          {'fingerTool': 'pen'},
        ]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    }
  }
}

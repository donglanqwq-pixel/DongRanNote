import 'dart:async';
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
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/settings_base.dart' as settings;

import 'support/font_fixtures.dart';

class _SlowNotebookStore extends MemoryKeyValueStore {
  Completer<void>? gate;
  int noteWrites = 0;

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (gate != null && writes.keys.any((key) => key.startsWith('notebook/'))) {
      noteWrites++;
      await gate!.future;
    }
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  testWidgets('quiet prebuild retains layout without a hidden input surface', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('Retained panel');
    final settingsPanel = find.byKey(
      const ValueKey('editor-settings-panel'),
      skipOffstage: false,
    );
    final workspace = find.byKey(
      const ValueKey('page-workspace-viewport'),
      skipOffstage: false,
    );
    const navigation = ValueKey('page-navigation-list');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    // Settle can advance past the first idle timer before the stylus is down.
    await tester.pump(const Duration(milliseconds: 100));
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final pen = await tester.startGesture(
      const Offset(400, 300),
      kind: ui.PointerDeviceKind.stylus,
    );
    try {
      await tester.pump(const Duration(seconds: 1));
      expect(canvas.coordinator.isPencilDown, isTrue);
      expect(settingsPanel, findsNothing);
      expect(workspace, findsNothing);
      await pen.up();
      for (
        var tick = 0;
        tick < 11 && settingsPanel.evaluate().isEmpty;
        tick++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(settingsPanel, findsOneWidget);
      expect(workspace, findsNothing);
      for (var tick = 0; tick < 7 && workspace.evaluate().isEmpty; tick++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(workspace, findsOneWidget);
      expect(find.byKey(navigation, skipOffstage: false), findsNothing);
      expect(settingsPanel.hitTestable(), findsNothing);
      expect(workspace.hitTestable(), findsNothing);
      final settingsState = tester.state(
        find.byType(settings.SettingsScreen, skipOffstage: false),
      );
      final workspaceLayout = tester.renderObject(workspace);
      final state = tester.state(find.byType(EditorScreen)) as dynamic;
      await state.openSettings();
      await tester.pumpAndSettle();
      expect(
        tester.state(find.byType(settings.SettingsScreen)),
        same(settingsState),
      );
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(find.byType(settings.SettingsScreen), findsNothing);
      expect(settingsPanel, findsOneWidget);

      await tester.tap(find.byTooltip('更多工具'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      await tester.pumpAndSettle();
      expect(tester.renderObject(workspace), same(workspaceLayout));
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      expect(find.byKey(navigation), findsOneWidget);
      await tester.tap(find.byTooltip('关闭笔记与页面'));
      await tester.pumpAndSettle();
      expect(workspace, findsOneWidget);
      expect(workspace.hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    }
  });

  Future<void> capture(
    WidgetTester tester,
    GlobalKey boundary,
    String name,
  ) async {
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final bytes = img.encodeJpg(
        img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: rgba!.buffer,
          numChannels: 4,
        ),
        quality: 72,
      );
      final file = File('artifacts/reports/verification/menu-latency-20261117/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      image.dispose();
    });
  }

  for (final narrow in [false, true]) {
    {
      testWidgets(
        'settings and menus paint while note write waits (narrow=$narrow)',
        (tester) async {
          tester.view.physicalSize = narrow
              ? const Size(390, 844)
              : const Size(1100, 850);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.5 : 1;
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.runAsync(() async {
            await (FontLoader('sans-serif')..addFont(
                  loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
                ))
                .load();
            await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                  rootBundle.load(
                    'packages/lucide_icons_flutter/assets/lucide.ttf',
                  ),
                ))
                .load();
          });
          final store = _SlowNotebookStore();
          final repo = await LibraryRepository.open(store: store);
          final note = await repo.createNotebook('Panel latency');
          await repo.saveSettings({'theme': narrow ? 'dark' : 'light'});
          final boundary = GlobalKey();
          try {
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildNoteTheme(
                    narrow ? Brightness.dark : Brightness.light,
                  ),
                  home: EditorScreen(repository: repo, notebook: note),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final dynamic state = tester.state(find.byType(EditorScreen));
            final editor = tester
                .widget<NoteCanvas>(find.byType(NoteCanvas))
                .editor;
            editor.addObject(
              NoteObject(
                id: 'pending',
                type: ObjectType.text,
                text: 'Latest edit',
              ),
            );
            var opened = false;
            unawaited(
              (state.openSettings() as Future<void>).then((_) => opened = true),
            );
            await tester.pump();
            expect(opened, isTrue);
            expect(
              find.byKey(const ValueKey('editor-settings-panel')),
              findsOneWidget,
            );
            expect(
              repo.notebook(note.id)!.pages.first.objects,
              isEmpty,
              reason:
                  'Opening settings does not force a premature content save',
            );
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('关闭设置'));
            await tester.pumpAndSettle();

            store.gate = Completer<void>();
            await tester.pump(const Duration(minutes: 2));
            await tester.pump();
            expect(store.noteWrites, 1);
            opened = false;
            unawaited(
              (state.openSettings() as Future<void>).then((_) => opened = true),
            );
            await tester.pump();
            expect(
              opened,
              isTrue,
              reason: 'First frame must not wait for notebook storage',
            );
            final panel = find.byKey(const ValueKey('editor-settings-panel'));
            final tag = '${narrow ? 'dark-narrow-large' : 'light-wide'}-motion';
            final frameRecords = <String>[];
            var previousLeft = -tester.getSize(panel).width;
            for (final milliseconds in [
              0,
              16,
              32,
              48,
              64,
              80,
              96,
              112,
              128,
              144,
              160,
              176,
              192,
            ]) {
              if (milliseconds != 0) {
                await tester.pump(const Duration(milliseconds: 16));
              }
              final rect = tester.getRect(panel);
              expect(rect.left, greaterThanOrEqualTo(previousLeft - .01));
              expect(rect.left, lessThanOrEqualTo(.01));
              expect(
                rect.right,
                lessThanOrEqualTo(tester.view.physicalSize.width + .01),
              );
              frameRecords.add(
                'open ${milliseconds}ms left=${rect.left.toStringAsFixed(2)} right=${rect.right.toStringAsFixed(2)}',
              );
              previousLeft = rect.left;
              if ([0, 16, 96, 192].contains(milliseconds)) {
                await capture(tester, boundary, '$tag-open-$milliseconds');
              }
            }
            expect(tester.getRect(panel).left, closeTo(0, .01));
            expect(store.gate!.isCompleted, isFalse);
            await capture(
              tester,
              boundary,
              'settings-${narrow ? 'dark-narrow-large' : 'light-wide'}',
            );
            final drawerState = tester.state(
              find.byType(settings.SettingsScreen),
            );
            await tester.tap(find.byTooltip('关闭设置'));
            await tester.pump();
            {
              var lastLeft = 0.0;
              for (var frame = 1; frame <= 3; frame++) {
                await tester.pump(const Duration(milliseconds: 16));
                final left = tester.getRect(panel).left;
                expect(left, lessThanOrEqualTo(lastLeft + .01));
                frameRecords.add(
                  'close ${frame * 16}ms left=${left.toStringAsFixed(2)}',
                );
                lastLeft = left;
              }
              await capture(tester, boundary, '$tag-close-48');
              expect(
                find.ancestor(
                  of: panel,
                  matching: find.byWidgetPredicate(
                    (widget) => widget is IgnorePointer && widget.ignoring,
                  ),
                ),
                findsWidgets,
              );
              // Reverse the same retained drawer before its exit completes.
              unawaited(state.openSettings() as Future<void>);
              await tester.pump();
              expect(panel, findsOneWidget);
              expect(
                tester.state(find.byType(settings.SettingsScreen)),
                same(drawerState),
              );
              expect(tester.getRect(panel).left, closeTo(lastLeft, .01));
              for (var frame = 1; frame <= 12; frame++) {
                await tester.pump(const Duration(milliseconds: 16));
                expect(panel, findsOneWidget);
                final left = tester.getRect(panel).left;
                expect(left, greaterThanOrEqualTo(lastLeft - .01));
                expect(left, lessThanOrEqualTo(.01));
                frameRecords.add(
                  'reopen ${frame * 16}ms left=${left.toStringAsFixed(2)} count=1',
                );
                lastLeft = left;
                await capture(tester, boundary, '$tag-reopen-${frame * 16}');
              }
              await tester.pumpAndSettle();
              expect(panel, findsOneWidget);
              expect(tester.getRect(panel).left, closeTo(0, .01));
              await capture(tester, boundary, '$tag-reopen-settled');
              await tester.tap(find.byTooltip('关闭设置'));
              await tester.pump();
              var exitLeft = 0.0;
              for (var frame = 0; frame <= 8; frame++) {
                if (frame > 0) {
                  await tester.pump(const Duration(milliseconds: 16));
                }
                if (frame < 8) {
                  expect(panel, findsOneWidget);
                  final left = tester.getRect(panel).left;
                  expect(left, lessThanOrEqualTo(exitLeft + .01));
                  exitLeft = left;
                  expect(
                    find.ancestor(
                      of: panel,
                      matching: find.byWidgetPredicate(
                        (widget) => widget is IgnorePointer && widget.ignoring,
                      ),
                    ),
                    findsOneWidget,
                  );
                  expect(
                    find.ancestor(
                      of: panel,
                      matching: find.byWidgetPredicate(
                        (widget) => widget is ExcludeFocus && widget.excluding,
                      ),
                    ),
                    findsOneWidget,
                  );
                  frameRecords.add(
                    'full-close ${frame * 16}ms left=${left.toStringAsFixed(2)} count=1 inert=true',
                  );
                } else {
                  expect(panel, findsNothing);
                  expect(find.byType(settings.SettingsScreen), findsNothing);
                  frameRecords.add('full-close 128ms count=0');
                }
                await capture(
                  tester,
                  boundary,
                  '$tag-full-close-${frame * 16}',
                );
              }
              await tester.pumpAndSettle();
            }
            await tester.runAsync(
              () => File(
                'artifacts/reports/verification/menu-latency-20261117/$tag-frames.txt',
              ).writeAsString(frameRecords.join('\n')),
            );
            expect(store.gate!.isCompleted, isFalse);
            await tester.ensureVisible(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('更多工具'));
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.byTooltip('文件'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('文件'));
            await tester.pumpAndSettle();
            expect(find.text('导出可编辑笔记'), findsOneWidget);
            await tester.tapAt(const Offset(20, 600));
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.byTooltip('笔记与页面'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('笔记与页面'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('页面导航'));
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('page-navigation-rail')),
              findsOneWidget,
            );
            await state.changeEraser();
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('inline-eraser-properties')),
              findsOneWidget,
            );
            expect(store.gate!.isCompleted, isFalse);
            expect(tester.takeException(), isNull);
          } finally {
            store.gate?.complete();
            await tester.pumpAndSettle();
            await tester.pumpWidget(const SizedBox());
            await repo.close();
          }
        },
      );
    }
  }

  testWidgets('settings preserves pending brush save and failure barrier', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final note = await repo.createNotebook('Brush barrier');
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final dynamic state = tester.state(find.byType(EditorScreen));
      await state.changeBrush(
        const BrushPreset(width: 7, pressureEnabled: false),
      );
      store.failNextCommit = true;
      await state.openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(settings.SettingsScreen), findsNothing);
      expect(find.text('工具属性未保存，请重试'), findsOneWidget);
      await state.openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(settings.SettingsScreen), findsOneWidget);
      expect((repo.settings['currentBrush'] as Map)['width'], 7);
      expect((repo.settings['currentBrush'] as Map)['pressureEnabled'], false);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    }
  });
}

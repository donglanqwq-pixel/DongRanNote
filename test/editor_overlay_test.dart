import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  Future<LibraryRepository> mount(
    WidgetTester tester, {
    required double width,
    required String dock,
    required Brightness brightness,
    GlobalKey? capture,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
    await repo.saveSettings({'toolbarDock': dock, 'theme': brightness.name});
    final empty = await repo.createNotebook('工具区避让');
    final note = empty.copyWith(
      pages: [
        empty.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'shape',
              type: ObjectType.shape,
              position: const Offset(40, 40),
              width: 220,
              height: 100,
            ),
          ],
        ),
      ],
    );
    await repo.saveNotebook(note);
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness),
          home: EditorScreen(repository: repo, notebook: note),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> capture(
    WidgetTester tester,
    GlobalKey key,
    String name, {
    String directory = 'editor-overlays',
    double pixelRatio = 1,
  }) => tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage(pixelRatio: pixelRatio);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('artifacts/reports/verification/$directory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });

  for (final width in [390.0, 1100.0]) {
    for (final dock in ['top', 'bottom', 'left', 'right']) {
      testWidgets(
        'selection avoids real primary surface through expansion and drag $width $dock',
        (tester) async {
          final key = GlobalKey();
          final repo = await mount(
            tester,
            width: width,
            dock: dock,
            brightness: width == 390 ? Brightness.dark : Brightness.light,
            capture: key,
          );
          final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
          canvas.editor.selectIds({'shape'});
          await tester.pumpAndSettle();
          void verify() {
            final toolbar = tester.getRect(
              find.byKey(const ValueKey('floating-toolbar')),
            );
            final selection = tester.getRect(
              find.byKey(const ValueKey('selection-toolbar-surface')),
            );
            expect(
              selection.overlaps(toolbar.inflate(7.9)),
              false,
              reason:
                  'selection=$selection primary=$toolbar dock=$dock width=$width',
            );
            expect(selection.left, greaterThanOrEqualTo(11.99));
            expect(selection.right, lessThanOrEqualTo(width - 11.99));
            expect(selection.top, greaterThanOrEqualTo(55.99));
            expect(selection.bottom, lessThanOrEqualTo(798.01));
            expect(tester.takeException(), isNull);
          }

          Future<void> frames(int count) async {
            for (var i = 0; i < count; i++) {
              await tester.pump(const Duration(milliseconds: 16));
              verify();
            }
          }

          verify();
          await capture(tester, key, '$width-$dock-folded');
          await tester.ensureVisible(find.byTooltip('更多工具'));
          await tester.tap(find.byTooltip('更多工具'));
          await frames(18);
          await capture(tester, key, '$width-$dock-expanded');
          final drag = await tester.startGesture(
            tester.getCenter(find.byKey(const ValueKey('toolbar-drag-handle'))),
          );
          for (final point in [
            Offset(width / 2, 220),
            Offset(width - 25, 410),
            Offset(width / 2, 700),
          ]) {
            await drag.moveTo(point);
            await frames(16);
          }
          await drag.up();
          await tester.pumpAndSettle();
          verify();
          await capture(tester, key, '$width-$dock-dragged');
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await repo.close();
        },
      );
    }
  }

  testWidgets(
    'selection toolbar follows viewport-only pan and zoom without reselecting',
    (tester) async {
      final key = GlobalKey();
      final repo = await mount(
        tester,
        width: 1100,
        dock: 'top',
        brightness: Brightness.light,
        capture: key,
      );
      final canvasFinder = find.byType(NoteCanvas);
      final canvas = tester.widget<NoteCanvas>(canvasFinder);
      final state = tester.state<NoteCanvasState>(canvasFinder);
      final editor = canvas.editor;
      canvas.viewport.setTransform(
        translation: const Offset(300, 330),
        scale: 1,
      );
      editor.selectIds({'shape'});
      await tester.pumpAndSettle();

      final surface = find.byKey(const ValueKey('selection-toolbar-surface'));
      final selectionRevision = editor.selectionRevision;
      final originalObjects = editor.page.objects.toList();
      final originalBounds = editor.selectionBounds!;
      var editorNotifications = 0;
      void onEditorChanged() => editorNotifications++;
      editor.addListener(onEditorChanged);
      final labels = find
          .descendant(of: surface, matching: find.byType(Tooltip))
          .evaluate()
          .map((element) => (element.widget as Tooltip).message)
          .toList();
      expect(labels, containsAll(['创建副本', '复制到笔记内剪贴板', '保存为素材']));

      void verifyContents() {
        expect(surface, findsOneWidget);
        expect(
          find.descendant(of: surface, matching: find.text('已选 1')),
          findsOneWidget,
        );
        expect(
          find
              .descendant(of: surface, matching: find.byType(Tooltip))
              .evaluate()
              .map((element) => (element.widget as Tooltip).message),
          orderedEquals(labels),
        );
        expect(editor.selectionRevision, selectionRevision);
        expect(editor.selectedObjects.map((object) => object.id), ['shape']);
        expect(editor.page.objects, orderedEquals(originalObjects));
        expect(editor.selectionBounds, originalBounds);
        expect(editorNotifications, 0);
        expect(tester.takeException(), isNull);
      }

      void verifyAnchor() {
        final rect = tester.getRect(surface);
        final bounds = editor.selectionBounds!;
        final canvasOrigin = tester.getTopLeft(canvasFinder);
        final topLeft = canvasOrigin + state.pageToScreen(bounds.topLeft);
        final bottomRight =
            canvasOrigin + state.pageToScreen(bounds.bottomRight);
        expect(rect.center.dx, closeTo((topLeft.dx + bottomRight.dx) / 2, .1));
        expect(rect.bottom, closeTo(topLeft.dy - 10, .1));
      }

      Future<void> follow(VoidCallback change, String name) async {
        final before = tester.getRect(surface);
        change();
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          verifyContents();
        }
        await tester.pumpAndSettle();
        verifyContents();
        verifyAnchor();
        expect(
          (tester.getRect(surface).center - before.center).distance,
          greaterThan(10),
        );
        await capture(
          tester,
          key,
          name,
          directory: 'mobile-performance',
          pixelRatio: .6,
        );
      }

      verifyContents();
      verifyAnchor();
      await capture(
        tester,
        key,
        'selection-viewport-before',
        directory: 'mobile-performance',
        pixelRatio: .6,
      );
      await follow(
        () => canvas.viewport.pan(const Offset(80, 70)),
        'selection-viewport-after-pan',
      );
      await follow(
        () => canvas.viewport.zoomAt(Offset.zero, 1.15),
        'selection-viewport-after-zoom',
      );
      editor.removeListener(onEditorChanged);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  for (final native in [false, true]) {
    testWidgets(
      'double tap feedback coalesces and uses native when handled=$native',
      (tester) async {
        final calls = <String>[];
        const channel = MethodChannel('lightweight_notes/pencil');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              if (call.method == 'capabilities') {
                return <String, Object>{
                  'platformSupported': native,
                  'doubleTap': true,
                };
              }
              if (call.method == 'showToolSwitch') return native;
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        final key = GlobalKey();
        final repo = await mount(
          tester,
          width: 390,
          dock: 'top',
          brightness: Brightness.dark,
          capture: key,
        );
        final coordinator = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .coordinator;
        coordinator.selectPencilTool(InputTool.lasso);
        coordinator.pencilDoubleTap();
        await tester.pumpAndSettle();
        final notice = find.byKey(const ValueKey('tool-switch-notice'));
        expect(calls.where((c) => c == 'showToolSwitch'), hasLength(1));
        expect(notice, native ? findsNothing : findsOneWidget);
        if (!native) {
          expect(
            tester
                .widget<Icon>(
                  find.descendant(of: notice, matching: find.byType(Icon)),
                )
                .icon,
            LucideIcons.eraser,
          );
          await capture(tester, key, 'tool-switch-eraser');
        }
        coordinator.pencilDoubleTap();
        await tester.pumpAndSettle();
        expect(coordinator.pencilTool, InputTool.lasso);
        expect(notice, native ? findsNothing : findsOneWidget);
        if (!native) {
          expect(
            tester
                .widget<Icon>(
                  find.descendant(of: notice, matching: find.byType(Icon)),
                )
                .icon,
            LucideIcons.lassoSelect,
          );
          await capture(tester, key, 'tool-switch-lasso');
        }
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(calls, contains('hideToolSwitch'));
        await repo.close();
        expect(tester.takeException(), isNull);
      },
    );
  }
}

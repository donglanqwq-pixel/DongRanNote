import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/selection_toolbar_layout.dart';
import 'package:lightweight_notes/ui/selection_toolbar_motion.dart';
import 'package:lightweight_notes/ui/toolbar_geometry.dart';
import 'package:lightweight_notes/ui/toolbar_connected_glass.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;
import 'package:lightweight_notes/ui/floating_toolbar.dart';

import 'support/font_fixtures.dart';

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    final file = File(
      'artifacts/reports/verification/frontend-toolbar-round/selection/$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(img.decodePng(bytes)!, quality: 85));
    image.dispose();
  });
}

void main() {
  for (final (width, brightness) in [
    (390.0, Brightness.dark),
    (1100.0, Brightness.light),
  ]) {
    testWidgets(
      'image edit stays anchored and commits before the next edit $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 32, bottom: 20);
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
        await repo.saveSettings({'toolbarDock': width < 500 ? 'right' : 'top'});
        final asset = await repo.putAsset(
          img.encodePng(img.Image(width: 48, height: 32)),
          filename: 'selection.png',
          mimeType: 'image/png',
        );
        final image = NoteObject(
          id: 'picture',
          type: ObjectType.image,
          position: const Offset(80, 290),
          width: 140,
          height: 92,
          assetId: asset.id,
        );
        final note = Notebook(
          id: 'picture-note',
          title: '图片',
          pages: [
            NotePage(id: 'p', objects: [image]),
          ],
        );
        await repo.saveNotebook(note);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: EditorScreen(repository: repo, notebook: note),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final canvas = find.byType(NoteCanvas);
        final editor = tester.widget<NoteCanvas>(canvas).editor;
        editor.selectIds([image.id]);
        await tester.pumpAndSettle();
        final source = find.byTooltip('对象属性');
        await tester.ensureVisible(source);
        await tester.pumpAndSettle();
        final origin = ModalRoute.of(tester.element(source));
        await tester.tap(source);
        await tester.pumpAndSettle();
        final dialog = find.byType(NoteDialog);
        final glass = find.byType(ConnectedToolbarGlass);
        expect(ModalRoute.of(tester.element(dialog)), same(origin));
        final geometry = tester
            .widget<ConnectedToolbarGlass>(glass)
            .geometry()!;
        expect(
          (geometry.anchor - tester.getCenter(source)).distance,
          lessThan(1),
        );
        if (width < 500) {
          final mainBar = find.byKey(
            tester
                .widget<FloatingToolbar>(find.byType(FloatingToolbar))
                .geometry!
                .surfaceKey,
          );
          expect(
            geometry.panel.overlaps(tester.getRect(mainBar).inflate(7)),
            isFalse,
          );
        }
        final opacity = find.byKey(const ValueKey('object-opacity'));
        await tester.ensureVisible(opacity);
        await tester.pumpAndSettle();
        expect(opacity.hitTestable(), findsOneWidget);
        expect(editor.undoCount, 0);
        tester.widget<Slider>(opacity).onChanged!(.7);
        await tester.pump();
        tester.widget<Slider>(opacity).onChanged!(.5);
        await tester.pumpAndSettle();
        expect(editor.selectedObjects.single.opacity, .5);
        expect(editor.undoCount, 0);
        await capture(
          tester,
          boundary,
          'properties-${width.toInt()}-${brightness.name}',
        );

        final point =
            [
              const Offset(22, 196),
              const Offset(22, 630),
              const Offset(22, 710),
            ].firstWhere(
              (point) =>
                  !geometry.toolbar.contains(point) &&
                  !geometry.panel.contains(point),
            );
        final finger = await tester.startGesture(point);
        expect(editor.hasTransaction, isFalse);
        expect(editor.undoCount, 1);
        await finger.up();
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        editor.addObject(
          NoteObject(
            id: 'later',
            type: ObjectType.shape,
            position: const Offset(70, 450),
            width: 60,
            height: 40,
          ),
        );
        editor.undo();
        expect(editor.page.objects.single.opacity, .5);
        editor.undo();
        expect(editor.page.objects.single.opacity, 1);
        expect(tester.takeException(), isNull);

        editor.selectIds([image.id]);
        await tester.pumpAndSettle();
        final crop = find.byTooltip('再次裁剪图片');
        Future<void> finishCropLoad() async {
          final pending = find.byType(CircularProgressIndicator);
          for (
            var frame = 0;
            frame < 60 && pending.evaluate().isNotEmpty;
            frame++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(pending, findsNothing);
        }

        await tester.ensureVisible(crop);
        await tester.pumpAndSettle();
        await tester.tap(crop);
        await tester.pump();
        final spinner = find.byType(CircularProgressIndicator);
        expect(spinner, findsOneWidget);
        final previewSlot = find.descendant(
          of: dialog,
          matching: find.byType(AnimatedSize),
        );
        final loadingHeight = tester.getSize(previewSlot).height;
        ConnectedToolbarGeometry cropFrame() =>
            tester.widget<ConnectedToolbarGlass>(glass).geometry()!;
        for (
          var frame = 0;
          frame < 60 && spinner.evaluate().isNotEmpty;
          frame++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(spinner, findsNothing);
        expect(tester.getSize(previewSlot).height, loadingHeight);
        final beforePreview = cropFrame();
        await tester.pump(const Duration(milliseconds: 96));
        final duringPreview = cropFrame();
        final intermediateHeight = tester.getSize(previewSlot).height;
        expect(intermediateHeight, greaterThan(loadingHeight));
        expect(
          duringPreview.panel.height,
          greaterThanOrEqualTo(beforePreview.panel.height),
        );
        if (width < 500) {
          expect(
            duringPreview.panel.height,
            greaterThan(beforePreview.panel.height),
          );
        }
        expect(duringPreview.anchor, beforePreview.anchor);
        await capture(
          tester,
          boundary,
          'crop-preview-enter-${width.toInt()}-${brightness.name}',
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSize(previewSlot).height,
          greaterThan(intermediateHeight),
        );
        expect(
          cropFrame().panel.height,
          greaterThanOrEqualTo(duringPreview.panel.height),
        );
        expect(cropFrame().anchor, beforePreview.anchor);
        await capture(
          tester,
          boundary,
          'crop-preview-ready-${width.toInt()}-${brightness.name}',
        );
        expect(ModalRoute.of(tester.element(find.text('裁剪图片'))), same(origin));
        expect(
          (tester.widget<ConnectedToolbarGlass>(glass).geometry()!.anchor -
                  tester.getCenter(crop))
              .distance,
          lessThan(1),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(8, 180));
        await mouse.moveTo(tester.getCenter(crop));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('再次裁剪图片'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(find.byTooltip('排列与对齐'), findsNothing);
        await tester.ensureVisible(crop);
        await tester.pumpAndSettle();
        await tester.tap(crop);
        await tester.pump();
        await finishCropLoad();
        await tester.pumpAndSettle();
        final cropTitle = find.text('裁剪图片');
        expect(cropTitle.hitTestable(), findsOneWidget);
        final bar = find.byKey(
          tester
              .widget<FloatingToolbar>(find.byType(FloatingToolbar))
              .geometry!
              .surfaceKey,
        );
        ConnectedToolbarGeometry frame() =>
            tester.widget<ConnectedToolbarGlass>(glass).geometry()!;
        final before = frame();

        await tester.tap(source);
        await tester.pump();
        expect(frame().panel, before.panel);
        expect(frame().anchor, before.anchor);
        for (final trigger in [source, crop]) {
          final button = tester.widget<IconButton>(
            find.ancestor(of: trigger, matching: find.byType(IconButton)).first,
          );
          expect(
            button.style?.overlayColor?.resolve({WidgetState.hovered}),
            Colors.transparent,
          );
        }
        expect(cropTitle.hitTestable(), findsNothing);
        expect(opacity.hitTestable(), findsNothing);
        final sampled = <ConnectedToolbarGeometry>[];
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final current = frame();
          sampled.add(current);
          if (current.hasPanel) {
            expect(
              current.panel.overlaps(tester.getRect(bar).inflate(7)),
              isFalse,
            );
            expect(current.panel.overlaps(current.toolbar), isFalse);
            final gap = current.panel.top > current.toolbar.bottom
                ? current.panel.top - current.toolbar.bottom
                : current.toolbar.top - current.panel.bottom;
            expect(gap, closeTo(28, .01));
          }
        }
        expect(
          sampled.map((state) => state.panel).toSet().length,
          greaterThan(3),
        );
        final middle = frame();
        if (width >= 500) {
          expect(
            middle.anchor.dx,
            inExclusiveRange(
              math.min(before.anchor.dx, tester.getCenter(source).dx),
              math.max(before.anchor.dx, tester.getCenter(source).dx),
            ),
          );
          expect(middle.panel.height, isNot(before.panel.height));
        }
        await capture(
          tester,
          boundary,
          'switch-${width.toInt()}-${brightness.name}-96ms',
        );
        await tester.tap(crop);
        await tester.pump();
        expect(frame().panel, middle.panel);
        expect(frame().anchor, middle.anchor);
        expect(cropTitle.hitTestable(), findsNothing);
        // The incoming crop may need another raster decode after retargeting.
        await tester.pump(const Duration(milliseconds: 220));
        await finishCropLoad();
        await tester.pumpAndSettle();
        expect(frame().panel.topLeft, before.panel.topLeft);
        expect(frame().anchor, before.anchor);
        expect(cropTitle.hitTestable(), findsOneWidget);
        expect(editor.hasTransaction, isFalse);
        if (width >= 500) {
          await tester.pump();
          await tester.tap(source);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 96));
          expect(opacity.hitTestable(), findsNothing);
          await tester.pumpAndSettle();
          expect(cropTitle, findsNothing);
          expect(opacity.hitTestable(), findsOneWidget);
          expect(
            (frame().anchor - tester.getCenter(source)).distance,
            lessThan(1),
          );
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(canvas, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }

  for (final width in [390.0, 1100.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('selection equal cells types $width ${brightness.name}', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          left: 12,
          top: 44,
          right: 18,
          bottom: 34,
        );
        tester.view.viewPadding = const FakeViewPadding(
          left: 12,
          top: 44,
          right: 18,
          bottom: 34,
        );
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
        final empty = await repo.createNotebook('选区间距');
        final note = empty.copyWith(
          pages: [
            empty.pages.first.copyWith(
              objects: [
                for (final type in ObjectType.values)
                  NoteObject(
                    id: type.name,
                    type: type,
                    position: const Offset(80, 300),
                    width: 120,
                    height: 80,
                  ),
              ],
            ),
          ],
        );
        await repo.saveNotebook(note);
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: EditorScreen(repository: repo, notebook: note),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        final surface = find.byKey(const ValueKey('selection-toolbar-surface'));
        for (final type in ObjectType.values) {
          editor.selectIds([type.name]);
          await tester.pumpAndSettle();
          final buttons = find.descendant(
            of: surface,
            matching: find.byType(IconButton),
          );
          final centers = buttons
              .evaluate()
              .map((e) => tester.getCenter(find.byWidget(e.widget)).dx)
              .toList();
          expect(centers.length, greaterThanOrEqualTo(6));
          expect(find.byTooltip('排列与对齐'), findsNothing);
          for (var i = 1; i < centers.length; i++) {
            expect(centers[i] - centers[i - 1], closeTo(44, .01));
          }
          for (final element in buttons.evaluate()) {
            final button = element.widget as IconButton;
            final style = IconButtonTheme.of(element).style!
                .merge(button.style);
            expect(style.minimumSize!.resolve({}), const Size.square(32));
            expect(style.maximumSize!.resolve({}), const Size.square(32));
            expect(tester.getSize(find.byWidget(button)).width, 44);
            final icon = button.icon as Icon;
            expect(
              icon.size ??
                  IconButtonTheme.of(element).style!.iconSize!.resolve({}),
              20,
            );
          }
          final rect = tester.getRect(surface);
          expect(rect.left, greaterThanOrEqualTo(24));
          expect(rect.right, lessThanOrEqualTo(width - 30));
          expect(rect.height, 48);
          if (type == ObjectType.ink) {
            expect(find.byTooltip('笔画改色'), findsOneWidget);
          }
          if (type == ObjectType.image) {
            expect(find.byTooltip('再次裁剪图片'), findsOneWidget);
            expect(find.byTooltip('替换图片'), findsOneWidget);
          }
          if (type == ObjectType.text &&
              width == 1100 &&
              brightness == Brightness.light) {
            final source = find.byTooltip('编辑文字');
            final route = ModalRoute.of(tester.element(source));
            await tester.ensureVisible(source);
            await tester.pumpAndSettle();
            await tester.tap(source);
            await tester.pumpAndSettle();
            final field = find.byKey(const ValueKey('text-content'));
            expect(field.hitTestable(), findsOneWidget);
            expect(ModalRoute.of(tester.element(field)), same(route));
            final glass = find.byType(ConnectedToolbarGlass);
            expect(
              (tester.widget<ConnectedToolbarGlass>(glass).geometry()!.anchor -
                      tester.getCenter(source))
                  .distance,
              lessThan(1),
            );
            await tester.enterText(field, '浮层内编辑');
            final controller = tester.widget<TextField>(field).controller!;
            controller.selection = const TextSelection(
              baseOffset: 0,
              extentOffset: 3,
            );
            tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            await tester.pumpAndSettle();
            await capture(tester, key, 'text-with-keyboard');
            expect(field.hitTestable(), findsOneWidget);
            expect(tester.testTextInput.isVisible, isTrue);
            expect(controller.selection.textInside(controller.text), '浮层内');
            // Selection handles are outside the popover in a TextFieldTapRegion.
            final handle = OverlayEntry(
              builder: (_) => const Positioned(
                left: 18,
                top: 120,
                child: TextFieldTapRegion(
                  child: ColoredBox(
                    color: Colors.blue,
                    child: SizedBox.square(dimension: 20),
                  ),
                ),
              ),
            );
            Overlay.of(tester.element(field)).insert(handle);
            await tester.pump();
            await tester.tapAt(const Offset(28, 130));
            handle.remove();
            handle.dispose();
            await tester.pumpAndSettle();
            expect(field, findsOneWidget);
            expect(controller.selection.textInside(controller.text), '浮层内');
            tester.view.resetViewInsets();
            await tester.pumpAndSettle();
            await tester.tap(source);
            await tester.pumpAndSettle();
            expect(field, findsNothing);
            await tester.tap(source);
            await tester.pumpAndSettle();
            expect(tester.widget<TextField>(field).controller!.text, '浮层内编辑');
            await tester.tap(find.text('完成'));
            await tester.pumpAndSettle();
            expect(editor.selectedObjects.single.text, '浮层内编辑');
          }
          await capture(
            tester,
            key,
            '${width.toInt()}-${brightness.name}-${type.name}',
          );
          editor.selectIds([
            type.name,
            type == ObjectType.shape
                ? ObjectType.ink.name
                : ObjectType.shape.name,
          ]);
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byTooltip('排列与对齐'));
          final command = find.byTooltip('排列与对齐');
          final origin = ModalRoute.of(tester.element(command));
          await tester.tap(find.byTooltip('排列与对齐'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('剪切').hitTestable(), findsOneWidget);
          final cut = find.byTooltip('剪切');
          expect(ModalRoute.of(tester.element(cut)), same(origin));
          expect(find.byType(ConnectedToolbarGlass), findsOneWidget);
          ConnectedToolbarGeometry layout() => tester
              .widget<ConnectedToolbarGlass>(find.byType(ConnectedToolbarGlass))
              .geometry()!;
          void expectAttached() {
            final g = layout();
            expect(
              (g.anchor - tester.getCenter(command)).distance,
              lessThan(.01),
            );
            final gap = g.panel.top > g.toolbar.bottom
                ? g.panel.top - g.toolbar.bottom
                : g.toolbar.top - g.panel.bottom;
            expect(gap, closeTo(28, .01));
          }

          expectAttached();
          final icon = tester.widget<IconButton>(
            find.ancestor(of: command, matching: find.byType(IconButton)).first,
          );
          expect(
            icon.style?.foregroundColor?.resolve({}),
            NoteGlassSurface.accentForegroundOf(tester.element(command)),
          );
          if (type == ObjectType.image) {
            if (width == 1100) {
              final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
              final before = layout().anchor;
              canvas.viewport.pan(const Offset(45, 90));
              await tester.pumpAndSettle();
              expect((layout().anchor - before).distance, greaterThan(10));
              expectAttached();
            }
            await capture(
              tester,
              key,
              '${width.toInt()}-${brightness.name}-joined-menu',
            );
          }
          if (type == ObjectType.ink) {
            await tester.tap(command);
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(find.byType(ConnectedToolbarGlass), findsNothing);
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
  testWidgets(
    'selection retargets along safe paths without fades, including reversals',
    (tester) async {
      tester.view.physicalSize = const Size(800, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final geometry = FloatingToolbarGeometry();
      final root = GlobalKey(), captureKey = GlobalKey();
      var y = 300.0;
      var anchor = const Rect.fromLTWH(130, 450, 100, 50);
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: captureKey,
            child: StatefulBuilder(
              builder: (context, setState) {
                change = setState;
                return MediaQuery(
                  data: MediaQuery.of(context),
                  child: Stack(
                    key: root,
                    children: [
                      Positioned(
                        left: 12,
                        top: y,
                        child: FloatingToolbarSurface(
                          key: geometry.surfaceKey,
                          child: const ColoredBox(
                            color: Colors.blue,
                            child: SizedBox(width: 160, height: 56),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: SelectionToolbarMotion(
                          delegate: SelectionToolbarLayout(
                            anchor: anchor,
                            safeInsets: const EdgeInsets.only(
                              top: 44,
                              bottom: 34,
                            ),
                            geometry: geometry,
                            overlay: () =>
                                root.currentContext?.findRenderObject()
                                    as RenderBox?,
                          ),
                          child: const SizedBox(
                            key: ValueKey('selection-probe'),
                            width: 300,
                            height: 48,
                            child: ColoredBox(color: Colors.purple),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final dynamic motion = tester.renderObject(
        find.byKey(const ValueKey('selection-toolbar-motion-layout')),
      );
      void verify() {
        final rect = tester.getRect(
          find.byKey(const ValueKey('selection-probe')),
        );
        final obstacle = Rect.fromLTWH(12, y, 160, 56);
        if ((motion.opacity as double) > 0) {
          expect(rect.overlaps(obstacle.inflate(7.99)), isFalse);
        }
        expect(tester.takeException(), isNull);
      }

      final bar = find.byKey(const ValueKey('selection-probe'));
      final start = tester.getTopLeft(bar);
      change(() => anchor = const Rect.fromLTWH(100, 150, 100, 50));
      await tester.pump();
      final frames = <Offset>[start];
      for (var i = 0; i < 70; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        verify();
        expect(motion.opacity, 1);
        frames.add(tester.getTopLeft(bar));
        if (i == 5 || i == 14 || i == 25) {
          await capture(tester, captureKey, 'continuous-motion-$i');
        }
      }
      expect(frames.last.dy, closeTo(92, 1));
      expect(frames.any((p) => p.dx >= 179.99), isTrue);
      expect(
        frames
            .asMap()
            .entries
            .skip(1)
            .map((entry) => (entry.value - frames[entry.key - 1]).distance)
            .reduce((a, b) => a > b ? a : b),
        lessThan(100),
      );

      // The live obstacle and the intended selection keep changing before each
      // prior transition could finish. Neither can restart an entrance.
      for (var frame = 0; frame < 28; frame++) {
        change(() {
          y = 260 + frame * 5.0;
          if (frame % 5 == 0) {
            anchor = Rect.fromLTWH(160, frame % 10 == 0 ? 450 : 150, 100, 50);
          }
        });
        geometry.invalidate();
        await tester.pump(const Duration(milliseconds: 16));
        verify();
        expect(motion.opacity, 1);
      }
      await tester.pumpAndSettle();
      verify();
      change(() {
        anchor = const Rect.fromLTWH(100, 700, 100, 50);
      });
      await tester.pump();
      verify();
      expect(motion.moving, isTrue);
      expect(motion.opacity, 1);
      await tester.pumpAndSettle();
      verify();
      expect(motion.moving, isFalse);
      await tester.pumpWidget(const SizedBox());
      geometry.dispose();
    },
  );
  testWidgets(
    'continuous geometry advances visible same-side position during drag',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final geometry = FloatingToolbarGeometry();
      final root = GlobalKey();
      var y = 400.0;
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              change = setState;
              return Stack(
                key: root,
                children: [
                  Positioned(
                    left: 12,
                    top: y,
                    child: FloatingToolbarSurface(
                      key: geometry.surfaceKey,
                      child: const SizedBox(width: 366, height: 56),
                    ),
                  ),
                  Positioned.fill(
                    child: SelectionToolbarMotion(
                      delegate: SelectionToolbarLayout(
                        anchor: const Rect.fromLTWH(100, 450, 100, 50),
                        safeInsets: EdgeInsets.zero,
                        geometry: geometry,
                        overlay: () =>
                            root.currentContext?.findRenderObject()
                                as RenderBox?,
                      ),
                      child: const SizedBox(
                        key: ValueKey('follow-probe'),
                        width: 300,
                        height: 48,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final positions = <double>[
        tester.getTopLeft(find.byKey(const ValueKey('follow-probe'))).dy,
      ];
      final dynamic motion = tester.renderObject(
        find.byKey(const ValueKey('selection-toolbar-motion-layout')),
      );
      for (var frame = 0; frame < 18; frame++) {
        change(() => y += 2);
        geometry.invalidate();
        await tester.pump(const Duration(milliseconds: 16));
        final rect = tester.getRect(find.byKey(const ValueKey('follow-probe')));
        positions.add(rect.top);
        expect(
          rect.overlaps(Rect.fromLTWH(12, y, 366, 56).inflate(7.99)),
          isFalse,
        );
        expect(motion.opacity, 1);
        if (frame >= 4) {
          expect(positions.last, greaterThan(positions[positions.length - 4]));
        }
      }
      expect(positions.last - positions.first, greaterThan(15));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      geometry.dispose();
    },
  );
  testWidgets(
    'moving selection releases held focus and rejects keyboard activation',
    (tester) async {
      tester.view.physicalSize = const Size(800, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final geometry = FloatingToolbarGeometry();
      final root = GlobalKey();
      final focus = FocusNode();
      var anchor = const Rect.fromLTWH(100, 450, 100, 50);
      var activations = 0;
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              change = setState;
              return Stack(
                key: root,
                children: [
                  Positioned(
                    left: 12,
                    top: 300,
                    child: FloatingToolbarSurface(
                      key: geometry.surfaceKey,
                      child: const SizedBox(width: 160, height: 56),
                    ),
                  ),
                  Positioned.fill(
                    child: SelectionToolbarMotion(
                      delegate: SelectionToolbarLayout(
                        anchor: anchor,
                        safeInsets: EdgeInsets.zero,
                        geometry: geometry,
                        overlay: () =>
                            root.currentContext?.findRenderObject()
                                as RenderBox?,
                      ),
                      child: SizedBox(
                        width: 300,
                        height: 48,
                        child: IconButton(
                          focusNode: focus,
                          onPressed: () => activations++,
                          icon: const Icon(Icons.copy),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(activations, 1);
      change(() => anchor = const Rect.fromLTWH(100, 150, 100, 50));
      await tester.pump(const Duration(milliseconds: 16));
      expect(focus.hasFocus, isFalse);
      expect(focus.canRequestFocus, isFalse);
      final dynamic motion = tester.renderObject(
        find.byKey(const ValueKey('selection-toolbar-motion-layout')),
      );
      var movingFrames = 0;
      for (var frame = 0; frame < 15; frame++) {
        focus.requestFocus();
        await tester.pump(const Duration(milliseconds: 16));
        if (motion.moving as bool) {
          expect(focus.hasFocus, isFalse);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          expect(activations, 1);
          movingFrames++;
        }
        expect(motion.opacity, 1);
      }
      expect(movingFrames, greaterThan(0));
      await tester.pumpAndSettle();
      expect(focus.canRequestFocus, isTrue);
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(activations, 2);
      await tester.pumpWidget(const SizedBox());
      focus.dispose();
      geometry.dispose();
    },
  );
}

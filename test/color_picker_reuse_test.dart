import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/appearance_dialog.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_color_controls.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/note_square_palette.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';
import 'package:lightweight_notes/ui/utility_section.dart';

import 'support/font_fixtures.dart';

const output = 'artifacts/reports/verification/color-picker-reuse';

Future<void> capture(WidgetTester tester, GlobalKey key, String name) =>
    tester.runAsync(() async {
      final raster =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final bytes = (await raster.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final pixels = image.Image.fromBytes(
          width: raster.width,
          height: raster.height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final file = File('$output/$name.jpg');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(image.encodeJpg(pixels, quality: 88));
      } finally {
        raster.dispose();
      }
    });

void main() {
  Future<void> fonts(WidgetTester tester) => tester.runAsync(() async {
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

  testWidgets('retained HSL controls leave no orphaned slider portals', (
    tester,
  ) async {
    final palette = NoteColorControls(
      keyPrefix: 'test',
      color: 0xff3170bc,
      initialColor: 0xff3170bc,
      onChanged: (_) {},
    );
    for (final open in [false, true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RetainedUtilityContent(
              prebuild: true,
              expanded: open,
              child: palette,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Slider, skipOffstage: false), findsNWidgets(3));
      expect(find.byType(Slider), open ? findsNWidgets(3) : findsNothing);

      // A portal can be attached to the window's raw tree but missing from
      // the traversal order sent to the native accessibility bridge.
      final root = tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!;
      final reachable = <int>{};
      void visit(SemanticsNode node) {
        reachable.add(node.id);
        node
            .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
            .forEach(visit);
      }

      visit(root);
      bool checkPortal(SemanticsNode node) {
        if (node.traversalChildIdentifier != null) {
          expect(reachable, contains(node.id), reason: 'expanded: $open');
        }
        node.visitChildren(checkPortal);
        return true;
      }

      checkPortal(root);
    }
  });

  testWidgets(
    'paper HSL previews freely and applies the last value once on release',
    (tester) async {
      var style = PaperStyle();
      var writes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (_, update) => SizedBox(
                  width: 308,
                  child: PaperStyleControls(
                    value: style,
                    onChanged: (value) async {
                      writes++;
                      update(() => style = value);
                      return true;
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Slider slider() =>
          tester.widget<Slider>(find.byKey(const ValueKey('paper-hue')));
      slider().onChangeStart!(10);
      for (final hue in [15.0, 45.0, 210.0]) {
        slider().onChanged!(hue);
        await tester.pump();
      }
      expect(writes, 0);
      slider().onChangeEnd!(210);
      await tester.pumpAndSettle();
      expect(writes, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mixed stroke picker gives one undo per drag and preserves locked ink',
    (tester) async {
      final editor = EditorController(Notebook.blank());
      editor.addObjects([
        NoteObject(id: 'one', type: ObjectType.ink, color: 0xffee2233),
        NoteObject(id: 'two', type: ObjectType.ink, color: 0xff3355ee),
        NoteObject(
          id: 'locked',
          type: ObjectType.ink,
          color: 0xff123456,
          locked: true,
        ),
      ], select: true);
      final before = editor.undoCount;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStrokeColorProperties(context, editor),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.value == '混合颜色',
        ),
        findsNWidgets(2),
      );
      expect(
        tester.widget<NoteSquarePalette>(find.byType(NoteSquarePalette)).color,
        isNull,
      );
      final hue = find.byKey(const ValueKey('stroke-hue'));
      tester.widget<Slider>(hue).onChangeStart!(0);
      tester.widget<Slider>(hue).onChanged!(210);
      await tester.pump();
      tester.widget<Slider>(hue).onChanged!(240);
      await tester.pump();
      tester.widget<Slider>(hue).onChangeEnd!(240);
      await tester.pumpAndSettle();
      expect(editor.undoCount, before + 1);
      expect(editor.page.objects[0].color, editor.page.objects[1].color);
      expect(editor.page.objects[2].color, 0xff123456);
      await tester.tap(find.byTooltip('关闭笔画改色'));
      await tester.pumpAndSettle();
      editor.undo();
      expect(editor.page.objects.map((o) => o.color), [
        0xffee2233,
        0xff3355ee,
        0xff123456,
      ]);
      await tester.pumpWidget(const SizedBox());
      editor.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  for (final narrow in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets(
        'actual picker renders ${narrow ? 'narrow-large' : 'wide'} ${dark ? 'dark' : 'light'}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(narrow ? 320 : 1100, 900);
          tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
          tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.8 : 1;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await fonts(tester);
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final root = GlobalKey();
          final editor = EditorController(Notebook.blank());
          addTearDown(editor.dispose);
          final imageObject = NoteObject(
            id: 'image',
            type: ObjectType.image,
            width: 200,
            height: 150,
            imageBorder: true,
            color: noteColorPalette[8],
          );
          for (final kind in [
            'brush',
            'text',
            'object',
            'image',
            'stroke',
            'paper',
            'theme',
          ]) {
            await tester.pumpWidget(const SizedBox());
            await tester.pumpAndSettle();
            editor.selectIds([]);
            if (kind == 'image') {
              editor.addObject(
                imageObject.copyWith(id: 'image-${dark ? 1 : 0}-$narrow'),
                select: true,
              );
            } else if (kind == 'stroke') {
              editor.addObjects([
                NoteObject(
                  id: 'a-$dark-$narrow',
                  type: ObjectType.ink,
                  color: noteColorPalette[8],
                ),
                NoteObject(
                  id: 'b-$dark-$narrow',
                  type: ObjectType.ink,
                  color: noteColorPalette[13],
                ),
              ], select: true);
            }
            Widget home(BuildContext context) {
              if (kind == 'brush') {
                return Center(
                  child: SizedBox(
                    width: 340,
                    child: NoteGlassSurface(
                      radius: 26,
                      child: BrushProperties(
                        initial: BrushPreset(color: noteColorPalette[8]),
                        recentColors: const [0xff29282d, 0xff356ba0],
                        onChanged: (_) {},
                      ),
                    ),
                  ),
                );
              }
              if (kind == 'paper') {
                return Center(
                  child: NoteDialog(
                    title: '纸张样式',
                    content: PaperStyleControls(
                      value: PaperStyle(),
                      onChanged: (_) async => true,
                    ),
                  ),
                );
              }
              if (kind == 'theme') return AppearanceDialog(repository: repo);
              return TextButton(
                onPressed: () {
                  switch (kind) {
                    case 'text':
                      showTextDialog(context);
                      break;
                    case 'object':
                      showPropertiesDialog(
                        context,
                        NoteObject(
                          id: 'shape',
                          type: ObjectType.shape,
                          color: noteColorPalette[8],
                        ),
                      );
                      break;
                    case 'image':
                      showImageProperties(
                        context,
                        editor,
                        editor.selectedObjects.single,
                      );
                      break;
                    case 'stroke':
                      showStrokeColorProperties(context, editor);
                      break;
                  }
                },
                child: const Text('打开'),
              );
            }

            await tester.pumpWidget(
              RepaintBoundary(
                key: root,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildNoteTheme(
                    dark ? Brightness.dark : Brightness.light,
                  ),
                  home: Scaffold(
                    backgroundColor: dark
                        ? const Color(0xff20242c)
                        : const Color(0xffeeeae5),
                    body: SafeArea(child: Builder(builder: home)),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (find.text('打开').evaluate().isNotEmpty) {
              await tester.tap(find.text('打开'));
              await tester.pumpAndSettle();
              FocusManager.instance.primaryFocus?.unfocus();
              await tester.pumpAndSettle();
            }
            expect(find.text('自定义'), findsNothing);
            final prefix = {
              'brush': 'brush',
              'text': 'text',
              'object': 'object',
              'image': 'object',
              'stroke': 'stroke',
              'paper': 'paper',
              'theme': 'theme',
            }[kind]!;
            final picker = find.byType(NoteColorControls);
            expect(picker, findsOneWidget);
            expect(find.text('原色'), findsNothing);
            expect(find.text('新色'), findsNothing);
            expect(find.textContaining('系数'), findsNothing);
            final palette = find.byKey(ValueKey('$prefix-primary-palette'));
            await tester.ensureVisible(palette);
            await tester.pumpAndSettle();
            final tag =
                '$kind-${narrow ? 'narrow-large' : 'wide'}-${dark ? 'dark' : 'light'}';
            await capture(tester, root, '$tag-palette');
            Key sliderKey(String axis) => ValueKey(
              prefix == 'theme'
                  ? 'theme-${{'hue': 'H', 'saturation': 'S', 'lightness': 'L'}[axis]}'
                  : '$prefix-$axis',
            );
            final lightness = find.byKey(sliderKey('lightness'));
            await tester.ensureVisible(lightness);
            await tester.pumpAndSettle();
            for (final axis in ['saturation', 'lightness']) {
              final slider = tester.element(find.byKey(sliderKey(axis)));
              expect(Directionality.of(slider), TextDirection.rtl);
            }
            expect(
              Directionality.of(tester.element(find.byKey(sliderKey('hue')))),
              TextDirection.ltr,
            );
            expect(
              tester.getSize(lightness).width,
              tester.getSize(find.byKey(sliderKey('hue'))).width,
            );
            final original = tester.getRect(
              find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.label == '原颜色',
              ),
            );
            final updated = tester.getRect(
              find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.label == '新颜色',
              ),
            );
            final hueRect = tester.getRect(find.byKey(sliderKey('hue')));
            expect(original.left, updated.left);
            expect(original.top, lessThan(updated.top));
            expect(original.size, const Size(36, 28));
            expect(updated.size, const Size(36, 28));
            expect(hueRect.left, greaterThan(original.right));
            await capture(tester, root, '$tag-hsl');
            expect(tester.takeException(), isNull, reason: tag);
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
        },
      );
    }
  }

  for (final narrow in [false, true]) {
    testWidgets(
      'editor selection opens shared picker and keeps one drag undo narrow=$narrow',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(narrow ? 320 : 1100, 900);
        tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.8 : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await fonts(tester);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': narrow ? 'dark' : 'light'});
        await repo.createNotebook('取色器入口');
        final root = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: root,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('取色器入口'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        editor.addObjects([
          NoteObject(
            id: 'color-one',
            type: ObjectType.ink,
            color: 0xffcc3344,
            position: const Offset(70, 70),
            points: const [InkPoint(0, 0), InkPoint(180, 80)],
          ),
          NoteObject(
            id: 'color-two',
            type: ObjectType.ink,
            color: 0xff3344cc,
            position: const Offset(75, 120),
            points: const [InkPoint(0, 0), InkPoint(180, 80)],
          ),
        ], select: true);
        await tester.pumpAndSettle();
        final before = editor.undoCount;
        await tester.tap(find.byTooltip('笔画改色'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        await capture(tester, root, 'editor-$narrow-enter-mid');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('stroke-primary-palette')),
          findsOneWidget,
        );
        await capture(tester, root, 'editor-$narrow-palette');
        final hue = find.byKey(const ValueKey('stroke-hue'));
        await tester.ensureVisible(hue);
        await tester.pumpAndSettle();
        tester.widget<Slider>(hue).onChangeStart!(0);
        for (final value in [220.0, 240.0, 260.0]) {
          tester.widget<Slider>(hue).onChanged!(value);
          await tester.pump();
        }
        tester.widget<Slider>(hue).onChangeEnd!(260);
        await tester.pumpAndSettle();
        expect(editor.undoCount, before + 1);
        expect(find.byKey(const ValueKey('stroke-hue')), findsOneWidget);
        await capture(tester, root, 'editor-$narrow-hsl');
        final panel = tester.getRect(find.byType(NoteDialog).last);
        expect(panel.left, greaterThanOrEqualTo(0));
        expect(panel.right, lessThanOrEqualTo(narrow ? 320 : 1100));
        expect(panel.top, greaterThanOrEqualTo(32));
        expect(panel.bottom, lessThanOrEqualTo(876));
        await tester.tap(find.byTooltip('关闭笔画改色'));
        await tester.pumpAndSettle();
        expect(editor.hasTransaction, isFalse);
        editor.undo();
        expect(editor.page.objects.take(2).map((o) => o.color), [
          0xffcc3344,
          0xff3344cc,
        ]);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}

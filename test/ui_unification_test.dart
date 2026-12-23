import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/appearance_dialog.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lightweight_notes/ui/utility_section.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

Future<void> _capture(
  WidgetTester tester,
  GlobalKey key,
  String name,
) => tester.runAsync(() async {
  final raster =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final rgba = await raster.toByteData(format: ui.ImageByteFormat.rawRgba);
    final pixels = img.Image.fromBytes(
      width: raster.width,
      height: raster.height,
      bytes: rgba!.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final file = File('artifacts/reports/verification/ui-unification-20261125/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(pixels, quality: 82));
  } finally {
    raster.dispose();
  }
});

void main() {
  setUpAll(() async {
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  testWidgets(
    'editor error exit cancels a held retry and keeps complete text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 820);
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('错误反馈');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNoteTheme(Brightness.dark),
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final dynamic state = tester.state(find.byType(EditorScreen));
      final message = List.filled(8, '保存失败，请检查可用存储空间。').join('\n');
      state.setState(() => state.saveError = message);
      await tester.pumpAndSettle();
    final errorText = find.text('当前修改尚未保存\n$message');
    expect(tester.widget<Text>(errorText).maxLines, isNull);
    final retry = find.text('重试保存');
      expect(retry.hitTestable(), findsOneWidget);
      const heldPointer = 41;
      final held = await tester.startGesture(
        tester.getCenter(retry),
        pointer: heldPointer,
      );
      var cancelled = false;
      void route(PointerEvent event) {
        if (event.pointer == heldPointer && event is PointerCancelEvent) {
          cancelled = true;
        }
      }

      tester.binding.pointerRouter.addGlobalRoute(route);
      state.setState(() => state.saveError = null);
      await tester.pump();
      await tester.pump();
      expect(cancelled, isTrue);
      expect(retry.hitTestable(), findsNothing);
      await held.up();
      await tester.pumpAndSettle();
      tester.binding.pointerRouter.removeGlobalRoute(route);
    expect(errorText, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('closing settings cancels an already held theme command', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 820);
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('抽屉交互');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.dark),
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final dynamic state = tester.state(find.byType(EditorScreen));
    await (state.openSettings() as Future<void>);
    await tester.pumpAndSettle();
    final held = await tester.startGesture(
      tester.getCenter(find.byTooltip('主题色')),
    );
    await tester.tap(find.byTooltip('关闭设置'));
    await tester.pump();
    await held.up();
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('retained sections share motion, cancel held input and reverse', (
    tester,
  ) async {
    var expanded = false, taps = 0;
    late StateSetter update;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, setState) {
              update = setState;
              return UtilitySection(
                icon: LucideIcons.bookmark,
                label: '书签',
                expanded: expanded,
                onPressed: () {},
                child: TextButton(
                  focusNode: focus,
                  onPressed: () => taps++,
                  child: const Text('跳转'),
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('跳转', skipOffstage: false), findsNothing);
    update(() => expanded = true);
    await tester.pumpAndSettle();
    final held = await tester.startGesture(tester.getCenter(find.text('跳转')));
    update(() => expanded = false);
    await tester.pump();
    expect(find.text('跳转').hitTestable(), findsNothing);
    expect(focus.canRequestFocus, isFalse);
    await tester.pump(const Duration(milliseconds: 80));
    final fade = find.descendant(
      of: find.byType(NotePresence),
      matching: find.byType(FadeTransition),
    );
    double alpha() => tester.widget<FadeTransition>(fade).opacity.value;
    final middle = alpha();
    expect(middle, inExclusiveRange(0, 1));
    update(() => expanded = true);
    await tester.pump();
    expect(alpha(), closeTo(middle, .001));
    await held.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
    update(() => expanded = false);
    await tester.pumpAndSettle();
    expect(find.text('跳转'), findsNothing);
    expect(find.text('跳转', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    for (final size in [const Size(320, 440), const Size(1180, 820)]) {
      testWidgets(
        'dialog body and actions remain independently reachable $brightness $size',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          final narrow = size.width < 400;
          final boundary = GlobalKey();
          var activated = 0;
          late BuildContext source;
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 32, bottom: 24),
                    viewInsets: EdgeInsets.only(bottom: narrow ? 90 : 0),
                    textScaler: TextScaler.linear(narrow ? 2 : 1),
                  ),
                  child: child!,
                ),
                home: Builder(
                  builder: (context) {
                    source = context;
                    return const Scaffold(body: Center(child: Text('笔记库')));
                  },
                ),
              ),
            ),
          );
          showNoteDialog<void>(
            context: source,
            builder: (context) => NoteDialog(
              title: '导出笔记',
              width: 540,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < 8; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('第 ${i + 1} 项参数'),
                    ),
                ],
              ),
              actions: [
                for (final label in ['取消', '分享', '保存文件'])
                  TextButton(onPressed: () => activated++, child: Text(label)),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final scrolls = find.descendant(
            of: find.byType(NoteDialog),
            matching: find.byType(SingleChildScrollView),
          );
          expect(scrolls, findsNWidgets(2));
          await _capture(
            tester,
            boundary,
            'dialog-${brightness.name}-${size.width.toInt()}-start',
          );
          await tester.drag(scrolls.first, const Offset(0, -500));
          await tester.pumpAndSettle();
          expect(find.text('第 8 项参数').hitTestable(), findsOneWidget);
          await tester.drag(scrolls.last, const Offset(0, -300));
          await tester.pumpAndSettle();
          expect(find.text('保存文件').hitTestable(), findsOneWidget);
          await tester.tap(find.text('保存文件'));
          await tester.pumpAndSettle();
          expect(activated, 1);
          await _capture(
            tester,
            boundary,
            'dialog-${brightness.name}-${size.width.toInt()}-scrolled',
          );
          Navigator.of(source).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.text('保存文件').hitTestable(), findsNothing);
          await _capture(
            tester,
            boundary,
            'dialog-${brightness.name}-${size.width.toInt()}-exit',
          );
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

const evidence = 'artifacts/reports/verification/toolbar-capture-fixes';

Future<void> fonts(WidgetTester tester) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  await tester.runAsync(() async {
    for (final entry in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'NotoSerifSC': 'assets/fonts/NotoSerifSC-Regular.ttf',
      'NotoSansMono': 'assets/fonts/NotoSansMono-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(loadFontFixture(entry.value))).load();
    }
  });
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final file = File('$evidence/properties-$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'desktop text properties gutter and formatting ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 620);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await fonts(tester);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showTextDialog(
                      context,
                      object: NoteObject(
                        id: 'text',
                        type: ObjectType.text,
                        text: List.generate(
                          12,
                          (i) => '第${i + 1}行：保持文字字号和属性可读。',
                        ).join('\n'),
                      ),
                      anchor: const Rect.fromLTWH(72, 48, 44, 44),
                      toolbar: const Rect.fromLTWH(28, 48, 220, 56),
                    ),
                    child: const Text('打开文字'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开文字'));
        await tester.pumpAndSettle();
        final row = tester.getRect(
          find.byKey(const ValueKey('text-formatting-row')),
        );
        final controls = [
          for (final label in ['字体', '粗体', '文字对齐'])
            tester.getRect(find.byTooltip(label)),
        ];
        for (final rect in controls) {
          expect(rect.height, closeTo(44, .01));
          expect(rect.center.dy, closeTo(row.center.dy, .01));
        }
        expect(controls[1].center.dx, closeTo(row.center.dx, .01));
        final dialog = tester.widget<NoteDialog>(find.byType(NoteDialog));
        final content = find.byWidget(dialog.content);
        final scroll = find
            .ancestor(of: content, matching: find.byType(SingleChildScrollView))
            .first;
        final scrollWidget = tester.widget<SingleChildScrollView>(scroll);
        final viewport = tester.getRect(scroll);
        final inset = (scrollWidget.padding! as EdgeInsets).right;
        expect(inset, 20);
        expect(
          tester.getRect(content).right,
          lessThanOrEqualTo(viewport.right - inset + .01),
        );
        final scrollable = find
            .descendant(of: scroll, matching: find.byType(Scrollable))
            .first;
        final position = tester.state<ScrollableState>(scrollable).position;
        expect(position.maxScrollExtent, greaterThan(0));
        expect(MediaQuery.textScalerOf(tester.element(content)).scale(16), 16);
        await capture(tester, boundary, 'formatting-${brightness.name}');
        await tester.dragFrom(
          Offset(viewport.center.dx, viewport.bottom - 30),
          const Offset(0, -130),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(position.pixels, greaterThan(0));
        expect(
          find.descendant(of: scrollable, matching: find.byType(Scrollbar)),
          findsWidgets,
        );
        final rawScrollbar = find
            .descendant(
              of: scrollable,
              matching: find.byWidgetPredicate(
                (widget) => widget is RawScrollbar,
              ),
            )
            .first;
        final scrollbarState = tester.state<RawScrollbarState>(rawScrollbar);
        // Test-only inspection of the production painter's visible thumb.
        // ignore: invalid_use_of_protected_member
        final painter = scrollbarState.scrollbarPainter;
        expect(painter.fadeoutOpacityAnimation.value, greaterThan(0));
        final scrollbarRect = tester.getRect(rawScrollbar);
        final thumbPixels = <Offset>[];
        for (
          var x = (scrollbarRect.width - inset).floor();
          x < scrollbarRect.width;
          x++
        ) {
          for (var y = 0; y < scrollbarRect.height; y++) {
            final local = Offset(x + .5, y + .5);
            if (painter.hitTestOnlyThumbInteractive(
              local,
              PointerDeviceKind.mouse,
            )) {
              thumbPixels.add(local + scrollbarRect.topLeft);
            }
          }
        }
        expect(
          thumbPixels,
          isNotEmpty,
          reason: 'painted, nontransparent thumb occupies the gutter',
        );
        expect(
          thumbPixels.every(
            (point) => point.dx > tester.getRect(content).right,
          ),
          isTrue,
        );
        debugPrint(
          'properties ${brightness.name}: viewport=$viewport inset=$inset '
          'contentRight=${tester.getRect(content).right} row=$row controls=$controls '
          'scroll=${position.pixels}/${position.maxScrollExtent} '
          'thumb=${thumbPixels.first}..${thumbPixels.last} '
          'opacity=${painter.fadeoutOpacityAnimation.value}',
        );
        await capture(tester, boundary, 'scrollbar-${brightness.name}');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'production command menu separators and full row edge activation',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await fonts(tester);
      final boundary = GlobalKey();
      final selections = <String>[];
      const entries = [
        PopupMenuItem(value: 'one', child: Text('第一项')),
        PopupMenuItem(value: 'two', child: Text('第二项')),
      ];
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NoteMenuButton<String>(
                      tooltip: '按钮菜单',
                      itemBuilder: (_) => entries,
                      onSelected: selections.add,
                      child: const Text('按钮菜单'),
                    ),
                    Builder(
                      builder: (context) => TextButton(
                        onPressed: () async {
                          final value = await showNoteCommandMenu<String>(
                            context: context,
                            anchor: const Rect.fromLTWH(560, 280, 80, 44),
                            entries: entries,
                            label: '命令菜单',
                          );
                          if (value != null) selections.add(value);
                        },
                        child: const Text('命令菜单'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      for (final mode in ['按钮菜单', '命令菜单']) {
        await tester.tap(find.text(mode));
        await tester.pumpAndSettle();
        final row = tester.getRect(find.widgetWithText(TextButton, '第一项'));
        final fractional = find.byWidgetPredicate(
          (w) => w is FractionallySizedBox && w.widthFactor == .85,
        );
        expect(fractional, findsOneWidget);
        final line = tester.getRect(
          find
              .descendant(of: fractional, matching: find.byType(DecoratedBox))
              .first,
        );
        expect(line.width, closeTo(row.width * .85, .01));
        expect(line.center.dx, closeTo(row.center.dx, .01));
        debugPrint('properties menu $mode row=$row separator=$line');
        await capture(
          tester,
          boundary,
          mode == '按钮菜单' ? 'button-menu' : 'command-menu',
        );
        // Outside the 85% line span, but inside the original full-width row.
        await tester.tapAt(Offset(row.left + 2, row.center.dy));
        await tester.pumpAndSettle();
        expect(selections.length, mode == '按钮菜单' ? 1 : 2);
        expect(selections.last, 'one');
      }
      expect(tester.takeException(), isNull);
    },
  );
}

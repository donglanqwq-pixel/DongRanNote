import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final connected in [false, true]) {
    testWidgets(
      'one menu highlight follows pointer then keyboard connected=$connected',
      (tester) async {
        tester.view.physicalSize = const Size(620, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final strategy = FocusManager.instance.highlightStrategy;
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(() => FocusManager.instance.highlightStrategy = strategy);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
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
        final boundary = GlobalKey();
        String? selected;
        final entries = <PopupMenuEntry<String>>[
          const PopupMenuItem(value: 'rename', child: Text('重命名')),
          const PopupMenuItem(
            value: 'disabled',
            enabled: false,
            child: Text('不可用项目'),
          ),
          const PopupMenuItem(value: 'copy', child: Text('复制笔记')),
          const PopupMenuItem(value: 'move', child: Text('移动到文件夹')),
        ];
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.dark),
              home: Scaffold(
                body: Builder(
                  builder: (context) => connected
                      ? Center(
                          child: NoteMenuButton<String>(
                            connected: true,
                            tooltip: '命令',
                            itemBuilder: (_) => entries,
                            onSelected: (value) => selected = value,
                          ),
                        )
                      : GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onSecondaryTapDown: (event) async {
                            selected = await showNoteCommandMenu<String>(
                              context: context,
                              anchor: event.globalPosition & Size.zero,
                              entries: entries,
                              label: '笔记操作',
                            );
                          },
                          child: const SizedBox.expand(),
                        ),
                ),
              ),
            ),
          ),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(4, 4));
        addTearDown(mouse.removePointer);
        if (connected) {
          await tester.tap(find.byTooltip('命令'), kind: PointerDeviceKind.mouse);
        } else {
          await tester.tapAt(
            const Offset(180, 90),
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryButton,
          );
        }
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.text('重命名')))!;
        expect(route.transitionDuration, const Duration(milliseconds: 180));
        expect(
          route.reverseTransitionDuration,
          const Duration(milliseconds: 120),
        );
        Rect row(String label) =>
            tester.getRect(find.widgetWithText(TextButton, label));
        Future<List<int>> rowPixels() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            return [
              for (final label in ['重命名', '不可用项目', '复制笔记', '移动到文件夹'])
                data!.getUint32(
                  ((row(label).center.dy.toInt() * image.width) +
                          row(label).right.toInt() -
                          8) *
                      4,
                ),
            ];
          } finally {
            image.dispose();
          }
        }

        final initial = await tester.runAsync(rowPixels);
        expect(
          initial!.toSet(),
          hasLength(1),
          reason: 'opening has no default row highlight',
        );
        await mouse.moveTo(row('复制笔记').center);
        for (var frame = 0; frame < 12; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final pixels = await tester.runAsync(rowPixels);
          expect(
            pixels![0],
            pixels[1],
            reason:
                'default focus must not compete with hovered command, frame $frame',
          );
          expect(
            pixels[2],
            isNot(pixels[1]),
            reason: 'hovered command stays highlighted',
          );
        }
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final raster = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: bytes!.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final file = File(
            'artifacts/reports/verification/card-material-20261125/hover-$connected.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
          image.dispose();
        });
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '移动到文件夹'))
              .focusNode!
              .hasFocus,
          true,
        );
        // Pointer movement takes control even without leaving/re-entering the
        // row after keyboard navigation; a disabled row does not steal it.
        await mouse.moveTo(row('复制笔记').center + const Offset(2, 0));
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '复制笔记'))
              .focusNode!
              .hasFocus,
          true,
        );
        await mouse.moveTo(row('不可用项目').center);
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '复制笔记'))
              .focusNode!
              .hasFocus,
          true,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          selected,
          'move',
          reason: 'keyboard continues from the hovered command',
        );
      },
    );
  }
}

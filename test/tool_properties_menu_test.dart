import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/tool_properties.dart';

void main() {
  setUpAll(() async {
    final font = FontLoader('PanelVerification')
      ..addFont(
        File('C:/Windows/Fonts/msyh.ttc')
            .readAsBytes()
            .then((b) => b.buffer.asByteData()),
      );
    await font.load();
    final icons = FontLoader('packages/lucide_icons_flutter/Lucide')
      ..addFont(
        rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
      );
    await icons.load();
  });
  for (final dark in [false, true]) {
    for (final size in [const Size(390, 844), const Size(1100, 850)]) {
      testWidgets('tool menu glass and dismissal $dark ${size.width}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = size.width == 390
            ? 1.6
            : 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final capture = GlobalKey();
        final changes = <Map<String, dynamic>>[];
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                fontFamily: 'PanelVerification',
              ),
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  padding: const EdgeInsets.only(top: 24, bottom: 20),
                  textScaler: TextScaler.linear(size.width == 390 ? 1.6 : 1),
                ),
                child: Scaffold(
                  backgroundColor: dark
                      ? const Color(0xff161719)
                      : const Color(0xfffbfaf6),
                  body: Center(
                    child: SizedBox(
                      width: 340,
                      child: NoteGlassSurface(
                        radius: 26,
                        child: ToolProperties(
                          tool: InputTool.lasso,
                          settings: const {},
                          pencil: InputTool.lasso,
                          finger: InputTool.move,
                          onChanged: changes.add,
                          onClose: () {},
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DropdownButtonFormField<InputTool>), findsNothing);
        final panel = tester.getRect(find.byType(ToolProperties));
        expect(panel.height, lessThan(350));
        Future<void> captureFrame(String stage) => tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final raster = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: data.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          image.dispose();
          final directory = Directory(
            'artifacts/reports/verification/library-reference/tool-menus',
          );
          await directory.create(recursive: true);
          await File(
            '${directory.path}/${dark ? "dark" : "light"}-${size.width.toInt()}-$stage.jpg',
          ).writeAsBytes(img.encodeJpg(raster, quality: 88));
        });
        await captureFrame('panel');
        await tester.tap(find.byTooltip('Pencil / 鼠标'));
        await tester.pumpAndSettle();
        expect(find.byType(NoteGlassSurface), findsOneWidget);
        final menuContents = find.byKey(const ValueKey('card-menu-items'));
        expect(menuContents, findsOneWidget);
        final menu = tester.getRect(menuContents);
        expect(menu.width, lessThan(250));
        expect(menu.left, greaterThanOrEqualTo(0));
        expect(menu.right, lessThanOrEqualTo(size.width));
        await captureFrame('menu');
        await tester.tapAt(const Offset(5, 40));
        await tester.pumpAndSettle();
        expect(find.byType(NoteGlassSurface), findsOneWidget);
        expect(changes, isEmpty);
        await tester.tap(find.byTooltip('Pencil / 鼠标'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('书写笔'));
        await tester.pumpAndSettle();
        expect(changes, [
          {'pencilTool': 'pen'},
        ]);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

import 'support/font_fixtures.dart';
import 'dart:io';

import 'package:lightweight_notes/core/interaction.dart';

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/tool_input_dialog.dart';
import 'package:lightweight_notes/ui/app_theme.dart';

void main() {
  for (final device in <String, Size>{
    'phone': const Size(390, 844),
    'tablet': const Size(1100, 850),
  }.entries) {
    for (final theme in ['light', 'dark']) {
      for (final scale in [1.0, 1.6]) {
        final name = '${device.key}-$theme-${scale.toStringAsFixed(1)}';
        testWidgets('tool input dialog renders $name without overflow', (
          tester,
        ) async {
          tester.view.physicalSize = device.value;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
          final boundaryKey = GlobalKey();
          ToolInputChoice? result;
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundaryKey,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(
                  theme == 'dark' ? Brightness.dark : Brightness.light,
                ),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () async {
                          result = await showToolInputDialog(
                            context,
                            pencil: InputTool.lasso,
                            finger: InputTool.move,
                          );
                        },
                        child: const Text('打开'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('打开'));
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.text('工具设置'), findsOneWidget);
          expect(find.text('取消'), findsOneWidget);
          expect(find.text('应用'), findsOneWidget);
          expect(tester.takeException(), isNull);
          final dialogContext = tester.element(find.byType(NoteDialog));
          expect(
            Theme.of(dialogContext).brightness,
            theme == 'dark' ? Brightness.dark : Brightness.light,
          );
          expect(MediaQuery.textScalerOf(dialogContext).scale(10), scale * 10);
          Future<void> capture(String suffix) => tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              expect(image.width, device.value.width.toInt());
              expect(image.height, device.value.height.toInt());
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File(
                'artifacts/reports/verification/donglan/tool-input-$name$suffix.png',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
          await capture('');
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          expect(result, isNull);
        });
      }
    }
  }
}

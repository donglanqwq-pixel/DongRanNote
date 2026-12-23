import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/tool_switch_notice.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('notice frames $brightness', (tester) async {
      tester.view.physicalSize = const Size(390, 320);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      final shown = ValueNotifier<IconData?>(null);
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNoteTheme(brightness),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 320),
              padding: const EdgeInsets.only(top: 44, bottom: 34),

              textScaler: TextScaler.linear(1.6),
            ),
            child: RepaintBoundary(
              key: capture,
              child: Scaffold(
                body: Stack(
                  children: [
                    const Positioned(
                      left: 20,
                      top: 60,
                      child: Text('Winter notes'),
                    ),
                    ValueListenableBuilder<IconData?>(
                      valueListenable: shown,
                      builder: (_, icon, _) =>
                          ToolSwitchNotice(icon: icon, label: '橡皮擦'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> frame(String name) async {
        await tester.pump();
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final folder = Directory('artifacts/reports/verification/tool-switch-notice');
          await folder.create(recursive: true);
          await File('${folder.path}/${brightness.name}-motion-$name.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      final notice = find.byKey(const ValueKey('tool-switch-notice'));
      shown.value = LucideIcons.eraser;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await frame('enter-40');
      await tester.pump(const Duration(milliseconds: 70));
      await frame('enter-110');
      await tester.pumpAndSettle();
      expect(tester.getSize(notice), const Size(60, 52));
      expect(tester.getTopLeft(notice), const Offset(165, 52));
      expect(
        tester
            .widget<Icon>(
              find.descendant(of: notice, matching: find.byType(Icon)),
            )
            .size,
        26,
      );
      await frame('open');
      shown.value = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      expect(notice, findsOneWidget);

      await frame('exit-40');
      shown.value = LucideIcons.lassoSelect;
      await tester.pump();
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      expect(
        tester
            .widget<Icon>(
              find.descendant(of: notice, matching: find.byType(Icon)),
            )
            .icon,
        LucideIcons.lassoSelect,
      );
      shown.value = null;
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      shown.dispose();
    });
  }
}

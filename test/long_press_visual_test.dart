import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';

void main() {
  for (final device in <String, Size>{
    'phone': const Size(390, 844),
    'tablet': const Size(1100, 850),
  }.entries) {
    for (final theme in ['light', 'dark']) {
      for (final scale in [1.0, 1.6]) {
        final name = '${device.key}-$theme-${scale.toStringAsFixed(1)}';
        testWidgets('pen long press renders $name without overflow', (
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
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          await repo.saveSettings({'theme': theme});
          final note = await repo.createNotebook('长按笔刷验证');
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundaryKey,
              child: NotesApp(repository: repo),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(note.title));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(find.byTooltip('更多工具'));
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
          final pen = find.byTooltip('书写笔');
          await tester.ensureVisible(pen);
          await tester.longPress(pen);
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('toolbar-property-bar')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('brush-primary-palette')),
            findsOneWidget,
          );
          expect(find.text('取消'), findsNothing);
          expect(find.text('应用'), findsNothing);
          expect(find.text('倾角与侧锋'), findsNothing);
          expect(tester.takeException(), isNull);
          final dialogContext = tester.element(
            find.byKey(const ValueKey('toolbar-property-bar')),
          );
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
                'artifacts/reports/verification/donglan/long-press-$name$suffix.png',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
          await capture('');
          if (device.key == 'phone' && scale == 1.6) {
            expect(find.byTooltip('笔触与精确色值'), findsNothing);
            await tester.ensureVisible(find.text('平滑'));
            await tester.pumpAndSettle();
            expect(find.text('平滑').hitTestable(), findsOneWidget);
            expect(tester.takeException(), isNull);
            await capture('-bottom');
          }
          await tester.tapAt(
            Offset(device.value.width - 12, device.value.height - 12),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('toolbar-property-bar')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await repo.close();
        });
      }
    }
  }
}

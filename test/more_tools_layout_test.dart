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
  for (final size in [
    const Size(390, 844),
    const Size(844, 390),
    const Size(1100, 850),
  ]) {
    testWidgets('more tools fit at 1.6 text scale on $size', (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('工具弹层验证');
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(note.title));
      await tester.tap(find.text(note.title));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'editor opening');
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      // The single-row primary toolbar scrolls on narrow screens.
      final moreTools = find.byTooltip('更多工具');
      await tester.ensureVisible(moreTools);
      await tester.pumpAndSettle();
      expect(moreTools.hitTestable(), findsOneWidget);
      await tester.tap(moreTools.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'more tools');
      await tester.ensureVisible(find.byTooltip('笔记与页面'));
      await tester.tap(find.byTooltip('笔记与页面'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/donglan/more-tools-${size.width.toInt()}x${size.height.toInt()}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      // Scroll the compact utility surface before asserting action reachability
      // on short landscape viewports.
      await tester.scrollUntilVisible(
        find.byTooltip('页面导航'),
        160,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('editor-utility-panel')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('editor-utility-panel')),
        findsOneWidget,
      );
      final rail = find.byKey(const ValueKey('page-navigation-rail'));
      expect(rail.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'page navigation action');
      await tester.ensureVisible(find.byTooltip('页面导航'));
      await tester.tap(find.byTooltip('页面导航'));
      await tester.pumpAndSettle();
      expect(rail.hitTestable(), findsNothing);
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

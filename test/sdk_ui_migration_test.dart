import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void main() {
  for (final sample in [
    (390.0, 'light', 1.6),
    (390.0, 'dark', 1.6),
    (1100.0, 'light', 1.0),
    (1100.0, 'dark', 1.6),
  ]) {
    final (width, theme, scale) = sample;
    testWidgets('SDK UI preserves safe areas and routes $sample', (
      tester,
    ) async {
      const height = 844.0;
      final side = width < 720 ? 0.0 : 16.0;
      final insets = FakeViewPadding(
        left: side,
        top: 44,
        right: side,
        bottom: 34,
      );
      tester.view
        ..physicalSize = Size(width, height)
        ..devicePixelRatio = 1
        ..padding = insets
        ..viewPadding = insets;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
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
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      });
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveSettings({'theme': theme, 'toolbarDock': 'top'});
      final note = await repo.createNotebook('环境验收');
      final boundary = GlobalKey();
      final prefix =
          'artifacts/reports/verification/20261114/flutter-upgrade/ui/smoke-${width.toInt()}-$theme-$scale';
      final safe = Rect.fromLTRB(side, 44, width - side, height - 34);
      final frames = <Map<String, Object>>[];
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();

      void withinBounds(Finder finder, Rect bounds) {
        final rect = tester.getRect(finder);
        expect(rect.left, greaterThanOrEqualTo(bounds.left - .01));
        expect(rect.top, greaterThanOrEqualTo(bounds.top - .01));
        expect(rect.right, lessThanOrEqualTo(bounds.right + .01));
        expect(rect.bottom, lessThanOrEqualTo(bounds.bottom + .01));
      }
      void withinSafeArea(Finder finder) => withinBounds(finder, safe);

      Future<void> capture(String name) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('$prefix-$name.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });

      Future<void> tap(String tooltip, {Finder? within}) async {
        final tip = find.byTooltip(tooltip);
        final control = within == null
            ? tip
            : find.descendant(of: within, matching: tip);
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        await tester.tap(control);
        await tester.pumpAndSettle();
      }

      final toolbar = find.byKey(const ValueKey('floating-toolbar'));
      final window = Offset.zero & Size(width, height);
      final properties = find.byKey(const ValueKey('toolbar-property-bar'));
      Future<void> sampleAnimation(String phase) async {
        for (var frame = 0; frame <= 20; frame++) {
          if (frame > 0) await tester.pump(const Duration(milliseconds: 16));
          withinBounds(toolbar, window);
          final rect = tester.getRect(toolbar);
          if (properties.evaluate().isNotEmpty) withinSafeArea(properties);
          expect(tester.takeException(), isNull);
          frames.add({
            'phase': phase,
            'milliseconds': frame * 16,
            'toolbar': [rect.left, rect.top, rect.right, rect.bottom],
          });
          if (frame % 5 == 0) await capture('$phase-${frame * 16}');
        }
        await tester.pumpAndSettle();
      }

      await capture('library');
      await tester.tap(find.text(note.title));
      await tester.pumpAndSettle();
      withinBounds(toolbar, window);
      await tester.ensureVisible(find.byTooltip('书写笔'));
      await tester.longPress(find.byTooltip('书写笔'));
      await tester.pump();
      await sampleAnimation('properties');
      await tester.tapAt(Offset(safe.right - 12, safe.bottom - 12));
      await tester.pumpAndSettle();
      expect(properties, findsNothing);

      final grip = find.byKey(const ValueKey('toolbar-drag-handle'));
      final drag = await tester.startGesture(tester.getCenter(grip));
      await drag.moveTo(Offset(safe.left + 28, safe.top + 220));
      await tester.pump();
      await sampleAnimation('rotation');
      await drag.up();
      await tester.pumpAndSettle();
      withinBounds(toolbar, window);

      Future<void> openUtility() async {
        if (find.byTooltip('笔记与页面').evaluate().isEmpty) {
          await tap('更多工具');
        }
        await tap('笔记与页面');
      }

      await openUtility();
      await tap(
        '设置',
        within: find.byKey(const ValueKey('editor-utility-panel')),
      );
      expect(
        find.byKey(const ValueKey('editor-settings-panel')),
        findsOneWidget,
      );
      expect(find.byTooltip('关闭设置').hitTestable(), findsOneWidget);
      await capture('settings');
      await tap('关闭设置');
      await openUtility();
      await tap('重命名笔记', within: find.byKey(const ValueKey('page-workspace-heading')));
      expect(find.byType(NoteDialog), findsOneWidget);
      withinSafeArea(
        find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(NoteGlassSurface),
        ),
      );
      expect(find.text('取消').hitTestable(), findsOneWidget);
      expect(find.text('确定').hitTestable(), findsOneWidget);
      await capture('dialog');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 450));
      expect(repo.notebook(note.id)!.title, note.title);
      expect(tester.takeException(), isNull);
      await tester.runAsync(
        () => File('$prefix-frames.json').writeAsString(jsonEncode(frames)),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

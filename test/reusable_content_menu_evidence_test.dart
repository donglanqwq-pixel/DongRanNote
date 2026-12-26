import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  for (final variant in [
    (const Size(1180, 900), false),
    (const Size(1180, 900), true),
    (const Size(390, 600), false),
    (const Size(390, 600), true),
  ]) {
    final size = variant.$1;
    final tag = '${size.width.toInt()}-${variant.$2 ? 'dark' : 'light'}';
    testWidgets('manager menu animation rename and trash $tag', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(
        top: 24,
        bottom: 20,
        left: 12,
        right: 12,
      );
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': variant.$2 ? 'dark' : 'light'});
      await repo.saveNotebook(
        Notebook(
          id: 'template',
          title: '课堂推导页',
          kind: NotebookKind.template,
          pages: [
            NotePage(
              id: 'page',
              background: const PageBackground(kind: BackgroundKind.grid),
              objects: [
                NoteObject(
                  id: 'formula',
                  type: ObjectType.text,
                  text: 'T(au + bv)\n= aT(u) + bT(v)',
                  position: const Offset(40, 100),
                  width: 480,
                  height: 180,
                  fontSize: 32,
                ),
              ],
            ),
          ],
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      if (size.width < 900) {
        await tester.tap(find.byTooltip('打开导航'));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text('模板与素材'));
      await tester.tap(find.text('模板与素材'));
      await tester.pumpAndSettle();
      final frames = <Map<String, Object>>[];
      Rect globalRect(Finder finder) {
        final box = tester.renderObject<RenderBox>(finder);
        return Rect.fromPoints(
          box.localToGlobal(Offset.zero),
          box.localToGlobal(box.size.bottomRight(Offset.zero)),
        );
      }

      final safe = Rect.fromLTRB(12, 24, size.width - 12, size.height - 20);
      void checkBounds(String stage) {
        final rects = <String, Object>{'stage': stage};
        for (final key in ['card-menu-live-source', 'card-menu-items']) {
          final finder = find.byKey(ValueKey(key));
          if (finder.evaluate().isEmpty) continue;
          final rect = globalRect(finder);
          rects[key] = [rect.left, rect.top, rect.right, rect.bottom];
          expect(
            rect.left,
            greaterThanOrEqualTo(safe.left - .1),
            reason: '$stage $key left',
          );
          expect(
            rect.top,
            greaterThanOrEqualTo(safe.top - .1),
            reason: '$stage $key top',
          );
          expect(
            rect.right,
            lessThanOrEqualTo(safe.right + .1),
            reason: '$stage $key right',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(safe.bottom + .1),
            reason: '$stage $key bottom',
          );
        }
        frames.add(rects);
        expect(tester.takeException(), isNull);
      }

      Future<void> shot(String stage) async {
        checkBounds(stage);
        if (size.width == 390 && stage == 'enter-240') {
          final clipFinder = find.byWidgetPredicate(
            (widget) =>
                widget is ClipPath &&
                widget.clipper.runtimeType.toString() == '_CardBodyClip',
          );
          final clip = tester.widget<ClipPath>(clipFinder);
          final box = tester.renderObject<RenderBox>(clipFinder);
          final commandPoint = box.globalToLocal(
            tester.getCenter(find.text('删除')),
          );
          expect(
            clip.clipper!.getClip(box.size).contains(commandPoint),
            isFalse,
            reason: 'A partly revealed menu must not paint its command over the source card',
          );
        }
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/reusable-content/menu/$tag-$stage.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes);
          image.dispose();
        });
      }

      await tester.longPress(find.text('课堂推导页'));
      await tester.pump();
      for (var ms = 16; ms <= 368; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        checkBounds('enter-$ms');
        if ([80, 240, 368].contains(ms)) await shot('enter-$ms');
      }
      expect(find.text('重命名').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('重命名').hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var ms = 16; ms <= 288; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        checkBounds('exit-$ms');
        if (ms == 96) await shot('exit-$ms');
      }
      expect(find.byKey(const ValueKey('card-menu-items')), findsNothing);
      expect(repo.catalogEntry('template')!.title, '课堂推导页');
      await shot('closed');
      await tester.longPress(find.text('课堂推导页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '重命名后的课堂模板');
      await tester.tap(find.widgetWithText(FilledButton, '确定'));
      await tester.pumpAndSettle();
      expect(repo.catalogEntry('template')!.title, '重命名后的课堂模板');
      await shot('renamed');
      await tester.ensureVisible(find.text('重命名后的课堂模板'));
      await tester.longPress(find.text('重命名后的课堂模板'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(repo.catalogEntry('template')!.deletedAt, isNotNull);
      expect(find.text('重命名后的课堂模板'), findsNothing);
      // Built-in templates remain after deleting the only custom template.
      await tester.enterText(find.byType(TextField).last, '重命名后的课堂模板');
      await tester.pumpAndSettle();
      expect(find.text('还没有模板'), findsOneWidget);
      await shot('trashed');
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
      await tester.runAsync(
        () async => File(
          'artifacts/reports/verification/reusable-content/menu/$tag-frames.json',
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(frames)),
      );
    });
  }
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final dock in ['top', 'bottom', 'left', 'right']) {
    for (final width in [390.0, 1100.0]) {
      for (final dark in [false, true]) {
        testWidgets(
          'save recovery and secondary return never overlap $dock $width dark=$dark',
          (tester) async {
            tester.view.physicalSize = Size(width, 844);
            tester.view.devicePixelRatio = 1;
            tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 44,
              bottom: 34,
            );
            tester.platformDispatcher.textScaleFactorTestValue = 1.6;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            await tester.runAsync(() async {
              await (FontLoader('NotoSansSC')..addFont(
                    loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
                  ))
                  .load();
              await (FontLoader('packages/lucide_icons_flutter/Lucide')
                    ..addFont(
                      rootBundle.load(
                        'packages/lucide_icons_flutter/assets/lucide.ttf',
                      ),
                    ))
                  .load();
            });
            final raw = MemoryKeyValueStore();
            final repo = await LibraryRepository.open(store: raw);
            await repo.saveSettings({
              'toolbarDock': dock,
              'theme': dark ? 'dark' : 'light',
            });
            final note = await repo.createNotebook('保存恢复');
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: NotesApp(repository: repo),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('保存恢复'));
            await tester.pumpAndSettle();
            final editor = tester.state(find.byType(EditorScreen)) as dynamic;
            raw.failNextCommit = true;
            editor.editor.addObject(
              NoteObject(
                id: 'pending-edit',
                type: ObjectType.text,
                text: '保留当前编辑',
              ),
            );
            await tester.pump(const Duration(minutes: 2));
            await tester.pumpAndSettle();
            final more = find.byTooltip('更多工具');
            await tester.ensureVisible(more);
            await tester.pumpAndSettle();
            await tester.tap(more);
            await tester.pumpAndSettle();
            final failureText = find.textContaining('当前修改尚未保存');
            final surface = find
                .ancestor(
                  of: failureText,
                  matching: find.byType(NoteGlassSurface),
                )
                .first;
            final errorRect = tester.getRect(surface);
            final barRect = tester.getRect(
              find.byKey(const ValueKey('floating-toolbar')),
            );
            expect(errorRect.overlaps(barRect.inflate(7.9)), isFalse);
            expect(errorRect.left, greaterThanOrEqualTo(0));
            expect(errorRect.right, lessThanOrEqualTo(width));
            expect(errorRect.top, greaterThanOrEqualTo(44));
            expect(errorRect.bottom, lessThanOrEqualTo(810));
            expect(find.byTooltip('返回笔记库').hitTestable(), findsOneWidget);
            expect(find.text('重试保存').hitTestable(), findsOneWidget);
            expect(find.text('导出当前编辑').hitTestable(), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.runAsync(() async {
              final frame =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              final rgba = await frame.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final jpg = img.encodeJpg(
                img.Image.fromBytes(
                  width: frame.width,
                  height: frame.height,
                  bytes: rgba!.buffer,
                  numChannels: 4,
                ),
                quality: 76,
              );
              final file = File(
                'artifacts/reports/verification/toolbar-collapse-20261116/error-$dock-${width.toInt()}-${dark ? "dark" : "light"}.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(jpg);
              frame.dispose();
            });
            await tester.tap(find.text('重试保存'));
            // Retrying first drains the editor's asynchronous save barrier,
            // so the repository may have no queued write yet at button up.
            for (
              var i = 0;
              i < 20 && repo.notebook(note.id)!.pages.first.objects.isEmpty;
              i++
            ) {
              await tester.pump();
            }
            expect(repo.notebook(note.id)!.pages.first.objects, hasLength(1));
            await tester.pump();
            // The fading old panel must stop receiving input immediately.
            expect(find.text('重试保存').hitTestable(), findsNothing);
            await tester.pumpAndSettle();
            expect(failureText, findsNothing);
            expect(
              repo.notebook(note.id)!.pages.first.objects.single.text,
              '保留当前编辑',
            );
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            await tester.pumpAndSettle();
            await repo.close();
          },
        );
      }
    }
  }
}

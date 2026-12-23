import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/app_theme.dart';

void main() {
  test(
    'shared rectangular shapes are light corners, without shrinking targets',
    () {
      for (final brightness in Brightness.values) {
        final theme = buildNoteTheme(brightness);
        expect(noteCornerRadius, 8);
        for (final shape in [
          theme.cardTheme.shape,
          theme.dialogTheme.shape,
          theme.bottomSheetTheme.shape,
          theme.popupMenuTheme.shape,
          theme.chipTheme.shape,
          theme.menuTheme.style!.shape!.resolve({}),
        ]) {
          expect(shape, noteSurfaceShape);
        }
        for (final style in [
          theme.filledButtonTheme.style!,
          theme.elevatedButtonTheme.style!,
          theme.outlinedButtonTheme.style!,
          theme.textButtonTheme.style!,
        ]) {
          expect(style.shape!.resolve({}), noteSurfaceShape);
          expect(
            style.shape!.resolve({WidgetState.disabled}),
            noteSurfaceShape,
          );
          expect(style.minimumSize, isNull);
          expect(style.tapTargetSize, isNull);
          expect(style.padding, isNull);
        }
      }
    },
  );
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 1.6]) {
      testWidgets(
        'shape gallery ${brightness.name} $scale renders and dismisses',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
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
          });
          final key = GlobalKey();
          Future<void> capture(String stage) => tester.runAsync(() async {
            final image =
                await (key.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File(
              'artifacts/reports/verification/donglan/shapes-${brightness.name}-$scale-$stage.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
          await tester.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                home: Builder(
                  builder: (context) => Scaffold(
                    appBar: AppBar(title: const Text('笔记设置')),
                    body: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        const Card(
                          child: Padding(
                            padding: EdgeInsets.all(16),
                            child: Text('课堂笔记'),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const TextField(
                          decoration: InputDecoration(labelText: '名称'),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('保存笔记'),
                              content: const Text('课堂笔记'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(ctx),
                                  child: const Text('保存'),
                                ),
                              ],
                            ),
                          ),
                          child: const Text('打开对话框'),
                        ),
                        OutlinedButton(
                          onPressed: () => showModalBottomSheet<void>(
                            context: context,
                            builder: (ctx) => SafeArea(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text('导出笔记'),
                                    const SizedBox(height: 16),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('完成'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          child: const Text('打开面板'),
                        ),
                        ElevatedButton(
                          onPressed: () {},
                          child: const Text('新建笔记'),
                        ),
                        const FilledButton(
                          onPressed: null,
                          child: Text('未选择笔记'),
                        ),
                        const Wrap(
                          spacing: 8,
                          children: [
                            Chip(label: Text('收藏')),
                            Chip(label: Text('最近')),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await capture('gallery');
          await tester.tap(find.text('打开对话框'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await capture('dialog');
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          await tester.tap(find.text('打开面板'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await capture('sheet');
          await tester.tap(find.text('完成'));
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
          // Reopening after cancellation remains functional.
          await tester.tap(find.text('打开对话框'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('保存'));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

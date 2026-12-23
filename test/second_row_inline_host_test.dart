import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

import 'support/font_fixtures.dart';
import 'support/export_preview.dart';

void main() {
  testWidgets('inline result waits for content disposal', (tester) async {
    final source = GlobalKey();
    ToolbarPopoverSession? session;
    late StateSetter update;
    var disposed = false, completed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return FloatingToolbar(
                onPlacementChanged: (_) {},
                propertyAnchorKey: source,
                properties: session?.content(),
                children: [
                  TextButton(
                    key: source,
                    onPressed: () {
                      late final ToolbarPopoverSession next;
                      next = ToolbarPopoverSession(
                        anchor: source,
                        builder: (_) =>
                            _DisposalProbe(onDispose: () => disposed = true),
                        onClose: () => update(() => session = null),
                      );
                      update(() => session = next);
                      next.result.then((value) {
                        expect(disposed, isTrue);
                        expect(value, 7);
                        completed = true;
                      });
                    },
                    child: const Text('Open'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pump();

    expect(completed, isFalse);
    expect(disposed, isFalse);

    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(disposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final width in [390.0, 1180.0]) {
    for (final dark in [false, true]) {
      testWidgets('editor inline commands $width dark=$dark', (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = width == 390
            ? 1.6
            : 1;

        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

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
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        await repo.createNotebook('Inline commands');
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Inline commands'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byTooltip('更多工具'));
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
        Future<void> shot(String stage) => tester.runAsync(() async {
          final frame =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await frame.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/verification/second-row-inline-20261117/$width-$dark-$stage.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(img.decodePng(bytes)!, quality: 86),
          );
          frame.dispose();
        });
        Future<void> open(String tooltip, {bool hold = false}) async {
          final button = find.byTooltip(tooltip);
          await tester.ensureVisible(button);
          if (hold) {
            final gesture = await tester.startGesture(tester.getCenter(button));
            await tester.pump(const Duration(milliseconds: 249));
            expect(find.byType(ToolbarPopoverScope), findsNothing);
            await tester.pump(const Duration(milliseconds: 1));
            await tester.pumpAndSettle();
            expect(find.byType(ToolbarPopoverScope), findsOneWidget);
            await gesture.up();
          } else {
            await tester.tap(button);
          }
          await tester.pumpAndSettle();
          expect(find.byType(ToolbarPopoverScope), findsOneWidget);
          final toolbar = tester.widget<FloatingToolbar>(
            find.byType(FloatingToolbar),
          );
          expect(
            (tester.getRect(find.byKey(toolbar.propertyAnchorKey!)).center -
                    tester.getCenter(button))
                .distance,
            lessThan(1e-6),
          );
          final scope = tester.element(find.byType(ToolbarPopoverScope));
          expect(ModalRoute.of(scope), isNot(isA<PopupRoute>()));
          if (tooltip == '插入媒体') {
            expect(
              Focus.of(tester.element(find.text('从文件插入图片'))).hasPrimaryFocus,
              isFalse,
            );
          }
          expect(tester.takeException(), isNull);
        }

        Future<void> close(String tooltip) async {
          await tester.tap(find.byTooltip(tooltip));
          await tester.pumpAndSettle();
          expect(find.byType(ToolbarPopoverScope), findsNothing);
          expect(tester.takeException(), isNull);
        }

        final source = find.byTooltip('插入媒体');
        await tester.ensureVisible(source);
        await tester.tap(source);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final first = find.widgetWithText(TextButton, '从文件插入图片');
        expect(first, findsOneWidget);
        expect(first.hitTestable(), findsNothing);
        expect(
          tester.widget<TextButton>(first).style!.backgroundColor!.resolve({}),
          Colors.transparent,
        );
        await shot('media-no-default-highlight-during-entry');
        await tester.pumpAndSettle();
        expect(first.hitTestable(), findsOneWidget);
        await close('插入媒体');

        for (final name in ['插入媒体', '文件', '插入几何图形', '插入文字']) {
          await open(name);
          final first = tester.getSize(
            find.byKey(const ValueKey('toolbar-property-bar')),
          );
          await close(name);
          await open(name, hold: true);
          expect(
            tester.getSize(find.byKey(const ValueKey('toolbar-property-bar'))),
            first,
          );
          await close(name);
        }
        await open('插入媒体');
        await shot('horizontal-media');
        final handle = find.byKey(const ValueKey('toolbar-drag-handle'));
        final before = tester.getCenter(handle);
        await tester.drag(handle, const Offset(-30, 80));
        await tester.pumpAndSettle();
        expect(tester.getCenter(handle), isNot(before));
        expect(find.byType(ToolbarPopoverScope), findsOneWidget);
        await shot('dragged-media');
        // Another live source replaces this content using the property morph.
        await tester.ensureVisible(find.byTooltip('文件'));
        await tester.tap(find.byTooltip('文件'));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.ensureVisible(find.byTooltip('插入媒体'));
        await tester.tap(find.byTooltip('插入媒体'));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.ensureVisible(find.byTooltip('文件'));
        await tester.tap(find.byTooltip('文件'));
        await tester.pumpAndSettle();
        expect(find.text('导入 PDF'), findsOneWidget);
        expect(find.text('从相册插入图片'), findsNothing);
        await shot('horizontal-files');
        await tester.tap(find.text('导出 PDF / 图片'));
        await settleExportPreview(tester);
        expect(find.text('导出笔记'), findsOneWidget);
        expect(find.byType(ToolbarPopoverScope), findsOneWidget);
        final toolbar = tester.widget<FloatingToolbar>(
          find.byType(FloatingToolbar),
        );
        final files = tester.widget<NoteMenuButton<String>>(
          find
              .ancestor(
                of: find.byTooltip('文件'),
                matching: find.byType(NoteMenuButton<String>),
              )
              .first,
        );
        expect(toolbar.propertyAnchorKey, files.key);
        await shot('export');
        await tester.ensureVisible(find.text('取消'));
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(ToolbarPopoverScope), findsNothing);
        FilePicker.platform = _ImagePicker(
          Uint8List.fromList(img.encodeJpg(img.Image(width: 80, height: 60))),
        );
        for (final source in ['插入媒体', '文件']) {
          await open(source);
          await tester.tap(find.text(source == '文件' ? '导入图片页' : '从文件插入图片'));
          for (
            var i = 0;
            i < 60 && find.byType(CropDialog).evaluate().isEmpty;
            i++
          ) {
            await tester.pump(const Duration(milliseconds: 20));
            if (find.byType(CropDialog).evaluate().isNotEmpty) break;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
          }
          await tester.pump(const Duration(milliseconds: 180));
          await shot(
            source == '文件' ? 'file-decode-before' : 'media-decode-before',
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 80)),
          );
          await tester.pumpAndSettle();
          expect(find.byType(CropDialog), findsOneWidget);
          expect(find.byType(ToolbarPopoverScope), findsOneWidget);
          final toolbar = tester.widget<FloatingToolbar>(
            find.byType(FloatingToolbar),
          );
          expect(
            (tester.getRect(find.byKey(toolbar.propertyAnchorKey!)).center -
                    tester.getCenter(find.byTooltip(source)))
                .distance,
            lessThan(1e-6),
          );
          await shot(source == '文件' ? 'file-crop' : 'media-crop');
          if (source == '文件') {
            final editor = tester
                .widget<NoteCanvas>(find.byType(NoteCanvas))
                .editor;
            final originalId = editor.page.id;
            editor.addObject(
              NoteObject(
                id: 'during-crop',
                type: ObjectType.text,
                text: 'Kept edit',
              ),
            );
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.text('应用裁剪'));
            expect(find.text('应用裁剪').hitTestable(), findsOneWidget);
            await shot('file-crop-action');
            await tester.tap(find.text('应用裁剪'));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 80)),
            );
            await tester.pumpAndSettle();
            expect(
              editor.notebook.pages
                  .firstWhere((p) => p.id == originalId)
                  .objects
                  .any((o) => o.id == 'during-crop'),
              isTrue,
            );
            expect(
              editor.notebook.pages.where(
                (p) => p.background.kind == BackgroundKind.image,
              ),
              hasLength(1),
            );
          } else {
            await tester.ensureVisible(find.text('取消'));
            await tester.tap(find.text('取消'));
            await tester.pumpAndSettle();
          }
          expect(find.byType(ToolbarPopoverScope), findsNothing);
          expect(tester.takeException(), isNull);
        }
        await open('插入媒体');
        // Maintain an open session while changing every dock and orientation.
        for (final point in [
          Offset(18, 380),
          Offset(width - 18, 380),
          Offset(width / 2, 940),
          Offset(width / 2, 60),
        ]) {
          final gesture = await tester.startGesture(tester.getCenter(handle));
          await gesture.moveTo(point);
          await tester.pump(const Duration(milliseconds: 30));
          await gesture.up();
          await tester.pumpAndSettle();
          expect(find.byType(ToolbarPopoverScope), findsOneWidget);
          expect(tester.takeException(), isNull);
          final toolbar = tester.widget<FloatingToolbar>(
            find.byType(FloatingToolbar),
          );
          final bounds = tester.getRect(find.byKey(toolbar.propertyAnchorKey!));
          // The connection painter resolves the live source and visible panel.
          final connection = tester
              .widgetList<CustomPaint>(find.byType(CustomPaint))
              .map((w) => w.foregroundPainter ?? w.painter)
              .where(
                (p) => p.runtimeType.toString() == '_ToolPropertyConnection',
              )
              .single;
          final geometry = (connection as dynamic).geometry();
          final origin = geometry.globalOrigin as Offset;
          expect(
            ((geometry.anchor as Offset) + origin - bounds.center).distance,
            lessThan(1e-6),
          );
          await shot('dock-${point.dx}-${point.dy}');
        }
        await close('插入媒体');
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }
}

class _DisposalProbe extends StatefulWidget {
  const _DisposalProbe({required this.onDispose});
  final VoidCallback onDispose;
  @override
  State<_DisposalProbe> createState() => _DisposalProbeState();
}

class _DisposalProbeState extends State<_DisposalProbe> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => closeToolbarPopover(context, 7),
    child: const Text('Close'),
  );
}

class _ImagePicker extends FilePicker {
  _ImagePicker(this.bytes);
  final Uint8List bytes;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'source.jpg', size: bytes.length, bytes: bytes),
  ]);
}

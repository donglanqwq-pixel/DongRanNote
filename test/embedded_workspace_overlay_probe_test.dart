import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

import 'package:flutter/services.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';

class _Picker extends FilePicker {
  _Picker(this.files);
  final List<PlatformFile>? files;
  int calls = 0;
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
  }) async {
    calls++;
    expectSync(allowMultiple, isTrue);
    expectSync(withData, isTrue);
    return files == null ? null : FilePickerResult(files!);
  }
}

void main() {
  testWidgets('workspace image crop and files overlap probe', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    final picture = img.Image(width: 240, height: 160);
    img.fill(picture, color: img.ColorRgb8(42, 78, 120));
    img.fillRect(
      picture,
      x1: 24,
      y1: 24,
      x2: 216,
      y2: 136,
      color: img.ColorRgb8(235, 185, 100),
    );
    final bytes = Uint8List.fromList(img.encodePng(picture));
    FilePicker.platform = _Picker([
      PlatformFile(name: 'probe.png', size: bytes.length, bytes: bytes),
    ]);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final created = await repo.createNotebook('探测');
    final note = created.copyWith(
      pages: [
        for (var i = 0; i < 20; i++)
          NotePage(id: 'probe-$i', bookmarked: true, label: '书签 $i'),
      ],
    );
    await repo.saveNotebook(note);
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.light).copyWith(
            textTheme: buildNoteTheme(Brightness.light).textTheme
                .apply(fontFamily: 'NotoSansSC'),
          ),
          home: EditorScreen(repository: repo, notebook: note),
        ),
      ),
    );
    Future<void> shot(String phase) => tester.runAsync(() async {
      final frame =
          await (capture.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final file = File(
        'artifacts/reports/verification/embedded-page-workspace-20261117/overlay-$phase.jpg',
      );
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(img.encodeJpg(img.decodePng(bytes)!, quality: 85));
      frame.dispose();
    });
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('笔记与页面'));
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('editor-utility-panel'));
    for (final label in ['适合页面', '视口 100%', '画布归正 0°']) {
      final quick = find.descendant(of: panel, matching: find.byTooltip(label));
      expect(quick.hitTestable(), findsOneWidget);
      await tester.tap(quick);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
    }
    await shot('default-workspace');
    final toolbar = find.byKey(const ValueKey('floating-toolbar'));
    final toolbarBefore = tester.getRect(toolbar);
    await tester.drag(
      find.byKey(const ValueKey('toolbar-drag-handle')),
      const Offset(0, 720),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(toolbar), isNot(toolbarBefore));
    final filesAccessible = find
        .byTooltip('文件')
        .hitTestable()
        .evaluate()
        .isNotEmpty;
    expect(filesAccessible, isTrue);
    expect(find.byTooltip('收起工具栏').hitTestable(), findsOneWidget);
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    expect(panel, findsOneWidget);
    final outer = tester
        .widget<SingleChildScrollView>(
          find.byKey(const ValueKey('page-workspace-scroll')),
        )
        .controller!;
    await tester.tap(find.byTooltip('纸张样式'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('书签'));
    await tester.pumpAndSettle();
    expect(outer.position.maxScrollExtent, greaterThan(0));
    outer.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.drag(find.byTooltip('书签'), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(outer.offset, greaterThan(0));
    await tester.ensureVisible(find.byTooltip('书签'));
    await tester.tap(find.byTooltip('书签'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('纸张样式'));
    await tester.tap(find.byTooltip('纸张样式'));
    await tester.pumpAndSettle();
    outer.jumpTo(0);
    await tester.pumpAndSettle();
    final before = canvas.viewport.translation;
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(380, 500),
        scrollDelta: Offset(0, 20),
      ),
    );
    await tester.pumpAndSettle();
    expect(canvas.viewport.translation, isNot(before));
    expect(panel, findsOneWidget);
    final count = canvas.editor.notebook.pages.length;
    await tester.tap(find.byTooltip('页面导航'));
    await tester.pumpAndSettle();
    final thumbnail = find.byKey(
      ValueKey('page-thumbnail-${canvas.editor.notebook.pages.first.id}'),
    );
    await tester.ensureVisible(thumbnail);
    await tester.longPress(thumbnail);
    await tester.pumpAndSettle();
    await tester.tap(find.text('插入图片页'));
    for (
      var i = 0;
      i < 150 && find.byType(CropDialog).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(find.byType(CropDialog), findsOneWidget);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final apply = find.text('应用裁剪');
    expect(apply.hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '应用裁剪'))
          .onPressed,
      isNotNull,
    );
    await shot('crop');
    await tester.tap(apply);
    for (
      var i = 0;
      i < 150 && find.byType(CropDialog).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(find.byType(CropDialog), findsNothing);
    expect(panel, findsOneWidget);
    expect(canvas.editor.notebook.pages.length, greaterThan(count));
    expect(canvas.editor.page.background.assetId, isNotNull);
    expect(
      find.descendant(of: panel, matching: find.textContaining('纸张主题')),
      findsNothing,
    );
    await shot('crop-applied');
    final file = File(
      'artifacts/reports/verification/embedded-page-workspace-20261117/overlay-probe.txt',
    );
    file.writeAsStringSync(
      'files/hide/apply hitTestable: true\ncrop applied, inserted page retained, workspace open\nworkspace outer scroll and outside canvas wheel passed',
    );
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}

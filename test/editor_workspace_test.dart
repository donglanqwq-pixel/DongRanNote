import 'dart:io';

import 'package:image/image.dart' as img;

import 'package:file_picker/file_picker.dart';
import 'package:lightweight_notes/core/reusable_content.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/builtin_template_examples.dart';

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/floating_toolbar.dart';

import 'support/font_fixtures.dart';

class _SplitStore extends MemoryKeyValueStore {
  bool rejectSave = false;
  int rejected = 0;

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (rejectSave && writes.keys.any((key) => key.startsWith('notebook/'))) {
      rejected++;
      throw StateError('Simulated write failure');
    }
    await super.commit(writes, deletes: deletes);
  }
}

class _SnowPicker extends FilePicker {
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
  }) {
    return rootBundle
        .load(builtinSnowNightAsset)
        .then(
          (data) => FilePickerResult([
            PlatformFile(
              name: 'snow.jpg',
              size: data.lengthInBytes,
              bytes: Uint8List.sublistView(data),
            ),
          ]),
        );
  }
}

Future<Uint8List> _captureEditor(WidgetTester tester, String name) async {
  await tester.tap(find.byTooltip('框选截图'));
  for (
    var i = 0;
    i < 100 && find.byType(NoteScreenshotDialog).evaluate().isEmpty;
    i++
  ) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pumpAndSettle();
  final divider = find.byKey(const ValueKey('split-divider'));
  if (divider.evaluate().isNotEmpty) {
    final fade = find.ancestor(
      of: divider,
      matching: find.byType(FadeTransition),
    );
    expect(tester.widget<FadeTransition>(fade.first).opacity.value, 0);
  }
  final image = tester
      .widget<NoteScreenshotDialog>(find.byType(NoteScreenshotDialog))
      .image;
  final bytes = await tester.runAsync(() async {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final outputFile = File('artifacts/reports/verification/$name.png');
    await outputFile.parent.create(recursive: true);
    await outputFile.writeAsBytes(png!.buffer.asUint8List());
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer
        .asUint8List();
  });
  await tester.tap(find.byTooltip('关闭截图'));
  await tester.pumpAndSettle();
  return bytes!;
}

void main() {
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  testWidgets('paper crop, size, template and independent window image', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1220, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FilePicker.platform = _SnowPicker();
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({'theme': 'light', 'toolbarDock': 'bottom'});
    final wallpaper = img.Image(width: 32, height: 32);
    img.fill(wallpaper, color: img.ColorRgb8(100, 140, 155));
    await repo.setEditorWindowBackground(
      img.encodePng(wallpaper),
      filename: 'background.png',
      mimeType: 'image/png',
    );
    final note = await repo.createNotebook('背景笔记');
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: NotesApp(repository: repo),
      ),
    );
    Future<void> tap(Finder f, {bool loading = false}) async {
      await tester.ensureVisible(f.first);
      await tester.pumpAndSettle();
      await tester.tap(f.first);
      if (loading) {
        await tester.pump(const Duration(milliseconds: 250));
        return;
      }
      await tester.pumpAndSettle();
    }

    Future<void> rendered(String label) async {
      await tester.runAsync(() async {
        final image =
            await (key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('artifacts/reports/verification')
            .create(recursive: true);
        await File('artifacts/reports/verification/paper-$label.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tester.pumpAndSettle();
    await tap(find.text(note.title));
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    expect(canvas.transparentBackdrop, isTrue);
    final editor = canvas.editor;
    await tap(find.byTooltip('更多工具'));
    await tap(find.byTooltip('笔记与页面'));
    Future<void> togglePaper() async {
      final heading = find.text('纸张样式');
      await tester.ensureVisible(heading);
      await tester.pumpAndSettle();
      final previous = debugOnRebuildDirtyWidget;
      var controls = 0;
      var unrelated = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        if (element.widget is PaperStyleControls) controls++;
        if (element.widget is NoteCanvas || element.widget is FloatingToolbar) {
          unrelated++;
        }
        previous?.call(element, built);
      };
      try {
        await tester.tap(heading);
        await tester.pump();
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(unrelated, 0);
      expect(controls, 0);
    }

    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(PaperStyleControls), findsNothing);
    final fields = tester.state(
      find.descendant(
        of: find.byKey(
          const ValueKey('page-paper-section'),
          skipOffstage: false,
        ),
        matching: find.byType(PaperStyleControls, skipOffstage: false),
        skipOffstage: false,
      ),
    );
    await togglePaper();
    expect(tester.state(find.byType(PaperStyleControls)), same(fields));
    await tap(find.byTooltip('图片背景'));
    await tap(find.text('从文件选择'), loading: true);
    final preview = find.descendant(
      of: find.byType(CropDialog),
      matching: find.byType(RawImage),
    );
    for (var i = 0; i < 100 && preview.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pumpAndSettle();
    expect(preview, findsOneWidget);
    expect(find.text('自由'), findsNothing);
    await tester.dragFrom(tester.getCenter(preview), const Offset(-84, 0));
    await tester.pumpAndSettle();
    await rendered('crop');
    await tap(find.text('应用裁剪'));
    for (var i = 0; i < 80 && editor.page.background.assetId == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    final bg = editor.page.background;
    expect(bg.kind, BackgroundKind.image);
    expect(bg.crop.center.dx, lessThan(.5));
    expect(
      bg.crop.size.aspectRatio * 16 / 9,
      closeTo(editor.page.width / editor.page.height, 1e-6),
    );
    await tap(find.byKey(const ValueKey('paper-size-方形')));
    expect(editor.page.background.assetId, bg.assetId);
    expect(editor.page.background.crop.size.aspectRatio, closeTo(9 / 16, 1e-6));
    canvas.viewport.zoomAt(const Offset(610, 430), .92);
    for (var i = 0; i < 80 && canvas.media.image(bg.assetId!) == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(canvas.media.image(bg.assetId!), isNotNull);
    await tester.pumpAndSettle();
    final loadedImage = canvas.media.image(bg.assetId!);
    await togglePaper();
    await togglePaper();
    expect(canvas.media.image(bg.assetId!), same(loadedImage));
    await tester.ensureVisible(find.text('图片背景').first);
    await tester.pumpAndSettle();
    await rendered('square');
    final reference = await tester.runAsync(() async {
      final frame =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final pixels = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.dispose();
      return pixels!.buffer.asUint8List();
    });
    final captured = await _captureEditor(tester, 'paper-captured');
    // Compare the unobscured inner photo region, leaving the toolbar and
    // panel out of the reference. Solid placeholders must not pass.
    final colors = <int>{};
    for (int y = 300; y < 700; y += 11) {
      final offset = (1220 * y + 400) * 4;
      expect(
        listEquals(
          captured.sublist(offset, offset + 1600),
          reference!.sublist(offset, offset + 1600),
        ),
        isTrue,
      );
      for (int x = 0; x < 1600; x += 32) {
        colors.add(captured[offset + x]);
      }
    }
    expect(colors.length, greaterThan(70));
    expect(find.text('图片背景').hitTestable(), findsOneWidget);
    final template = await repo.createReusableContent(
      source: editor.notebook,
      page: editor.page,
      kind: NotebookKind.template,
      title: '雪夜方形',
      expectedRestoreEpoch: repo.restoreEpoch,
    );
    final copy = instantiatePageTemplate(template, destinationNoteId: 'other');
    expect(copy.background.crop, editor.page.background.crop);
    expect(copy.background.assetId, bg.assetId);
    editor.undo();
    expect(editor.page.background.crop, bg.crop);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets(
    'split library: cancel, browse folders and create the second note',
    (tester) async {
      tester.view.physicalSize = const Size(1120, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final first = await repo.createNotebook('课堂笔记');
      final folder = await repo.createFolder('数学');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text(first.title));
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      final original = tester.state(find.byType(NoteCanvas));
      await tap(find.text('分屏打开'));
      expect(find.text('选择'), findsNothing);
      expect(find.text('回收站'), findsNothing);
      await tap(find.byTooltip('取消分屏打开'));
      expect(tester.state(find.byType(NoteCanvas)), same(original));
      await tap(find.text('分屏打开'));
      await tap(find.byKey(ValueKey('folder-card-${folder.id}')));
      await tap(find.text('新建笔记'));
      await tap(find.text('取消'));
      expect(repo.notebooks, hasLength(1));
      await tap(find.byTooltip('新建笔记'));
      await tester.enterText(
        find.byKey(const ValueKey('new-note-name')),
        '习题草稿',
      );
      await tap(find.text('开始写'));
      expect(find.byType(NoteCanvas), findsNWidgets(2));
      expect(find.byType(FloatingToolbar), findsOneWidget);
      expect(
        repo.notebooks.singleWhere((n) => n.title == '习题草稿').folderId,
        folder.id,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets('split library: favorites and search exclude the active note', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1120, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final first = await repo.createNotebook('同名笔记');
    final folder = await repo.createFolder('第二章');
    final second = await repo.createNotebook(first.title, folderId: folder.id);
    await repo.saveNotebook(second.copyWith(favorite: true));
    SplitNoteChoice? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selected = await LibraryScreen.pickForSplit(
                context,
                repository: repo,
                currentNoteId: first.id,
              );
            },
            child: const Text('选取'),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('选取'));
    await tap(find.text('收藏'));
    expect(find.byKey(ValueKey('note-card-${second.id}')), findsOneWidget);
    await tap(find.text('最近打开'));
    expect(find.byKey(ValueKey('note-card-${first.id}')), findsNothing);
    await tap(find.byTooltip('搜索'));
    await tester.enterText(find.byType(TextFormField), first.title);
    // The results can be selected while the remaining pages are indexing.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1 处匹配'), findsOneWidget);
    expect(find.byKey(const ValueKey('search-hit-1')), findsNothing);
    await tap(find.byKey(const ValueKey('search-hit-0')));
    expect(selected?.id, second.id);
    expect(selected?.hit?.noteId, second.id);
    await repo.close();
  });

  for (final spec in [
    (size: const Size(1220, 860), theme: 'light', scale: 1.0),
    (size: const Size(390, 844), theme: 'dark', scale: 1.3),
  ]) {
    testWidgets('shared editor ${spec.theme}', (tester) async {
      tester.view.physicalSize = spec.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      if (spec.theme == 'light') {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
      }
      final store = _SplitStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveSettings({
        'theme': spec.theme,
        'toolbarDock': 'bottom',
        'pencilTool': 'pen',
      });
      for (final id in ['a', 'b']) {
        await repo.saveNotebook(
          Notebook(
            id: id,
            title: id == 'a' ? '课堂笔记' : '演算草稿',
            scratchpadMode: id == 'b',
            pages: [
              NotePage(id: '$id-1'),
              NotePage(id: '$id-2'),
            ],
          ),
        );
      }
      final capture = GlobalKey();
      Future<void> layout(Size size) => tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 24, bottom: 20),
              textScaler: TextScaler.linear(spec.scale),
            ),
            child: NotesApp(repository: repo),
          ),
        ),
      );
      await layout(spec.size);
      Future<void> settle() async {
        await tester.pumpAndSettle(
          const Duration(milliseconds: 60),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 5),
        );
      }

      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await settle();
      }

      Future<void> shot(String name) async {
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final pixels = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: data!.buffer,
            bytesOffset: data.offsetInBytes,
            numChannels: 4,
          );
          await Directory('artifacts/reports/verification/split-resize')
              .create(recursive: true);
          await File(
            'artifacts/reports/verification/split-resize/${spec.theme}-$name.jpg',
          ).writeAsBytes(img.encodeJpg(pixels, quality: 85));
          image.dispose();
        });
      }

      await settle();
      await tap(find.text('课堂笔记'));
      await tap(find.byTooltip('更多工具'));
      await tap(find.byTooltip('笔记与页面'));
      expect(find.text('对照阅读'), findsNothing);
      await tester.tapAt(Offset(spec.size.width - 25, 110));
      await settle();
      expect(find.text('分屏打开'), findsOneWidget);
      await tap(find.text('分屏打开'));
      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(find.byTooltip('导入'), findsNothing);
      expect(find.text('课堂笔记').hitTestable(), findsNothing);
      if (spec.size.width < 600) {
        final first = tester.getRect(find.byKey(const ValueKey('note-card-b')));
        expect(first.left, lessThan(30));
        expect(
          first.width,
          closeTo((spec.size.width - 2 * first.left - 10) / 2, 1),
        );
      }
      await shot('library');
      await tester.tap(find.text('演算草稿').last);
      for (
        var i = 0;
        i < 40 && find.byType(NoteCanvas).evaluate().length < 2;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 100));
      await shot('enter');
      await settle();
      expect(find.byKey(const ValueKey('split-notes')), findsOneWidget);
      await tap(find.byTooltip('关闭笔记与页面'));
      expect(find.text('演算草稿').hitTestable(), findsNothing);
      expect(find.byType(NoteCanvas), findsNWidgets(2));
      expect(find.byType(FloatingToolbar), findsOneWidget);
      final toolbar = tester.state(find.byType(FloatingToolbar));
      Finder pane(String id) => find.byWidgetPredicate(
        (w) => w is NoteCanvas && w.editor.notebook.id == id,
      );
      final a = tester.widget<NoteCanvas>(pane('a')).editor;
      final b = tester.widget<NoteCanvas>(pane('b')).editor;
      final next = find.byKey(const ValueKey('toolbar-next'));
      if (spec.size.width < 600) {
        // On phones the fixed-size actions scroll; only More stays pinned.
        await tester.drag(
          find.byKey(const ValueKey('toolbar-actions')),
          const Offset(-200, 0),
        );
        await settle();
        expect(find.byTooltip('更多工具').hitTestable(), findsOneWidget);
      }
      expect(next.hitTestable(), findsOneWidget);
      await tap(next);
      expect(b.pageIndex, 1);
      expect(a.pageIndex, 0);
      if (spec.size.width < 600) {
        await tester.drag(
          find.byKey(const ValueKey('toolbar-actions')),
          const Offset(200, 0),
        );
        await settle();
      }
      Future<void> draw(String id) async {
        final gesture = await tester.startGesture(
          tester.getCenter(pane(id)),
          kind: PointerDeviceKind.stylus,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(40, 20));
        await gesture.moveBy(const Offset(22, -36));
        await gesture.up();
        await settle();
        expect(tester.state(find.byType(FloatingToolbar)), same(toolbar));
      }

      await draw('a');
      expect(a.page.objects, hasLength(1));
      expect(next, findsNothing);
      final viewA = tester.widget<NoteCanvas>(pane('a')).viewport;
      viewA.pan(const Offset(10, -15));
      await settle();
      var positionA = viewA.translation;
      final dynamic active = tester.state(
        find.ancestor(of: pane('a'), matching: find.byType(EditorScreen)),
      );
      const custom = BrushPreset(color: 0xffb13349, width: 5);
      await active.changeBrush(custom);
      await tester.pump();
      await draw('b');
      expect(b.page.objects.single.color, custom.color);
      expect(a.page.objects.single.color, isNot(custom.color));
      expect(
        tester.widget<NoteCanvas>(pane('a')).viewport.translation,
        positionA,
      );
      expect(b.page.objects, hasLength(1));
      expect(next, findsOneWidget);
      await shot('both');
      final horizontal = spec.size.width > spec.size.height;
      double extent(Size size) => horizontal ? size.width : size.height;
      double firstExtent() => extent(tester.getSize(pane('a'))) + 1;
      final wholeExtent = extent(spec.size);
      final grip = find.byKey(const ValueKey('split-divider-grip'));
      final viewB = tester.widget<NoteCanvas>(pane('b')).viewport;
      viewB.pan(const Offset(12, -6));
      await settle();
      final centerA = viewA.screenToDocument(
        tester.getSize(pane('a')).center(Offset.zero),
      );
      final centerB = viewB.screenToDocument(
        tester.getSize(pane('b')).center(Offset.zero),
      );
      final scales = [viewA.scale, viewB.scale];
      final focus = FocusManager.instance.primaryFocus;
      Future<void> resize(
        double fraction,
        PointerDeviceKind kind, {
        Offset? start,
        String? captureName,
      }) async {
        final gesture = await tester.startGesture(
          start ?? tester.getCenter(grip),
          kind: kind,
        );
        await gesture.moveBy(
          horizontal
              ? Offset(wholeExtent * fraction, 0)
              : Offset(0, wholeExtent * fraction),
        );
        await tester.pump();
        if (captureName != null) await shot(captureName);
        await gesture.up();
        await settle();
      }

      expect(firstExtent(), closeTo(wholeExtent / 2, .01));
      await resize(
        .16,
        spec.theme == 'light'
            ? PointerDeviceKind.mouse
            : PointerDeviceKind.touch,
        captureName: 'pressed',
      );
      expect(firstExtent(), closeTo(wholeExtent * .66, .01));
      expect(
        next,
        findsOneWidget,
        reason: 'divider must not switch active note',
      );
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(tester.state(find.byType(FloatingToolbar)), same(toolbar));
      expect(
        (viewA.screenToDocument(tester.getSize(pane('a')).center(Offset.zero)) -
                centerA)
            .distance,
        lessThan(1e-6),
      );
      expect(
        (viewB.screenToDocument(tester.getSize(pane('b')).center(Offset.zero)) -
                centerB)
            .distance,
        lessThan(1e-6),
      );
      expect([viewA.scale, viewB.scale], scales);
      await shot('dragged');
      final secondary = await tester.startGesture(
        tester.getCenter(grip),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await secondary.moveBy(
        horizontal ? const Offset(70, 0) : const Offset(0, 70),
      );
      await secondary.up();
      await settle();
      expect(firstExtent(), closeTo(wholeExtent * .66, .01));
      // A second contact on the divider cannot cancel an active canvas stroke.
      // In portrait the expanded bottom toolbar overlaps the lower half of B.
      final pen = await tester.startGesture(
        tester.getCenter(pane('b')) + Offset(30, horizontal ? 30 : -35),
        pointer: 41,
        kind: PointerDeviceKind.stylus,
      );
      await tester.pump();
      expect(
        tester.widget<NoteCanvas>(pane('b')).coordinator.hasActiveTransaction,
        isTrue,
        reason: 'the pen must reach the sheet before the divider is touched',
      );
      final lockedExtent = firstExtent();
      await resize(-.12, PointerDeviceKind.touch);
      expect(firstExtent(), lockedExtent);
      expect(
        tester.widget<NoteCanvas>(pane('b')).coordinator.hasActiveTransaction,
        isTrue,
      );
      await pen.cancel();
      await settle();
      // Both ends of the line work, not just the central grip.
      final boundary = firstExtent();
      await resize(
        -.10,
        PointerDeviceKind.stylus,
        start: horizontal ? Offset(boundary, 100) : Offset(32, boundary),
      );
      expect(firstExtent(), closeTo(wholeExtent * .56, .01));
      await resize(2, PointerDeviceKind.touch);
      expect(
        extent(tester.getSize(pane('b'))),
        greaterThanOrEqualTo((horizontal ? 160 : 180) - 1e-6),
      );
      await tester.tapAt(tester.getCenter(grip));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(tester.getCenter(grip));
      await settle();
      expect(firstExtent(), closeTo(wholeExtent / 2, .01));
      final semantics = tester.ensureSemantics();
      await tester.pump();
      final node = tester.getSemantics(
        find.byKey(const ValueKey('split-divider')),
      );
      node.owner!.performAction(node.id, ui.SemanticsAction.increase);
      await settle();
      expect(firstExtent(), closeTo(wholeExtent * .55, .01));
      node.owner!.performAction(node.id, ui.SemanticsAction.decrease);
      await settle();
      expect(firstExtent(), closeTo(wholeExtent / 2, .01));
      semantics.dispose();
      await resize(.14, PointerDeviceKind.touch);
      final rotated = Size(spec.size.height, spec.size.width);
      tester.view.physicalSize = rotated;
      await layout(rotated);
      await settle();
      final rotatedSize = tester.getSize(pane('a'));
      final rotatedExtent = horizontal
          ? rotatedSize.height + 1
          : rotatedSize.width + 1;
      expect(rotatedExtent, closeTo(wholeExtent * .64, .01));
      await shot('rotated');
      tester.view.physicalSize = spec.size;
      await layout(spec.size);
      await settle();
      expect(firstExtent(), closeTo(wholeExtent * .64, .01));
      final narrow = horizontal ? const Size(300, 220) : const Size(220, 300);
      tester.view.physicalSize = narrow;
      await layout(narrow);
      await settle();
      expect(firstExtent(), closeTo(extent(narrow) / 2, .01));
      expect(
        tester.getSize(find.byKey(const ValueKey('split-divider'))),
        const Size.square(44),
      );
      await shot('narrow');
      tester.view.physicalSize = spec.size;
      await layout(spec.size);
      await settle();
      expect(firstExtent(), closeTo(wholeExtent * .64, .01));
      await tester.tapAt(tester.getCenter(grip));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(tester.getCenter(grip));
      await settle();
      positionA = viewA.translation;
      await tap(find.byTooltip('撤销'));
      expect(b.page.objects, isEmpty);
      expect(a.page.objects, hasLength(1));
      await tap(find.byTooltip('重做'));
      await tap(find.byTooltip('笔记与页面'));
      await shot('panel');
      for (final id in ['a', 'b']) {
        final size = tester.getSize(find.byKey(ValueKey('close-pane-$id')));
        expect(size.shortestSide, greaterThanOrEqualTo(44));
      }
      if (spec.theme == 'light') {
        final frozen = await _captureEditor(tester, 'split-captured');
        for (final id in ['a', 'b']) {
          final mid = tester.getCenter(pane(id));
          var inkPixels = 0;
          for (var y = mid.dy.toInt() - 50; y < mid.dy + 55; y++) {
            for (var x = mid.dx.toInt() - 10; x < mid.dx + 100; x++) {
              final offset = (y * 1220 + x) * 4;
              final r = frozen[offset],
                  g = frozen[offset + 1],
                  b = frozen[offset + 2];
              if (g < 140 && (id == 'a' ? b > r : r > b)) inkPixels++;
            }
          }
          expect(inkPixels, greaterThan(40), reason: 'ink in pane $id');
        }
      }
      await tap(find.byKey(const ValueKey('select-pane-a')));
      expect(next, findsNothing);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('scratchpad-mode')),
            )
            .value,
        isFalse,
      );
      expect(viewA.translation, positionA);
      await shot('switch');
      await resize(.13, PointerDeviceKind.touch);
      expect(next, findsNothing, reason: 'divider keeps the first pane active');
      final swap = find.byKey(const ValueKey('swap-panes'));
      expect(find.byTooltip('交换位置'), findsOneWidget);
      expect(tester.getSize(swap), const Size.square(44));
      final titleA = find.byKey(const ValueKey('select-pane-a'));
      final titleB = find.byKey(const ValueKey('select-pane-b'));
      expect(tester.getCenter(titleA).dx, lessThan(tester.getCenter(swap).dx));
      expect(tester.getCenter(swap).dx, lessThan(tester.getCenter(titleB).dx));
      final paneStateA = tester.state(pane('a'));
      final paneStateB = tester.state(pane('b'));
      final rectA = tester.getRect(pane('a'));
      final rectB = tester.getRect(pane('b'));
      final dividerRect = tester.getRect(grip);
      final swapCenterA = viewA.screenToDocument(
        rectA.size.center(Offset.zero),
      );
      final swapCenterB = viewB.screenToDocument(
        rectB.size.center(Offset.zero),
      );
      final objectsA = a.page.objects.length;
      final objectsB = b.page.objects.length;
      await tester.tap(swap);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getRect(grip), dividerRect);
      // Neither pane selection nor shared editing may leak through the swap.
      await tester.tap(titleB, warnIfMissed: false);
      await tester.tap(find.byTooltip('撤销'), warnIfMissed: false);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(a.page.objects, hasLength(objectsA));
      expect(b.page.objects, hasLength(objectsB));
      expect(next, findsNothing);
      await shot('swap-mid');
      await tester.pump(const Duration(milliseconds: 110));
      await settle();
      expect(tester.getRect(grip), dividerRect);
      expect(tester.getRect(pane('a')), rectB);
      expect(tester.getRect(pane('b')), rectA);
      expect(tester.getCenter(titleB).dx, lessThan(tester.getCenter(swap).dx));
      expect(tester.getCenter(swap).dx, lessThan(tester.getCenter(titleA).dx));
      expect(tester.state(pane('a')), same(paneStateA));
      expect(tester.state(pane('b')), same(paneStateB));
      expect(tester.widget<NoteCanvas>(pane('a')).editor, same(a));
      expect(tester.widget<NoteCanvas>(pane('b')).editor, same(b));
      expect(tester.widget<NoteCanvas>(pane('a')).viewport, same(viewA));
      expect(tester.widget<NoteCanvas>(pane('b')).viewport, same(viewB));
      expect([a.pageIndex, b.pageIndex], [0, 1]);
      expect([viewA.scale, viewB.scale], scales);
      expect(
        (viewA.screenToDocument(tester.getSize(pane('a')).center(Offset.zero)) -
                swapCenterA)
            .distance,
        lessThan(1e-6),
      );
      expect(
        (viewB.screenToDocument(tester.getSize(pane('b')).center(Offset.zero)) -
                swapCenterB)
            .distance,
        lessThan(1e-6),
      );
      expect(tester.state(find.byType(FloatingToolbar)), same(toolbar));
      expect(next, findsNothing, reason: 'swap preserves the active notebook');
      await shot('swapped');
      await tap(find.byTooltip('撤销'));
      expect(a.page.objects, isEmpty);
      expect(b.page.objects, hasLength(objectsB));
      await tap(find.byTooltip('重做'));
      expect(a.page.objects, hasLength(objectsA));
      // The first stroke in the other slot must switch tools to that notebook
      // and land on its existing second page, not the previously active page.
      await tap(find.byTooltip('关闭笔记与页面'));
      await draw('b');
      expect(next, findsOneWidget);
      expect(b.pageIndex, 1);
      expect(b.page.objects, hasLength(objectsB + 1));
      expect(a.page.objects, hasLength(objectsA));
      await shot('swap-write');
      await tap(find.byTooltip('撤销'));
      expect(b.page.objects, hasLength(objectsB));
      await tap(find.byTooltip('笔记与页面'));
      await tap(titleA);
      await tap(swap);
      expect(tester.getRect(pane('a')), rectA);
      expect(tester.getRect(pane('b')), rectB);
      expect(tester.getRect(grip), dividerRect);
      expect(
        tester.getCenter(titleA).dx,
        lessThan(tester.getCenter(titleB).dx),
      );
      expect(next, findsNothing);
      await shot('swap-back');
      if (spec.theme == 'light') {
        store.rejectSave = true;
        await tap(find.byKey(const ValueKey('close-pane-a')));
        expect(store.rejected, greaterThan(0));
        expect(find.byType(NoteCanvas), findsNWidgets(2));
        expect(a.page.objects, hasLength(1));
        store.rejectSave = false;
        await tester.pump(const Duration(seconds: 5));
        await settle();
        await tap(find.byTooltip('笔记与页面'));
        await tap(find.text('重试保存'));
        await tap(find.byTooltip('笔记与页面'));
        await tester.tap(find.byKey(const ValueKey('close-pane-a')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.getSize(pane('b')).width,
          greaterThan(spec.size.width * .37),
        );
        expect(tester.getSize(pane('b')).width, lessThan(spec.size.width));
        await shot('exit');
        await settle();
        expect(find.byType(NoteCanvas), findsOneWidget);
        expect(find.text('分屏打开').hitTestable(), findsOneWidget);
        expect(b.pageIndex, 1);
        expect(b.page.objects, hasLength(1));
        expect(
          (await repo.loadNotebook('a')).pages.first.objects,
          hasLength(1),
        );
      } else {
        await tester.tap(find.byKey(const ValueKey('close-pane-b')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.getSize(pane('a')).height,
          greaterThan(spec.size.height * .63 - 1),
        );
        expect(tester.getSize(pane('a')).height, lessThan(spec.size.height));
        await shot('exit');
        await settle();
        expect(find.byType(NoteCanvas), findsOneWidget);
        await tap(find.byTooltip('笔记与页面'));
      }
      await tap(find.byTooltip('返回笔记库'));
      expect(find.byType(NoteCanvas), findsNothing);
      expect((await repo.loadNotebook('a')).pages.first.objects, hasLength(1));
      expect((await repo.loadNotebook('b')).pages[1].objects, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}

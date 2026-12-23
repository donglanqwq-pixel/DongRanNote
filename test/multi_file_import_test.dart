import 'support/editor_navigation.dart';
import 'support/font_fixtures.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_busy_overlay.dart';
import 'package:lightweight_notes/ui/settings_base.dart' as settings;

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

class _GatedImportStore extends MemoryKeyValueStore {
  final started = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (armed && writes.keys.any((key) => key.startsWith('notebook/'))) {
      armed = false;
      started.complete();
      await release.future;
    }
    await super.commit(writes, deletes: deletes);
  }
}

PlatformFile _file(String name, Uint8List? bytes) =>
    PlatformFile(name: name, size: bytes?.length ?? 0, bytes: bytes);

Uint8List _archive({bool backup = false, bool ink = false}) =>
    const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'source',
            title: '导入笔记',
            pages: [
              NotePage(
                id: 'source-page',
                objects: [
                  if (ink)
                    NoteObject(
                      id: 'example-ink',
                      type: ObjectType.ink,
                      color: 0xff326ea5,
                      strokeWidth: 4,
                      points: const [
                        InkPoint(170, 265),
                        InkPoint(210, 240),
                        InkPoint(260, 260),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
      ),
      backup: backup,
    );

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(ready(), isTrue);
}

Future<void> _crop(WidgetTester tester, {bool cancel = false}) async {
  final dialog = find.byType(CropDialog);
  final action = find
      .descendant(of: dialog, matching: find.text(cancel ? '取消' : '应用裁剪'))
      .hitTestable();
  await _wait(
    tester,
    () =>
        action.evaluate().length == 1 &&
        (cancel ||
            tester
                    .widget<FilledButton>(
                      find.ancestor(
                        of: action,
                        matching: find.byType(FilledButton),
                      ),
                    )
                    .onPressed !=
                null),
  );
  final current = tester.element(find.ancestor(of: action, matching: dialog));
  await tester.tap(action);
  // A crop can be a connected panel or a modal dialog. The awaited step
  // finishes when its own surface leaves, not when the editor route closes.
  await _wait(tester, () => !current.mounted);
  await tester.pump();
}

Future<void> _startReplacement(WidgetTester tester) async {
  final replace = find.byTooltip('替换图片').hitTestable();
  await _wait(tester, () => replace.evaluate().length == 1);
  await tester.tap(replace);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = Uint8List.fromList(
    img.encodePng(img.Image(width: 24, height: 16)),
  );
  setUp(() {
    final cache = Directory('artifacts/reports/verification/multi-import/pdf-cache');
    cache.createSync(recursive: true);
    Pdfrx.cacheDirectoryPath = cache.absolute.path;
    final engine = File('build/native_assets/windows/pdfium.dll');
    if (engine.existsSync()) Pdfrx.pdfiumModulePath = engine.absolute.path;
  });

  Future<LibraryRepository> mount(WidgetTester tester, String screen) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    Widget home;
    if (screen == 'editor') {
      final note = await repo.createNotebook('编辑');
      home = EditorScreen(repository: repo, notebook: note);
    } else if (screen == 'settings') {
      home = settings.SettingsScreen(repository: repo);
    } else {
      home = LibraryScreen(repository: repo);
    }
    await tester.pumpWidget(MaterialApp(home: home));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
    return repo;
  }

  for (final (compact, incoming) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    testWidgets('committed import hands off one overlay and releases file busy '
        '(compact: $compact, incoming: $incoming)', (tester) async {
      tester.view.physicalSize = compact
          ? const Size(390, 844)
          : const Size(1180, 830);
      tester.view.devicePixelRatio = 1;
      if (compact) {
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      }
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final bytes = _archive(ink: true);
      const incomingChannel = MethodChannel('lightweight_notes/files');
      final pending = <Map<String, Object>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      if (incoming) {
        messenger.setMockMethodCallHandler(incomingChannel, (call) async {
          if (call.method != 'getPendingFiles') return null;
          final batch = List.of(pending);
          pending.clear();
          return batch;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(incomingChannel, null),
        );
      } else {
        FilePicker.platform = _Picker([_file('note.dlnote', bytes)]);
      }
      final raw = _GatedImportStore();
      final repo = await LibraryRepository.open(store: raw);
      await repo.saveSettings({'theme': compact ? 'dark' : 'light'});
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
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String phase) async => tester.runAsync<void>(() async {
        final frame =
            await (capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!;
        final file = File(
          'artifacts/reports/verification/import-entrance/'
          '${incoming
              ? 'incoming'
              : compact
              ? 'narrow-dark'
              : 'wide-light'}-$phase.jpg',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(
          img.encodeJpg(
            img.decodePng(bytes.buffer.asUint8List())!,
            quality: 86,
          ),
        );
        frame.dispose();
      });
      raw.armed = true;
      try {
        final library = tester.state(find.byType(LibraryScreen)) as dynamic;
        final Future<void> request;
        if (incoming) {
          pending.add({'name': 'note.dlnote', 'data': bytes});
          request = messenger.handlePlatformMessage(
            incomingChannel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('incomingFiles'),
            ),
            (_) {},
          );
        } else {
          request = library.import('native') as Future<void>;
        }
        await _wait(tester, () => raw.started.isCompleted);
        await tester.pump(const Duration(milliseconds: 150));
        final overlay = find.byType(NoteBusyOverlay, skipOffstage: false);
        expect(tester.widget<NoteBusyOverlay>(overlay).visible, isTrue);
        expect(appCloseGuards.hasPendingChanges, isTrue);
        expect(find.byType(EditorScreen), findsNothing);
        await shot('pending');

        raw.release.complete();
        await tester.pump();
        await _wait(
          tester,
          () => find.byType(EditorScreen).evaluate().isNotEmpty,
        );
        await request;
        expect(library.busy, isFalse);
        expect(tester.widget<NoteBusyOverlay>(overlay).visible, isFalse);
        final title = find.descendant(
          of: find.byType(LibraryScreen, skipOffstage: false),
          matching: find.text('导入笔记', skipOffstage: false),
        );
        expect(title, findsNothing);
        // The outgoing overlay keeps drawing while the editor enters.
        expect(
          find.byType(CircularProgressIndicator, skipOffstage: false),
          findsOneWidget,
        );
        expect(repo.recent, isEmpty);
        await tester.pump(const Duration(milliseconds: 48));
        await shot('handoff');
        expect(repo.recent, isEmpty);
        await tester.pumpAndSettle();
        final imported = tester
            .widget<EditorScreen>(find.byType(EditorScreen))
            .notebook;
        expect(repo.recent, contains(imported.id));
        expect(appCloseGuards.hasPendingChanges, isFalse);
        await appCloseGuards.prepareToClose();
        await shot('editor');
        await tapReturnToLibrary(tester);
        await tester.pumpAndSettle();
        expect(find.byType(EditorScreen), findsNothing);
        expect(title, findsOneWidget);
        expect(repo.notebook(imported.id)!.title, '导入笔记');
      } finally {
        if (!raw.release.isCompleted) raw.release.complete();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      }
    });
  }

  testWidgets(
    'library native multi-selection consumes all archives without opening editors',
    (tester) async {
      final bytes = _archive();
      final picker = _Picker([
        _file('one.dlnote', bytes),
        _file('two.dlnote', bytes),
      ]);
      FilePicker.platform = picker;
      final repo = await mount(tester, 'library');
      final dynamic state = tester.state(find.byType(LibraryScreen));
      var done = false;
      state.import('native').then((_) => done = true);
      await _wait(tester, () => done);
      expect(repo.notebooks.length, 2);
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.text('已导入 2 本笔记。'), findsOneWidget);
      expect(picker.calls, 1);
    },
  );

  testWidgets(
    'library images skip one cancelled crop and create one nonempty notebook',
    (tester) async {
      FilePicker.platform = _Picker([
        _file('first.png', png),
        _file('second.png', png),
      ]);
      final repo = await mount(tester, 'library');
      final dynamic state = tester.state(find.byType(LibraryScreen));
      state.import('image');
      await _crop(tester, cancel: true);
      await _crop(tester);
      await _wait(tester, () => repo.notebooks.isNotEmpty);
      expect(repo.notebooks.single.title, 'first');
      expect(
        repo.notebooks.single.pages
            .where((p) => p.background.kind == BackgroundKind.image)
            .length,
        1,
      );
      await _wait(
        tester,
        () => find.byType(EditorScreen).evaluate().isNotEmpty,
      );
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'library PDF multi-selection combines both files as pages of one notebook',
    (tester) async {
      final document = pdf.Document()
        ..addPage(pdf.Page(build: (_) => pdf.SizedBox()));
      final bytes = await document.save();
      FilePicker.platform = _Picker([
        _file('first.pdf', bytes),
        _file('second.pdf', bytes),
      ]);
      final repo = await mount(tester, 'library');
      final dynamic state = tester.state(find.byType(LibraryScreen));
      state.import('pdf');
      await _wait(tester, () => repo.notebooks.isNotEmpty);
      expect(
        repo.notebooks.single.pages
            .where((p) => p.background.kind == BackgroundKind.pdf)
            .length,
        2,
      );
      await _wait(
        tester,
        () => find.byType(EditorScreen).evaluate().isNotEmpty,
      );
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
    },
  );

  for (final replace in [false, true]) {
    testWidgets(
      'editor image batch replace=$replace preserves all images and uses one undo',
      (tester) async {
        FilePicker.platform = _Picker([
          if (replace) _file('cancelled.png', png),
          _file('one.png', png),
          _file('two.png', png),
        ]);
        final repo = await mount(tester, 'editor');
        final dynamic state = tester.state(find.byType(EditorScreen));
        final EditorController editor = state.editor;
        NoteObject? target;
        if (replace) {
          NoteObject? imported;
          state.media
              .importImage(png, 'old.png')
              .then((value) => imported = value as NoteObject);
          await _wait(tester, () => imported != null);
          target = imported!.copyWith(
            position: const Offset(15, 25),
            width: 110,
            height: 80,
            rotation: .3,
            imageBorder: true,
            strokeWidth: 3,
          );
          editor.addObject(target, select: true);
        }
        final count = editor.undoCount;
        var done = false;
        if (replace) {
          await _startReplacement(tester);
          await _crop(tester, cancel: true);
          expect(editor.page.objects, [target]);
        } else {
          state.pickImages().then((_) => done = true);
        }
        await _crop(tester);
        expect(editor.page.objects.length, replace ? 1 : 0);
        await _crop(tester);
        await _wait(tester, () => replace ? editor.undoCount > count : done);
        expect(editor.page.objects.length, 2);
        expect(
          objectBounds(editor.page.objects.first)
              .overlaps(objectBounds(editor.page.objects.last)),
          isFalse,
        );
        expect(editor.undoCount, count + 1);
        if (target != null) {
          final updated = editor.page.objects.first;
          expect(updated.id, target.id);
          expect(updated.position, target.position);
          expect(updated.rotation, target.rotation);
          expect(updated.imageBorderWidth, target.imageBorderWidth);
        }
        for (final o in editor.page.objects) {
          expect(await repo.readAsset(o.assetId!), png);
        }
        editor.undo();
        expect(editor.page.objects.length, replace ? 1 : 0);
      },
    );
  }

  for (final changeTarget in [false, true]) {
    testWidgets(
      'cross-page image replacement changeTarget=$changeTarget stays on source page',
      (tester) async {
        FilePicker.platform = _Picker([
          _file('one.png', png),
          _file('two.png', png),
        ]);
        await mount(tester, 'editor');
        final dynamic state = tester.state(find.byType(EditorScreen));
        final EditorController editor = state.editor;
        NoteObject? imported;
        state.media
            .importImage(png, 'old.png')
            .then((value) => imported = value as NoteObject);
        await _wait(tester, () => imported != null);
        final target = imported!.copyWith(
          position: const Offset(40, 50),
          width: 120,
          height: 80,
          imageBorder: true,
        );
        final focusId = editor.page.id;
        final targetPageId = editor.notebook.pages[1].id;
        editor.addObjectsToPage(targetPageId, [target]);
        editor.selectLassoAcrossPages(const [
          Offset(-100, -100),
          Offset(2000, -100),
          Offset(2000, 3000),
          Offset(-100, 3000),
        ]);
        final view = editor.selectedObjects.single;
        expect(view.id, isNot(target.id));
        final count = editor.undoCount;
        await _startReplacement(tester);
        if (changeTarget) {
          await _wait(
            tester,
            () => find.byType(CropDialog).evaluate().isNotEmpty,
          );
          editor.updateObject(view.copyWith(color: 0xff123456));
          await _crop(tester);
          await _wait(
            tester,
            () => find.textContaining('页面或替换目标已改变').evaluate().isNotEmpty,
          );
          expect(find.textContaining('页面或替换目标已改变'), findsOneWidget);
          expect(editor.notebook.pages[1].objects.length, 1);
          expect(editor.notebook.pages[1].objects.single.color, 0xff123456);
        } else {
          await _crop(tester);
          await _crop(tester);
          await _wait(tester, () => editor.undoCount > count);
          final updated = editor.notebook.pages[1].objects;
          expect(updated.length, 2);
          expect(updated.first.id, target.id);
          expect(updated.first.position, target.position);
          expect(updated.first.imageBorder, isTrue);
          expect(
            objectBounds(updated.first).overlaps(objectBounds(updated.last)),
            isFalse,
          );
          expect(updated.every((o) => !o.id.startsWith('selection:')), isTrue);
          expect(editor.undoCount, count + 1);
          editor.undo();
          expect(editor.notebook.pages[1].objects, [target]);
        }
        expect(editor.page.id, focusId);
        expect(editor.page.objects, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'editor cancels all crops without an edit and cancels on changed target page',
    (tester) async {
      FilePicker.platform = _Picker([
        _file('one.png', png),
        _file('two.png', png),
      ]);
      await mount(tester, 'editor');
      final dynamic state = tester.state(find.byType(EditorScreen));
      final EditorController editor = state.editor;
      var done = false;
      state.pickImages().then((_) => done = true);
      await _crop(tester, cancel: true);
      await _crop(tester, cancel: true);
      await _wait(tester, () => done);
      expect(editor.undoCount, 0);
      done = false;
      state.pickImages().then((_) => done = true);
      await _wait(tester, () => find.byType(CropDialog).evaluate().isNotEmpty);
      editor.setPage(1);
      await _crop(tester, cancel: true);
      await _wait(tester, () => done);
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), isTrue);
      expect(find.textContaining('页面或替换目标已改变'), findsOneWidget);
    },
  );

  testWidgets('editor append consumes both images in one undo', (tester) async {
    FilePicker.platform = _Picker([
      _file('one.png', png),
      _file('two.png', png),
    ]);
    await mount(tester, 'editor');
    final dynamic state = tester.state(find.byType(EditorScreen));
    final EditorController editor = state.editor;
    var done = false;
    state.append('image').then((_) => done = true);
    await _crop(tester);
    await _crop(tester);
    await _wait(tester, () => done);
    expect(
      editor.notebook.pages
          .where((p) => p.background.kind == BackgroundKind.image)
          .length,
      2,
    );
    expect(editor.undoCount, 1);
    editor.undo();
    expect(
      editor.notebook.pages.where(
        (p) => p.background.kind == BackgroundKind.image,
      ),
      isEmpty,
    );
  });

  for (final entry in ['library', 'pickImages', 'append', 'settings']) {
    testWidgets(
      '$entry rejects missing bytes instead of silently omitting a file; picker cancellation is a no-op',
      (tester) async {
        final repo = await mount(
          tester,
          ['pickImages', 'append'].contains(entry) ? 'editor' : entry,
        );
        final dynamic state = tester.state(
          find.byType(
            entry == 'library'
                ? LibraryScreen
                : entry == 'settings'
                ? settings.SettingsScreen
                : EditorScreen,
          ),
        );
        Future<void> run() async {
          if (entry == 'library') {
            await state.import('native');
          } else if (entry == 'settings') {
            await state.restore();
          } else if (entry == 'append') {
            await state.append('image');
          } else {
            await state.pickImages();
          }
        }

        final count = repo.notebooks.length;
        FilePicker.platform = _Picker(null);
        var done = false;
        run().then((_) => done = true);
        await _wait(tester, () => done);
        FilePicker.platform = _Picker([
          _file('first.dlnote', _archive(backup: entry == 'settings')),
          _file('missing', null),
        ]);
        done = false;
        run().then((_) => done = true);
        await _wait(tester, () => done);
        expect(repo.notebooks.length, count);
        expect(find.textContaining('无法读取所选文件'), findsOneWidget);
        expect(find.byType(CropDialog), findsNothing);
      },
    );
  }

  for (final cancel in [false, true]) {
    testWidgets(
      'settings validates and confirms entire backup batch cancel=$cancel',
      (tester) async {
        final bytes = _archive(backup: true);
        FilePicker.platform = _Picker([
          _file('one.dlbackup', bytes),
          _file('two.dlbackup', bytes),
        ]);
        final repo = await mount(tester, 'settings');
        final dynamic state = tester.state(
          find.byType(settings.SettingsScreen),
        );
        var done = false;
        state.restore().then((_) => done = true);
        await _wait(tester, () => find.text('备份校验通过').evaluate().isNotEmpty);
        expect(find.text('2 本笔记，2 页，0 个文件夹，0 个资源。'), findsOneWidget);
        expect(repo.notebooks, isEmpty);
        await tester.tap(find.text(cancel ? '取消' : '开始恢复'));
        await _wait(tester, () => done);
        expect(repo.notebooks.length, cancel ? 0 : 2);
      },
    );
  }

  testWidgets(
    'settings replaces with both backups in one commit and protects original library',
    (tester) async {
      final bytes = _archive(backup: true);
      FilePicker.platform = _Picker([
        _file('one.dlbackup', bytes),
        _file('two.dlbackup', bytes),
      ]);
      final repo = await mount(tester, 'settings');
      final old = await repo.createNotebook('原库');
      final store = repo.store as MemoryKeyValueStore;
      final before = store.commitCount;
      final dynamic state = tester.state(find.byType(settings.SettingsScreen));
      var done = false;
      state.restore().then((_) => done = true);
      await _wait(tester, () => find.text('备份校验通过').evaluate().isNotEmpty);
      await tester.tap(find.text('替换当前笔记库'));
      await tester.pump();
      await tester.tap(find.text('开始恢复'));
      await _wait(tester, () => done);
      expect(store.commitCount, before + 1);
      expect(repo.notebooks.length, 2);
      expect(repo.notebook(old.id), isNull);
      expect(repo.restoreEpoch, 1);
      final recovery = const SafeArchiveCodec().decode(
        (await store.read('recovery/backup'))!,
        expectBackup: true,
      );
      expect(recovery.snapshot.notebooks.single.id, old.id);
    },
  );

  testWidgets(
    'settings invalid second backup fails before confirmation or writes',
    (tester) async {
      FilePicker.platform = _Picker([
        _file('one.dlbackup', _archive(backup: true)),
        _file('bad.dlbackup', Uint8List.fromList([0])),
      ]);
      final repo = await mount(tester, 'settings');
      final store = repo.store as MemoryKeyValueStore;
      final before = store.commitCount;
      final dynamic state = tester.state(find.byType(settings.SettingsScreen));
      var done = false;
      state.restore().then((_) => done = true);
      await _wait(tester, () => done);
      expect(repo.notebooks, isEmpty);
      expect(store.commitCount, before);
      expect(find.text('备份校验通过'), findsNothing);
      expect(find.textContaining('恢复未执行'), findsOneWidget);
    },
  );
}

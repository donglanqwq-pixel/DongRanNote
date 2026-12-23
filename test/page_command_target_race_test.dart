import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/native_dialogs.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';

final _png = Uint8List.fromList(
  img.encodePng(img.Image(width: 80, height: 60)),
);

class _DelayedAssetStore extends MemoryKeyValueStore {
  String? delayedKey;
  Completer<void>? gate, started;
  @override
  Future<Uint8List?> read(String key) async {
    if (key == delayedKey && gate != null) {
      final wait = gate!;
      gate = null;
      started!.complete();
      await wait.future;
    }
    return super.read(key);
  }
}

class _Picker extends FilePicker {
  final gate = Completer<FilePickerResult?>();
  final started = Completer<void>();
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
    started.complete();
    return gate.future;
  }
}

Future<void> _wait(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 180 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
  }
  expect(done(), isTrue);
}

Future<dynamic> _mount(
  WidgetTester tester,
  LibraryRepository repo, {
  PageBackground a = const PageBackground(),
}) async {
  final created = await repo.createNotebook('目标页');
  final note = created.copyWith(
    pages: [
      NotePage(id: 'A', label: '甲', background: a),
      NotePage(id: 'B', label: '乙'),
    ],
  );
  await repo.saveNotebook(note);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: EditorScreen(repository: repo, notebook: note),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state(find.byType(EditorScreen));
}

Future<void> _finishOldCropIfPresent(
  WidgetTester tester,
  bool Function() done,
) async {
  await _wait(
    tester,
    () => done() || find.byType(CropDialog).evaluate().isNotEmpty,
  );
  if (find.byType(CropDialog).evaluate().isNotEmpty) {
    final apply = find.widgetWithText(FilledButton, '应用裁剪');
    await _wait(
      tester,
      () => tester.widget<FilledButton>(apply).onPressed != null,
    );
    await tester.pumpAndSettle();
    await tester.tap(apply);
    await tester.pumpAndSettle();
  }
  await _wait(tester, done);
}

void main() {
  testWidgets(
    'delayed background asset read never writes A background into B',
    (tester) async {
      final store = _DelayedAssetStore();
      final repo = await LibraryRepository.open(store: store);
      final asset = await repo.putAsset(
        _png,
        filename: 'A.png',
        mimeType: 'image/png',
      );
      final dynamic state = await _mount(
        tester,
        repo,
        a: PageBackground(kind: BackgroundKind.image, assetId: asset.id),
      );
      final EditorController editor = state.editor;
      final gate = Completer<void>();
      store.delayedKey = 'asset/${asset.id}';
      store.gate = gate;
      store.started = Completer<void>();
      var done = false;
      state.cropBackground().then((_) => done = true);
      await _wait(tester, () => store.started!.isCompleted);
      editor.setPage(1);
      gate.complete();
      await _finishOldCropIfPresent(tester, () => done);
      expect(
        editor.notebook.pages.firstWhere((p) => p.id == 'B').background.assetId,
        isNull,
      );
      expect(
        editor.notebook.pages.firstWhere((p) => p.id == 'B').background.kind,
        BackgroundKind.blank,
      );
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
  for (final changePage in [true, false]) {
    testWidgets(
      'crop commit cancels after target background changes page=$changePage',
      (tester) async {
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final asset = await repo.putAsset(
          _png,
          filename: 'A.png',
          mimeType: 'image/png',
        );
        final dynamic state = await _mount(
          tester,
          repo,
          a: PageBackground(kind: BackgroundKind.image, assetId: asset.id),
        );
        final EditorController editor = state.editor;
        var done = false;
        state.cropBackground().then((_) => done = true);
        await _wait(
          tester,
          () => find.byType(CropDialog).evaluate().isNotEmpty,
        );
        if (changePage) {
          editor.setPage(1);
        } else {
          editor.updateBackground(
            const PageBackground(kind: BackgroundKind.dots),
          );
        }
        final expected = editor.page.background;
        await _finishOldCropIfPresent(tester, () => done);
        expect(identical(editor.page.background, expected), isTrue);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
  testWidgets('page label confirmation cannot mutate later current page', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final dynamic state = await _mount(tester, repo);
    final EditorController editor = state.editor;
    final reply = Completer<Object?>();
    var asked = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeDialogs.channel, (call) {
      asked = true;
      return reply.future;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(NativeDialogs.channel, null),
    );
    var done = false;
    state.pageAction('label').then((_) => done = true);
    await _wait(tester, () => asked);
    editor.setPage(1);
    reply.complete('迟到名称');
    await _wait(tester, () => done);
    expect(editor.notebook.pages.any((p) => p.id == 'A'), isTrue);
    expect(editor.notebook.pages.any((p) => p.id == 'B'), isTrue);
    expect(editor.notebook.pages.firstWhere((p) => p.id == 'B').label, '乙');
    expect(editor.notebook.pages.firstWhere((p) => p.id == 'A').label, '甲');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  testWidgets('append picker after switching page cannot insert at B', (
    tester,
  ) async {
    final picker = _Picker();
    FilePicker.platform = picker;
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final dynamic state = await _mount(tester, repo);
    final EditorController editor = state.editor;
    final before = editor.notebook.pages.map((p) => p.id).toList();
    var done = false;
    state.append('image').then((_) => done = true);
    await _wait(tester, () => picker.started.isCompleted);
    editor.setPage(1);
    picker.gate.complete(
      FilePickerResult([
        PlatformFile(name: 'late.png', size: _png.length, bytes: _png),
      ]),
    );
    await _finishOldCropIfPresent(tester, () => done);
    expect(editor.notebook.pages.map((p) => p.id).toList(), before);
    expect(editor.page.id, 'B');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
  testWidgets('append crop after switching page cannot insert at B', (
    tester,
  ) async {
    final picker = _Picker();
    FilePicker.platform = picker;
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final dynamic state = await _mount(tester, repo);
    final EditorController editor = state.editor;
    final before = editor.notebook.pages.map((p) => p.id).toList();
    var done = false;
    state.append('image').then((_) => done = true);
    await _wait(tester, () => picker.started.isCompleted);
    picker.gate.complete(
      FilePickerResult([
        PlatformFile(name: 'late.png', size: _png.length, bytes: _png),
      ]),
    );
    await _wait(tester, () => find.byType(CropDialog).evaluate().isNotEmpty);
    editor.setPage(1);
    await _finishOldCropIfPresent(tester, () => done);
    expect(editor.notebook.pages.map((p) => p.id).toList(), before);
    expect(editor.page.id, 'B');
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}

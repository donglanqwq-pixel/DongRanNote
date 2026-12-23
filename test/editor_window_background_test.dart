import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_background.dart';
import 'package:lightweight_notes/ui/settings_base.dart';

import 'support/font_fixtures.dart';

Uint8List picture(int red) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: 60, height: 40)..clear(img.ColorRgb8(red, 80, 140)),
  ),
);

class _Picker extends FilePicker {
  _Picker(this.bytes);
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
    PlatformFile(name: 'window.png', size: bytes.length, bytes: bytes),
  ]);
}

void main() {
  FilePicker.platform = _Picker(picture(1));
  testWidgets(
    'window setting chooses image without modifying library wallpaper',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final previous = FilePicker.platform;
      FilePicker.platform = _Picker(picture(180));
      addTearDown(() => FilePicker.platform = previous);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: EditorWindowBackgroundSetting(repository: repo)),
        ),
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择图片'));
      for (
        var i = 0;
        i < 100 && repo.settings[editorWindowBackgroundSettingKey] == null;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      final id = repo.settings[editorWindowBackgroundSettingKey] as String;
      expect(await repo.readAsset(id), picture(180));
      expect(repo.settings.containsKey(libraryBackgroundSettingKey), isFalse);
      expect(find.text('自定义'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
  test('window wallpaper is independent, atomic, retained, backed up and absent from note export', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final note = await repo.createNotebook('纸面不变');
    await repo.setLibraryBackground(picture(30));
    final libraryId = repo.settings[libraryBackgroundSettingKey];
    final before = store.commitCount;
    await repo.setEditorWindowBackground(picture(180));
    expect(store.commitCount, before + 1);
    final id = repo.settings[editorWindowBackgroundSettingKey] as String;
    expect(repo.settings[libraryBackgroundSettingKey], libraryId);
    expect(await repo.collectUnusedAssets(), 0);
    store.failNextCommit = true;
    await expectLater(
      repo.setEditorWindowBackground(picture(90)),
      throwsStateError,
    );
    expect(repo.settings[editorWindowBackgroundSettingKey], id);
    final backup = await repo.exportBackup();
    await repo.setEditorWindowBackground(null);
    await repo.restoreBackup(backup, replace: true);
    expect(repo.settings[editorWindowBackgroundSettingKey], id);
    expect(await repo.readAsset(id), picture(180));
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.settings[editorWindowBackgroundSettingKey], id);
    final export = const SafeArchiveCodec().decode(
      await repo.exportNative(note.id),
    );
    expect(export.snapshot.settings, isEmpty);
    expect(export.snapshot.assets, isEmpty);
    await reopened.close();
    await repo.close();
  });

  test('window wallpaper validates references and rejects stale selection after restore', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await expectLater(
      repo.saveSettings({editorWindowBackgroundSettingKey: 'missing'}),
      throwsFormatException,
    );
    await expectLater(
      repo.saveSettings({editorWindowBackgroundSettingKey: '../bad'}),
      throwsFormatException,
    );
    final epoch = repo.restoreEpoch;
    final backup = await repo.exportBackup();
    await repo.restoreBackup(backup, replace: true);
    await expectLater(
      repo.setEditorWindowBackground(picture(80), expectedRestoreEpoch: epoch),
      throwsStateError,
    );
    expect(repo.settings[editorWindowBackgroundSettingKey], isNull);
    await repo.close();
  });

  testWidgets(
    'window background defaults off and uses only its own setting without intercepting input',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.setLibraryBackground(picture(30));
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: EditorWindowBackground(
            repository: repo,
            child: GestureDetector(
              onTap: () => taps++,
              behavior: HitTestBehavior.opaque,
              child: const Center(child: Text('Editor')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      await repo.setEditorWindowBackground(picture(180));
      for (var i = 0; i < 100 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      await tester.tap(find.text('Editor'));
      expect(taps, 1);
      await repo.setEditorWindowBackground(null);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  for (final width in [390.0, 1100.0]) {
    for (final dark in [false, true]) {
      testWidgets('settings window wallpaper render $width dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 1000);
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
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.setEditorWindowBackground(picture(180));
        final capture = GlobalKey();
        final theme = buildNoteTheme(dark ? Brightness.dark : Brightness.light);
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'NotoSansSC'),
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 1000),
                  padding: const EdgeInsets.only(top: 24, bottom: 20),
                  textScaler: TextScaler.linear(width < 600 ? 1.6 : 1),
                ),
                child: child!,
              ),
              home: SettingsScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('笔记窗口背景'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(
          tester.element(find.text('笔记窗口背景')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        expect(find.text('笔记窗口背景').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!
              .buffer
              .asUint8List();
          final file = File(
            'artifacts/reports/verification/editor-window-background/settings-$width-$dark.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(
            img.encodeJpg(img.decodePng(png)!, quality: 88),
          );
          image.dispose();
        });
        await tester.tap(find.text('自定义').last);
        await tester.pumpAndSettle();
        expect(find.text('移除背景'), findsOneWidget);
        await tester.tap(find.text('移除背景'));
        await tester.pumpAndSettle();
        expect(repo.settings[editorWindowBackgroundSettingKey], isNull);
        expect(repo.settings.containsKey(libraryBackgroundSettingKey), isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }
}

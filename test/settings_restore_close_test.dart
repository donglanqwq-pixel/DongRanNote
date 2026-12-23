import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/settings_base.dart' as base;
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

class _BackupPicker extends FilePicker {
  _BackupPicker(this.bytes);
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
    PlatformFile(name: 'restore.dlbackup', size: bytes.length, bytes: bytes),
  ]);
}

void main() {
  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('restore glass ${brightness.name} $width large text', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final source = await LibraryRepository.open(
          store: MemoryKeyValueStore(),
        );
        final incoming = await source.createNotebook('传入笔记');
        final archive = const SafeArchiveCodec().encode(
          LibrarySnapshot(
            notebooks: [incoming],
            folders: [],
            settings: {},
            assets: {},
            assetBytes: {},
          ),
          backup: true,
        );
        await source.close();
        FilePicker.platform = _BackupPicker(archive);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final old = await repo.createNotebook('原有笔记');
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildNoteTheme(brightness),
              builder: (_, child) => MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 900),
                  padding: const EdgeInsets.only(top: 24, bottom: 20),
                  textScaler: const TextScaler.linear(1.6),
                ),
                child: child!,
              ),
              home: base.SettingsScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('从备份恢复'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('从备份恢复'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('从备份恢复'));
        for (
          var i = 0;
          i < 150 && find.byType(NoteDialog).evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pumpAndSettle();
        final glass = find.descendant(
          of: find.byType(NoteDialog),
          matching: find.byType(NoteGlassSurface),
        );
        expect(glass, findsOneWidget);
        final rect = tester.getRect(glass);
        expect(rect.left, greaterThanOrEqualTo(16));
        expect(rect.right, lessThanOrEqualTo(width - 16));
        expect(rect.top, greaterThanOrEqualTo(24));
        expect(rect.bottom, lessThanOrEqualTo(880));
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/list-panels/restore-${brightness.name}-$width.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        final radioTheme = Theme.of(
          tester.element(find.byType(Radio<bool>).first),
        ).radioTheme;
        expect(
          radioTheme.fillColor!.resolve({WidgetState.selected}),
          NoteGlassSurface.accentOf(
            tester.element(find.byType(Radio<bool>).first),
          ),
        );
        await tester.tap(find.text('替换当前笔记库'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>))
              .groupValue,
          true,
        );
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/list-panels/restore-replace-${brightness.name}-$width.png',
          );
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        expect(repo.notebooks.single.id, old.id);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      });
    }
  }

  testWidgets(
    'replacement and recovery finish busy state before exiting the old editor',
    (tester) async {
      final source = await LibraryRepository.open(store: MemoryKeyValueStore());
      final restoredNotebook = await source.createNotebook('恢复笔记');
      final backup = const SafeArchiveCodec().encode(
        LibrarySnapshot(
          notebooks: [restoredNotebook],
          folders: [],
          settings: {},
          assets: {},
          assetBytes: {},
        ),
        backup: true,
      );
      await source.close();
      FilePicker.platform = _BackupPicker(backup);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.createNotebook('旧笔记');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();

      Future<void> waitFor(bool Function() ready) async {
        for (var i = 0; i < 150 && !ready(); i++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        expect(ready(), isTrue);
      }

      Future<void> openSettings(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        final state = tester.state(find.byType(EditorScreen)) as dynamic;
        await state.openSettings();
        await tester.pumpAndSettle();
      }

      Future<void> scrollTo(String label) async {
        await tester.scrollUntilVisible(
          find.text(label),
          300,
          scrollable: find
              .descendant(
                of: find.byType(base.SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(find.text(label));
        await tester.pump();
      }

      await openSettings('旧笔记');
      await scrollTo('从备份恢复');
      await tester.tap(find.text('从备份恢复'));
      await waitFor(() => find.text('备份校验通过').evaluate().isNotEmpty);
      await tester.tap(find.text('替换当前笔记库'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('开始恢复'));
      await waitFor(() => find.byType(EditorScreen).evaluate().isEmpty);
      await tester.pumpAndSettle();
      expect(find.text('恢复笔记'), findsOneWidget);
      expect(find.text('旧笔记'), findsNothing);

      await openSettings('恢复笔记');
      await scrollTo('恢复替换前的笔记库');
      await tester.tap(find.text('恢复替换前的笔记库'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await waitFor(() => find.byType(EditorScreen).evaluate().isEmpty);
      await tester.pumpAndSettle();
      expect(find.text('旧笔记'), findsOneWidget);
      expect(find.text('恢复笔记'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );
}

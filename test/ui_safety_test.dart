import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/brush_presets_dialog.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';

void main() {
  Future<void> decodeFrame(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('corrupt image gives a recoverable error and cannot apply crop', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CropDialog(
          bytes: Uint8List.fromList([1, 2, 3]),
          initial: const Rect.fromLTWH(0, 0, 1, 1),
        ),
      ),
    );
    await decodeFrame(tester);
    expect(find.textContaining('无法读取图片'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '应用裁剪'),
    );
    expect(button.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'crop preview downsizes a large original and preserves normalized crop',
    (tester) async {
      final bytes = img.encodePng(img.Image(width: 4000, height: 100));
      await tester.pumpWidget(
        MaterialApp(
          home: CropDialog(
            bytes: bytes,
            initial: const Rect.fromLTWH(.2, .1, .6, .8),
          ),
        ),
      );
      await decodeFrame(tester);
      final preview = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(preview.width, 1600);
      expect(preview.height, 40);
      expect(img.decodePng(bytes)!.width, 4000);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('zero opacity and custom font imports remain editable', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BrushProperties(
            initial: const BrushPreset(opacity: 0),
            recentColors: const [],
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BrushProperties), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: SizedBox());
          },
        ),
      ),
    );
    final object = NoteObject(
      id: 'text',
      type: ObjectType.text,
      text: '中文',
      fontFamily: 'Custom Font',
      opacity: 0,
    );
    showPropertiesDialog(context, object);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    showTextDialog(context, object: object);
    await tester.pumpAndSettle();
    expect(find.text('Custom Font（可用时）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preset pins and renames stay synchronized', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: SizedBox());
          },
        ),
      ),
    );
    final result = showBrushPresetsDialog(context, {
      'brushPresets': [
        {...const BrushPreset().toJson(), 'name': '常用钢笔'},
      ],
    });
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('固定到工具栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重命名预设'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '课堂重点');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await result)!;
    expect((saved['brushPresets'] as List).single['name'], '课堂重点');
    expect((saved['pinnedBrushes'] as List).single['name'], '课堂重点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('restoring previous library closes the obsolete editor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1300, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.createNotebook('恢复前笔记');
    final bytes = const SafeArchiveCodec().encode(
      LibrarySnapshot(
        notebooks: [
          Notebook(
            id: 'replacement',
            title: '当前替换笔记',
            pages: [NotePage(id: 'replacement-page')],
          ),
        ],
        folders: [],
        settings: {},
        assets: {},
        assetBytes: {},
      ),
      backup: true,
    );
    // Archive codecs and page compression use real isolates. Start and await
    // the complete setup outside the widget fake clock rather than assuming
    // two seconds is sufficient on a loaded build machine.
    await tester.runAsync(() => repo.restoreBackup(bytes, replace: true));
    expect(repo.restoreEpoch, 1);
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('当前替换笔记'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-canvas')), findsOneWidget);
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('笔记与页面'));
    await tester.pumpAndSettle();
    final settings = find.descendant(
      of: find.byKey(const ValueKey('editor-utility-panel')),
      matching: find.byTooltip('设置'),
    );
    await tester.ensureVisible(settings);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    final settingsList = find.descendant(
      of: find.byKey(const ValueKey('editor-settings-panel')),
      matching: find.byType(ListView),
    );
    await tester.scrollUntilVisible(
      find.text('恢复替换前的笔记库'),
      500,
      scrollable: find
          .descendant(
            of: settingsList,
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('恢复替换前的笔记库'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复替换前的笔记库'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await tester.pump();
    for (
      var i = 0;
      i < 100 &&
          (repo.restoreEpoch == 1 ||
              find
                  .byKey(const ValueKey('note-canvas'), skipOffstage: false)
                  .evaluate()
                  .isNotEmpty);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(repo.restoreEpoch, 2);
    expect(repo.isSaving, false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-canvas')), findsNothing);
    expect(repo.notebooks.single.title, '恢复前笔记');
    expect(find.text('恢复前笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  });
}

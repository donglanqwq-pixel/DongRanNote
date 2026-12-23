import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/brush_presets_dialog.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/eraser_dialog.dart';
import 'package:lightweight_notes/ui/new_note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/tool_input_dialog.dart';
import 'package:material_ui/material_ui.dart';

class _DialogEntry {
  const _DialogEntry({
    required this.id,
    required this.title,
    required this.confirm,
    required this.open,
    required this.submit,
    required this.verifySubmit,
    required this.defaultResult,
  });

  final String id;
  final String title;
  final String confirm;
  final Future<Object?> Function(BuildContext context) open;
  final Future<void> Function(WidgetTester tester) submit;
  final void Function(Object? result) verifySubmit;
  final Object? defaultResult;
}

List<Map<String, dynamic>> _presetMaps() => [
  {...const BrushPreset().toJson(), 'name': '常用钢笔'},
  {...const BrushPreset(width: 4.2).toJson(), 'name': '粗线笔'},
];

List<Map<String, dynamic>> _longPresetMaps() => [
  {...const BrushPreset().toJson(), 'name': '秋季学期课堂重点钢笔预设名称'},
  {...const BrushPreset(width: 4.2).toJson(), 'name': '粗线笔'},
];

List<Map<String, dynamic>> _manyPresetMaps() => [
  for (var i = 0; i < 8; i++)
    {...BrushPreset(width: 2 + i / 10).toJson(), 'name': '预设 ${i + 1}'},
];

List<_DialogEntry> _entries() => [
  _DialogEntry(
    id: 'request-text',
    title: '重命名笔记',
    confirm: '确定',
    open: (context) =>
        requestText(context, '重命名笔记', value: '旧名称', hint: '笔记名称'),
    submit: (tester) async {
      await tester.enterText(find.byType(TextField), '新名称');
      await tester.testTextInput.receiveAction(TextInputAction.done);
    },
    verifySubmit: (result) => expect(result, '新名称'),
    defaultResult: null,
  ),
  _DialogEntry(
    id: 'confirm-action',
    title: '清空回收站',
    confirm: '清空',
    open: (context) =>
        confirmAction(context, '清空回收站', '此操作无法撤销。', action: '清空'),
    submit: (tester) => tester.tap(find.text('清空')),
    verifySubmit: (result) => expect(result, true),
    defaultResult: false,
  ),
  _DialogEntry(
    id: 'new-note',
    title: '起个名字',
    confirm: '开始写',
    open: (context) => showNewNoteDialog(context, const ['已有笔记']),
    submit: (tester) async {
      await tester.enterText(
        find.byKey(const ValueKey('new-note-name')),
        '会议记录',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
    },
    verifySubmit: (result) => expect(result, '会议记录'),
    defaultResult: null,
  ),
  _DialogEntry(
    id: 'eraser',
    title: '橡皮擦设置',
    confirm: '应用',
    open: (context) =>
        showEraserDialog(context, {'eraserRadius': 9, 'eraserMode': 'whole'}),
    submit: (tester) => tester.tap(find.text('应用')),
    verifySubmit: (result) =>
        expect(result, {'eraserMode': 'whole', 'eraserRadius': 9.0}),
    defaultResult: null,
  ),
  _DialogEntry(
    id: 'tool-input',
    title: '工具设置',
    confirm: '应用',
    open: (context) => showToolInputDialog(
      context,
      pencil: InputTool.lasso,
      finger: InputTool.move,
    ),
    submit: (tester) async {
      await tester.tap(find.byKey(const ValueKey('Pencil / 鼠标')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('橡皮擦').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
    },
    verifySubmit: (result) {
      final choice = result! as ToolInputChoice;
      expect(choice.pencil, InputTool.eraser);
      expect(choice.finger, InputTool.move);
    },
    defaultResult: null,
  ),
  _DialogEntry(
    id: 'brush-presets',
    title: '常用笔刷',
    confirm: '保存',
    open: (context) => showBrushPresetsDialog(context, {
      'brushPresets': _presetMaps(),
      'pinnedBrushes': <Map<String, dynamic>>[],
    }),
    submit: (tester) async {
      await tester.tap(find.byTooltip('固定到工具栏').first);
      await tester.pump();
      await tester.tap(find.text('保存'));
    },
    verifySubmit: (result) {
      final saved = result! as Map<String, dynamic>;
      expect((saved['brushPresets'] as List).length, 2);
      final pinned = saved['pinnedBrushes'] as List;
      expect(pinned.length, 1);
      expect(pinned.single['name'], '常用钢笔');
    },
    defaultResult: null,
  ),
];

Future<void> _loadFonts(WidgetTester tester) => tester.runAsync(() async {
  await (FontLoader(
    'NotoSansSC',
  )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
  await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
        rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
      ))
      .load();
});

Future<void> _captureJpg(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) => tester.runAsync(() async {
  final image =
      await (boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .toImage(pixelRatio: 1);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final decoded = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: data!.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final dir = Directory('artifacts/reports/verification/agent-pipe-trial/dialogs');
    await dir.create(recursive: true);
    await File('${dir.path}/$name.jpg')
        .writeAsBytes(img.encodeJpg(decoded, quality: 72));
  } finally {
    image.dispose();
  }
});

Future<void> _pumpHost(
  WidgetTester tester,
  Future<Object?> Function(BuildContext context) open,
  ValueChanged<Object?> onResult, {
  Brightness brightness = Brightness.light,
  GlobalKey? boundary,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildNoteTheme(brightness),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async => onResult(await open(context)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  final entries = _entries();

  testWidgets('modal confirmation announces its visible title', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final entry = entries.firstWhere((entry) => entry.id == 'confirm-action');
      await _pumpHost(tester, entry.open, (_) {});
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final title = tester
          .getSemantics(find.bySemanticsLabel(entry.title))
          .getSemanticsData();
      expect(title.label, entry.title);
      expect(title.role, ui.SemanticsRole.dialog);
      expect(title.flagsCollection.namesRoute, isTrue);
      expect(find.bySemanticsLabel('此操作无法撤销。'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(entry.title), findsNothing);
    } finally {
      semantics.dispose();
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  for (final brightness in Brightness.values) {
    for (final entry in entries) {
      testWidgets(
        '${entry.id} renders shared glass at 390/1.6 ${brightness.name}',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await _loadFonts(tester);
          final boundary = GlobalKey();
          Object? result;
          await _pumpHost(
            tester,
            entry.open,
            (value) => result = value,
            brightness: brightness,
            boundary: boundary,
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();

          expect(find.byType(NoteDialog), findsOneWidget);
          expect(find.byType(NoteGlassSurface), findsOneWidget);
          expect(find.byType(BackdropFilter), findsOneWidget);
          expect(find.text(entry.title), findsOneWidget);
          expect(find.text(entry.confirm).hitTestable(), findsOneWidget);
          expect(find.text('取消').hitTestable(), findsOneWidget);

          final glass = tester.getRect(find.byType(NoteGlassSurface));
          expect(glass.width, 280);
          expect(glass.left, greaterThanOrEqualTo(16));
          expect(glass.right, lessThanOrEqualTo(390 - 16));
          expect(glass.top, greaterThanOrEqualTo(44));
          expect(glass.bottom, lessThanOrEqualTo(844 - 34));
          expect(glass.height, lessThan(844 - 44 - 34 - 48));

          final dialogContext = tester.element(find.byType(NoteDialog));
          expect(Theme.of(dialogContext).brightness, brightness);
          final surface = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(NoteGlassSurface),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(surface.elevation, 0);
          expect(surface.color, NoteGlassSurface.backgroundOf(dialogContext));

          final route = ModalRoute.of(dialogContext)!;
          // The shared route preserves distinct enter and exit durations.
          expect(route.transitionDuration, const Duration(milliseconds: 180));
          expect(
            route.reverseTransitionDuration,
            const Duration(milliseconds: 120),
          );
          expect(tester.takeException(), isNull);

          await _captureJpg(
            tester,
            boundary,
            '${entry.id}-${brightness.name}-390x1.6',
          );

          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.byType(NoteDialog), findsNothing);
          expect(result, entry.defaultResult);
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('request text keeps actions reachable above the keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _loadFonts(tester);
    Object? result;
    await _pumpHost(
      tester,
      (context) => requestText(
        context,
        '笔记正文',
        value: '第一行',
        hint: '输入正文',
        multiline: true,
      ),
      (value) => result = value,
      brightness: Brightness.dark,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(find.text('确定').hitTestable(), findsOneWidget);
    expect(find.text('取消').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  for (final entry in entries.where(
    (entry) => entry.id == 'eraser' || entry.id == 'tool-input',
  )) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${entry.id} dropdown popup renders above glass ${brightness.name}',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await _loadFonts(tester);
          final boundary = GlobalKey();
          await _pumpHost(
            tester,
            entry.open,
            (_) {},
            brightness: brightness,
            boundary: boundary,
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(find.byType(NoteGlassSurface), findsOneWidget);
          final dropdown = entry.id == 'eraser'
              ? find.byTooltip('擦除方式')
              : find.byKey(const ValueKey('Pencil / 鼠标'));
          await tester.tap(dropdown);
          await tester.pumpAndSettle();
          expect(
            find.text(entry.id == 'eraser' ? '整笔擦除' : '橡皮擦'),
            findsWidgets,
          );
          expect(find.byType(BackdropFilter), findsNWidgets(2));
          expect(tester.takeException(), isNull);
          await _captureJpg(
            tester,
            boundary,
            '${entry.id}-dropdown-${brightness.name}-390x1.6',
          );
          await tester.tapAt(const Offset(2, 2));
          await tester.pumpAndSettle();
          expect(find.byType(BackdropFilter), findsOneWidget);
          expect(find.byType(NoteGlassSurface), findsOneWidget);
          expect(find.byType(NoteDialog), findsOneWidget);
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final entry in entries) {
    testWidgets('${entry.id} submits explicit values', (tester) async {
      Object? result;
      var completed = false;
      await _pumpHost(tester, entry.open, (value) {
        result = value;
        completed = true;
      });
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await entry.submit(tester);
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsNothing);
      expect(completed, isTrue);
      entry.verifySubmit(result);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });

    testWidgets('${entry.id} cancel leaves only the explicit default', (
      tester,
    ) async {
      Object? result;
      await _pumpHost(tester, entry.open, (value) => result = value);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsNothing);
      expect(result, entry.defaultResult);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });

    testWidgets('${entry.id} barrier dismissal returns the default', (
      tester,
    ) async {
      Object? result;
      await _pumpHost(tester, entry.open, (value) => result = value);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsNothing);
      expect(result, entry.defaultResult);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('preset pin, rename, cancelled rename and delete stay in sync', (
    tester,
  ) async {
    Map<String, dynamic>? result;
    await _pumpHost(
      tester,
      (context) => showBrushPresetsDialog(context, {
        'brushPresets': _presetMaps(),
        'pinnedBrushes': <Map<String, dynamic>>[],
      }),
      (value) => result = value as Map<String, dynamic>?,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('固定到工具栏').first);
    await tester.pump();
    await tester.tap(find.byTooltip('重命名预设').first);
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNWidgets(2));
    final renameDialog = find.byType(NoteDialog).last;
    await tester.enterText(
      find.descendant(of: renameDialog, matching: find.byType(TextField)),
      '课堂重点',
    );
    await tester.tap(
      find.descendant(of: renameDialog, matching: find.text('确定')),
    );
    await tester.pumpAndSettle();
    expect(find.text('课堂重点'), findsOneWidget);
    await tester.tap(find.byTooltip('重命名预设').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NoteDialog).last,
        matching: find.text('取消'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('粗线笔'), findsOneWidget);
    await tester.tap(find.byTooltip('删除预设').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = result!;
    final presets = saved['brushPresets'] as List;
    final pinned = saved['pinnedBrushes'] as List;
    expect(presets.length, 1);
    expect(presets.single['name'], '课堂重点');
    expect(pinned.length, 1);
    expect(pinned.single['name'], '课堂重点');
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'brush preset text keeps parameters on one line ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _loadFonts(tester);
        final boundary = GlobalKey();
        await _pumpHost(
          tester,
          (context) => showBrushPresetsDialog(context, {
            'brushPresets': _longPresetMaps(),
            'pinnedBrushes': <Map<String, dynamic>>[],
          }),
          (_) {},
          brightness: brightness,
          boundary: boundary,
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        const longName = '秋季学期课堂重点钢笔预设名称';
        expect(tester.widget<Text>(find.text(longName)).maxLines, 2);
        final name = tester.renderObject<RenderParagraph>(find.text(longName));
        final parameters = tester.renderObject<RenderParagraph>(
          find.text('4.2 · 100%'),
        );
        expect(name.didExceedMaxLines, isFalse);
        expect(parameters.didExceedMaxLines, isFalse);
        expect(name.size.height, greaterThan(parameters.size.height));
        for (final tooltip in ['固定到工具栏', '重命名预设', '删除预设']) {
          expect(find.byTooltip(tooltip).first.hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await _captureJpg(
          tester,
          boundary,
          'brush-presets-long-name-${brightness.name}-390x1.6',
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('brush preset list scrolls to the last row and its actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _loadFonts(tester);
    final boundary = GlobalKey();
    await _pumpHost(
      tester,
      (context) => showBrushPresetsDialog(context, {
        'brushPresets': _manyPresetMaps(),
        'pinnedBrushes': <Map<String, dynamic>>[],
      }),
      (_) {},
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final lastName = find.text('预设 8');
    expect(lastName, findsOneWidget);
    await tester.dragUntilVisible(
      lastName,
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(lastName.hitTestable(), findsOneWidget);
    for (final tooltip in ['固定到工具栏', '重命名预设', '删除预设']) {
      expect(find.byTooltip(tooltip).last.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await _captureJpg(
      tester,
      boundary,
      'brush-presets-long-list-end-light-390x1.6',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('brush presets render at 1180 width without text squeeze', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _loadFonts(tester);
    final boundary = GlobalKey();
    await _pumpHost(
      tester,
      (context) => showBrushPresetsDialog(context, {
        'brushPresets': _longPresetMaps(),
        'pinnedBrushes': <Map<String, dynamic>>[],
      }),
      (_) {},
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(NoteGlassSurface)).width, 340);
    final name = tester.renderObject<RenderParagraph>(
      find.text('秋季学期课堂重点钢笔预设名称'),
    );
    final parameters = tester.renderObject<RenderParagraph>(
      find.text('4.2 · 100%'),
    );
    expect(name.didExceedMaxLines, isFalse);
    expect(parameters.didExceedMaxLines, isFalse);
    for (final tooltip in ['固定到工具栏', '重命名预设', '删除预设']) {
      expect(find.byTooltip(tooltip).first.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await _captureJpg(tester, boundary, 'brush-presets-wide-light-1180x900');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('brush presets enter and exit frames keep actions reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _loadFonts(tester);
    final boundary = GlobalKey();
    await _pumpHost(
      tester,
      (context) => showBrushPresetsDialog(context, {
        'brushPresets': _presetMaps(),
        'pinnedBrushes': <Map<String, dynamic>>[],
      }),
      (_) {},
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await _captureJpg(tester, boundary, 'brush-presets-enter-000');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'brush-presets-enter-060');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'brush-presets-enter-120');
    await tester.pumpAndSettle();
    for (final tooltip in ['固定到工具栏', '重命名预设', '删除预设']) {
      expect(find.byTooltip(tooltip).first.hitTestable(), findsOneWidget);
    }
    await tester.tap(find.text('取消'));
    await tester.pump();
    await _captureJpg(tester, boundary, 'brush-presets-exit-000');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'brush-presets-exit-060');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'brush-presets-exit-120');
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });
}

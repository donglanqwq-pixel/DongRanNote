import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_preferences.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

class _ModalEntry {
  const _ModalEntry(this.id, this.title, this.confirm, this.width, this.open);
  final String id, title, confirm;
  final double width;
  final Future<Object?> Function(BuildContext context) open;
}

List<_ModalEntry> _entries() => [
  _ModalEntry('text', '插入文字', '完成', 520, (context) => showTextDialog(context)),
  _ModalEntry('export', '导出笔记', '分享', 540, (context) async {
    await showExportDialog(
      context,
      Notebook.blank(title: 'Current note'),
      0,
      prepare: (_) async => null,
    );
    return null;
  }),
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
    final dir = Directory('artifacts/reports/verification/editor-modal-glass');
    await dir.create(recursive: true);
    await File('${dir.path}/$name.jpg')
        .writeAsBytes(img.encodeJpg(decoded, quality: 72));
  } finally {
    image.dispose();
  }
});

Future<({Color disc, Color glyph})?> _boldColors(
  WidgetTester tester,
  GlobalKey boundary,
  Rect rect, {
  required bool brightest,
}) => tester.runAsync(() async {
  final image =
      await (boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .toImage(pixelRatio: 1);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    Color at(int x, int y) {
      final i = (y * image.width + x) * 4;
      return Color.fromARGB(
        data.getUint8(i + 3),
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
      );
    }

    final cx = rect.center.dx.round();
    final cy = rect.center.dy.round();
    final disc = at(cx - 12, cy);
    var glyph = at(cx, cy);
    for (var y = cy - 7; y <= cy + 7; y++) {
      for (var x = cx - 7; x <= cx + 7; x++) {
        final color = at(x, y);
        final better = brightest
            ? color.computeLuminance() > glyph.computeLuminance()
            : color.computeLuminance() < glyph.computeLuminance();
        if (better) glyph = color;
      }
    }
    return (disc: disc, glyph: glyph);
  } finally {
    image.dispose();
  }
});

double _contrastRatio(Color a, Color b) {
  final high = math.max(a.computeLuminance(), b.computeLuminance()) + 0.05;
  final low = math.min(a.computeLuminance(), b.computeLuminance()) + 0.05;
  return high / low;
}

Future<void> _pumpHost(
  WidgetTester tester,
  Future<Object?> Function(BuildContext context) open,
  ValueChanged<Object?> onResult, {
  Brightness brightness = Brightness.light,
  Size size = const Size(1180, 900),
  double textScale = 1.6,
  GlobalKey? boundary,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
  tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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

  for (final brightness in Brightness.values) {
    for (final size in const [Size(390, 844), Size(1180, 900)]) {
      for (final entry in entries) {
        testWidgets(
          '${entry.id} shared glass ${brightness.name} ${size.width.toInt()}',
          (tester) async {
            await _loadFonts(tester);
            final boundary = GlobalKey();
            Object? result;
            await _pumpHost(
              tester,
              entry.open,
              (value) => result = value,
              brightness: brightness,
              size: size,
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
            final expectedWidth = size.shortestSide < 600
                ? math.min(
                    (entry.width * .82).roundToDouble(),
                    size.width * .86,
                  )
                : entry.width;
            expect(glass.width, closeTo(expectedWidth, .01));
            expect(glass.left, greaterThanOrEqualTo(16));
            expect(glass.right, lessThanOrEqualTo(size.width - 16));
            expect(glass.top, greaterThanOrEqualTo(44));
            expect(glass.bottom, lessThanOrEqualTo(size.height - 34));
            final confirmRect = tester.getRect(find.text(entry.confirm));
            expect(confirmRect.top, greaterThanOrEqualTo(glass.top));
            expect(confirmRect.bottom, lessThanOrEqualTo(glass.bottom));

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
            // The shared route preserves the separate dismissal duration.
            expect(route.transitionDuration, const Duration(milliseconds: 180));
            expect(
              route.reverseTransitionDuration,
              const Duration(milliseconds: 120),
            );
            expect(tester.takeException(), isNull);
            if (entry.id == 'export') {
              final viewport = tester.getRect(
                find.byType(SingleChildScrollView).first,
              );
              expect(
                tester.getRect(find.text('文件名称')).top,
                greaterThanOrEqualTo(viewport.top),
              );
            }

            await _captureJpg(
              tester,
              boundary,
              '${entry.id}-${brightness.name}-'
              '${size.width.toInt()}x${size.height.toInt()}',
            );

            await tester.tap(find.text('取消'));
            await tester.pumpAndSettle();
            expect(find.byType(NoteDialog), findsNothing);
            expect(result, isNull);
            await tester.pump(const Duration(milliseconds: 400));
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final brightness in Brightness.values) {
    for (final width in [280.0, 390.0]) {
      testWidgets('export delivery narrow 1.6 ${brightness.name} $width', (
        tester,
      ) async {
        await _loadFonts(tester);
        final boundary = GlobalKey();
        for (final native in [false, true]) {
          await _pumpHost(
            tester,
            (context) async {
              if (native) {
                await showFileDeliveryDialog(
                  context,
                  title: '导出可编辑笔记',
                  prepare: (_) async => null,
                );
              } else {
                await showExportDialog(
                  context,
                  Notebook.blank(title: 'Current note'),
                  0,
                  prepare: (_) async => null,
                );
              }
              return null;
            },
            (_) {},
            brightness: brightness,
            size: Size(width, 844),
            textScale: 1.6,
            boundary: boundary,
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          for (final label in ['分享', '保存文件']) {
            expect(find.text(label).hitTestable(), findsOneWidget);
            final rect = tester.getRect(find.text(label));
            expect(rect.left, greaterThanOrEqualTo(16));
            expect(rect.right, lessThanOrEqualTo(width - 16));
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(find.byType(NoteDialog), findsOneWidget);
          }
          expect(find.text('导出后分享'), findsNothing);
          expect(tester.takeException(), isNull);
          await _captureJpg(
            tester,
            boundary,
            'delivery-${native ? 'native' : 'export'}-${brightness.name}-${width.toInt()}-1.6',
          );
          await tester.tap(find.text(native ? '关闭' : '取消'));
          await tester.pumpAndSettle();
        }
      });
    }
  }
  testWidgets('text modal enter and exit frames fade the same surface', (
    tester,
  ) async {
    await _loadFonts(tester);
    final boundary = GlobalKey();
    await _pumpHost(tester, entries[0].open, (_) {}, boundary: boundary);
    await tester.tap(find.text('open'));
    await tester.pump();
    await _captureJpg(tester, boundary, 'text-enter-000-light-1180x900');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'text-enter-060-light-1180x900');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'text-enter-120-light-1180x900');
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();
    await _captureJpg(tester, boundary, 'text-exit-000-light-1180x900');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'text-exit-060-light-1180x900');
    await tester.pump(const Duration(milliseconds: 60));
    await _captureJpg(tester, boundary, 'text-exit-120-light-1180x900');
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('text font and alignment menus are glass and return values', (
    tester,
  ) async {
    await _loadFonts(tester);
    final size = const Size(390, 844);
    final boundary = GlobalKey();
    Object? result;
    await _pumpHost(
      tester,
      entries[0].open,
      (value) => result = value,
      brightness: Brightness.dark,
      size: size,
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(result, isNull);

    await tester.enterText(find.byKey(const ValueKey('text-content')), '你好世界');
    await tester.tap(find.byTooltip('字体'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    await _captureJpg(tester, boundary, 'text-font-menu-dark-390x844');
    await tester.tap(find.text('衬线').last);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.byType(NoteGlassSurface), findsOneWidget);
    expect(find.text('衬线'), findsOneWidget);

    await tester.tap(find.byTooltip('文字对齐'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    await _captureJpg(tester, boundary, 'text-align-menu-dark-390x844');
    await tester.tap(find.byIcon(LucideIcons.alignCenter).last);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.byType(NoteGlassSurface), findsOneWidget);

    await tester.tap(find.byTooltip('粗体'));
    await tester.pump();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final object = result! as NoteObject;
    expect(object.text, '你好世界');
    expect(object.fontFamily, 'serif');
    expect(object.textAlign, 'center');
    expect(object.bold, isTrue);
    expect(object.fontSize, 22);
    expect(object.color, 0xff29282d);
    expect(object.height, 180);

    await _pumpHost(
      tester,
      (context) => showTextDialog(
        context,
        object: NoteObject(
          id: 'text',
          type: ObjectType.text,
          text: '中文',
          fontFamily: 'Custom Font',
        ),
      ),
      (value) => result = value,
      brightness: Brightness.dark,
      size: size,
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Custom Font（可用时）'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bold toggle keeps light contrast in both states', (
    tester,
  ) async {
    await _loadFonts(tester);
    for (final size in const [Size(390, 844), Size(1180, 900)]) {
      final boundary = GlobalKey();
      Object? result;
      await _pumpHost(
        tester,
        entries[0].open,
        (value) => result = value,
        size: size,
        boundary: boundary,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final boldButton = find.ancestor(
        of: find.byIcon(LucideIcons.bold),
        matching: find.byType(IconButton),
      );
      final unselected = <WidgetState>{};
      const selected = {WidgetState.selected};
      final style = tester.widget<IconButton>(boldButton).style!;
      const lightInk = Color(0xff171b23);
      const lightAccent = Color(0xff2563eb);
      expect(
        style.backgroundColor!.resolve(unselected),
        lightInk.withValues(alpha: .08),
      );
      expect(style.backgroundColor!.resolve(selected), lightAccent);
      expect(style.foregroundColor!.resolve(unselected), lightInk);
      expect(style.foregroundColor!.resolve(selected), Colors.white);
      expect(style.iconColor!.resolve(unselected), lightInk);
      expect(style.iconColor!.resolve(selected), Colors.white);

      final rect = tester.getRect(boldButton);
      final unselectedColors = (await _boldColors(
        tester,
        boundary,
        rect,
        brightest: false,
      ))!;
      expect(
        _contrastRatio(unselectedColors.glyph, unselectedColors.disc),
        greaterThanOrEqualTo(4.5),
      );
      await _captureJpg(
        tester,
        boundary,
        'text-bold-unselected-light-${size.width.toInt()}x${size.height.toInt()}',
      );

      await tester.tap(find.byTooltip('粗体'));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(boldButton).isSelected, isTrue);
      final selectedColors = (await _boldColors(
        tester,
        boundary,
        rect,
        brightest: true,
      ))!;
      expect(
        _contrastRatio(selectedColors.glyph, selectedColors.disc),
        greaterThanOrEqualTo(4.5),
      );
      await _captureJpg(
        tester,
        boundary,
        'text-bold-selected-light-${size.width.toInt()}x${size.height.toInt()}',
      );

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('export restores preferences and keeps range validation', (
    tester,
  ) async {
    await _loadFonts(tester);
    final boundary = GlobalKey();
    Object? result;
    final note = Notebook(
      id: 'note',
      title: 'Current note',
      pages: [
        NotePage(id: 'p1'),
        NotePage(id: 'p2'),
        NotePage(id: 'p3'),
      ],
    );
    const saved = ExportPreferences(
      range: 'current',
      options: ExportOptions(
        format: ExportFormat.jpg,
        scale: 4,
        quality: 75,
        includeBackground: false,
        watermark: true,
        watermarkText: 'DongLan',
        watermarkSize: 20,
        watermarkMargin: 24,
        watermarkOpacity: .6,
      ),
    );
    await _pumpHost(
      tester,
      (context) async {
        await showExportDialog(
          context,
          note,
          0,
          preferences: saved,
          prepare: (request) async {
            result = request;
            return null;
          },
        );
        return null;
      },
      (value) => result = value,
      brightness: Brightness.light,
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Current note'), findsOneWidget);
    expect(find.text('JPG 质量 75'), findsOneWidget);
    expect(find.text('水印文字'), findsOneWidget);
    expect(find.text('DongLan'), findsOneWidget);
    expect(find.text('水印大小 20 pt'), findsOneWidget);
    expect(find.text('边距 24 pt'), findsOneWidget);
    expect(find.text('不透明度 60%'), findsOneWidget);
    expect(find.text('当前页（1）'), findsOneWidget);
    expect(find.text('4× (288 dpi)'), findsOneWidget);
    for (final labels in [('导出范围', '当前页（1）'), ('图像分辨率', '4× (288 dpi)')]) {
      final label = tester.getRect(find.text(labels.$1));
      final value = tester.getRect(find.text(labels.$2));
      expect(label.center.dy, closeTo(value.center.dy, 1));
      expect(label.right, lessThan(value.left));
    }
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '包含纸张与底稿'),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '右下角品牌水印'),
          )
          .value,
      isTrue,
    );
    expect(find.text('导出后分享'), findsNothing);
    await _captureJpg(tester, boundary, 'export-watermark-light-1180x900');
    await tester.scrollUntilVisible(
      find.text('不透明度 60%'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('不透明度 60%').hitTestable(), findsOneWidget);
    await _captureJpg(
      tester,
      boundary,
      'export-watermark-options-light-1180x900',
    );

    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    final request = result! as ExportRequest;
    expect(request.range, 'current');
    expect(request.filename, 'Current note');
    expect(request.share, isTrue);
    expect(request.options.format, ExportFormat.jpg);
    expect(request.options.pageIndices, [0]);
    expect(request.options.scale, 4);
    expect(request.options.quality, 75);
    expect(request.options.includeBackground, isFalse);
    expect(request.options.watermark, isTrue);
    expect(request.options.watermarkText, 'DongLan');
    expect(request.options.watermarkOpacity, .6);
    expect(request.options.watermarkSize, 20);
    expect(request.options.watermarkMargin, 24);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    result = null;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('JPG 质量 75'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export range and resolution menus stay glass and validate', (
    tester,
  ) async {
    await _loadFonts(tester);
    final size = const Size(390, 844);
    final boundary = GlobalKey();
    Object? result;
    final note = Notebook(
      id: 'note',
      title: 'Current note',
      pages: [
        NotePage(id: 'p1'),
        NotePage(id: 'p2'),
        NotePage(id: 'p3'),
      ],
    );
    await _pumpHost(
      tester,
      (context) async {
        await showExportDialog(
          context,
          note,
          0,
          prepare: (request) async {
            result = request;
            return null;
          },
        );
        return null;
      },
      (value) => result = value,
      brightness: Brightness.dark,
      size: size,
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('导出范围'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    await _captureJpg(tester, boundary, 'export-range-menu-dark-390x844');
    await tester.tap(find.text('指定页码').last);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.byType(NoteGlassSurface), findsOneWidget);

    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入页码。'), findsOneWidget);
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(result, isNull);

    await tester.enterText(find.widgetWithText(TextField, '页码范围'), '1-2');
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    final request = result! as ExportRequest;
    expect(request.range, 'range');
    expect(request.options.pageIndices, [0, 1]);
    expect(request.filename, 'Current note');
    expect(request.options.format, ExportFormat.pdf);
    expect(request.options.scale, 2);
    expect(request.options.quality, 90);
    expect(request.options.includeBackground, isTrue);
    expect(request.options.watermark, isFalse);
    expect(request.share, isTrue);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    result = null;
    await _pumpHost(
      tester,
      (context) async {
        await showExportDialog(
          context,
          note,
          0,
          prepare: (request) async {
            result = request;
            return null;
          },
        );
        return null;
      },
      (value) => result = value,
      brightness: Brightness.light,
      boundary: boundary,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('图像分辨率'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    await _captureJpg(
      tester,
      boundary,
      'export-resolution-menu-light-1180x900',
    );
    await tester.tap(find.text('3× (216 dpi)').last);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.byType(NoteGlassSurface), findsOneWidget);
    expect(find.text('3× (216 dpi)'), findsOneWidget);
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect((result! as ExportRequest).options.scale, 3);
    expect(tester.takeException(), isNull);
  });
}

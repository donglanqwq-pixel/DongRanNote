import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/library_background.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

import 'glass_tone_pair_test.dart' show expectedGlassBlur;

import 'text_font_menu_visual_test.dart' show loadMenuFonts;

const _output =
    'artifacts/reports/verification/adaptive-glass-20261126/legacy-scenes';
const _baselineOutput =
    'artifacts/reports/verification/light-surface-darkening-20261126';
const _phase = String.fromEnvironment('SURFACE_PHASE', defaultValue: 'after');
const _compareBaseline = bool.fromEnvironment('COMPARE_SURFACE_BASELINE');

Future<void> _capture(WidgetTester tester, GlobalKey key, String scene) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: bytes.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      final file = File('$_output/$_phase-$scene.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(raster, quality: 90));
      await File('$_output/$_phase-$scene.rgba').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
      if (_compareBaseline && scene != 'library-phone-large') {
        final before = await File('$_baselineOutput/baseline-$scene.rgba')
            .readAsBytes();
        final after = bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
        expect(after.length, before.length);
        final changed = List.generate(
          after.length,
          (i) => i,
        ).where((i) => after[i] != before[i]).length;
        final evidence = <String, Object>{
          'size': [image.width, image.height],
          'changedChannels': changed,
        };
        {
          final regions = scene == 'library-light'
              ? [
                  const Rect.fromLTWH(750, 440, 30, 30),
                  const Rect.fromLTWH(550, 145, 20, 20),
                ]
              : [const Rect.fromLTWH(670, 175, 30, 20)];
          List<double> meanRgb(List<int> source, Rect region) {
            final sums = [0.0, 0.0, 0.0];
            for (var y = region.top.toInt(); y < region.bottom; y++) {
              for (var x = region.left.toInt(); x < region.right; x++) {
                final offset = (y * image.width + x) * 4;
                for (var c = 0; c < 3; c++) {
                  sums[c] += source[offset + c];
                }
              }
            }
            return sums.map((v) => v / (region.width * region.height)).toList();
          }

          evidence['regions'] = [
            for (final region in regions)
              (() {
                final oldRgb = meanRgb(before, region);
                final newRgb = meanRgb(after, region);
                return {'rect': '$region', 'before': oldRgb, 'after': newRgb};
              })(),
          ];
        }
        await File(
          '$_output/comparison-$scene.json',
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(evidence));
      }
    } finally {
      image.dispose();
    }
  });
}

void main() {
  testWidgets(
    'surface tokens keep neutral adaptive library filter without tint',
    (tester) async {
      for (final dark in [false, true]) {
        late Color surface;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            home: Builder(
              builder: (context) {
                surface = NoteGlassSurface.backgroundOf(context);
                return const LibraryGlassSurface(child: SizedBox.expand());
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(surface, Colors.transparent);
        final library = tester.widget<NoteGlassSurface>(
          find.descendant(
            of: find.byType(LibraryGlassSurface),
            matching: find.byType(NoteGlassSurface),
          ),
        );
        expect(library.materialColor, isNull);
        expect(library.backgroundBlurSigma, 0);
        expect(library.paintBackground, isTrue);
      }
      expect(NoteGlassSurface.blurFor(.5), expectedGlassBlur(15));
    },
  );
  for (final scene in [
    ('light', false, 1180.0, 1.0),
    ('dark', true, 1180.0, 1.0),
    if (_phase == 'after') ('phone-large', false, 390.0, 1.6),
  ]) {
    testWidgets('winter library ${scene.$1} material', (tester) async {
      tester.view.physicalSize = Size(scene.$3, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('冬日材质');
      final root = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(
              scene.$2 ? Brightness.dark : Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scene.$4)),
              child: child!,
            ),
            home: LibraryScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final wallpaper = find.byWidgetPredicate(
        (w) => w is Image && w.image.runtimeType.toString() == '_StillImage',
      );
      for (var i = 0; i < 100 && wallpaper.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(wallpaper, findsWidgets);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('note-card-${note.id}')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextButton, '重命名'), findsOneWidget);
      await _capture(tester, root, 'library-${scene.$1}');
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }

  testWidgets('real editor text properties over white paper', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await loadMenuFonts(tester);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveSettings({'theme': 'light'});
    await repo.createNotebook(
      '纸上材质',
      background: const PageBackground(color: 0xffffffff),
    );
    final root = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('纸上材质'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteCanvas), findsOneWidget);
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('插入文字'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('text-content')),
      '冬日札记 Aa 123',
    );
    await tester.pump();
    // Unfocus to keep the text-caret clock out of the stable comparison.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('text-content')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.style.color, const Color(0xff171b23));
    expect(editable.cursorColor, const Color(0xff171b23));
    await _capture(tester, root, 'editor-white-paper');
    for (final progress in [0.0, .25, .5, 1.0]) {
      expect(
        NoteGlassSurface.blurFor(progress),
        expectedGlassBlur(30 * progress),
      );
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });
}

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'glass_tone_pair_test.dart' show expectedGlassBlur;

import 'text_font_menu_visual_test.dart' show loadMenuFonts, cardGeometry;

const output = 'artifacts/reports/verification/glass-transparency-20261126';

Future<img.Image> frame(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async => (await tester.runAsync(() async {
  final image =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final raster = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: bytes.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final file = File('$output/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(raster, quality: 90));
    return raster;
  } finally {
    image.dispose();
  }
}))!;

List<double> rgb(img.Image image, Offset point) {
  final p = image.getPixel(point.dx.floor(), point.dy.floor());
  return [p.r.toDouble(), p.g.toDouble(), p.b.toDouble()];
}

double difference(List<double> a, List<double> b) =>
    List.generate(3, (i) => (a[i] - b[i]).abs()).reduce((a, b) => a + b) / 3;

Future<void> record(WidgetTester tester, String name, Object data) async {
  await tester.runAsync(
    () => File('$output/$name.txt').writeAsString('$data\n'),
  );
  // Keep raw numerical evidence beside the JPEG, not inferred from JPEG colors.
  // ignore: avoid_print
  print('$name: $data');
}

Future<void> menuFrames(WidgetTester tester, GlobalKey key, String name) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 144));
  await tester.pump(const Duration(milliseconds: 54));
  final early = cardGeometry(tester).reveal as double;
  expectCardBlur(tester);
  await frame(tester, key, '$name-reveal-054ms');
  await tester.pump(const Duration(milliseconds: 54));
  final middle = cardGeometry(tester).reveal as double;
  expectCardBlur(tester);
  await frame(tester, key, '$name-reveal-108ms');
  expect(early, greaterThan(0));
  expect(middle, greaterThan(early));
  expect(middle, lessThan(1));
  await tester.pumpAndSettle();
  expect(cardGeometry(tester).reveal, 1);
  expectCardBlur(tester);
  await frame(tester, key, '$name-stable');
  await record(tester, '$name-animation', {
    'early': early,
    'middle': middle,
    'menu': '${cardGeometry(tester).menu}',
    'filters': tester
        .widgetList<BackdropFilter>(find.byType(BackdropFilter))
        .map((w) => '${w.filter}')
        .toList(),
  });
}

void expectCardBlur(WidgetTester tester) {
  final dynamic geometry = cardGeometry(tester);
  for (final part in [
    ('_CardSourceClip', geometry.scale as double),
    ('_CardExtensionClip', geometry.reveal as double),
  ]) {
    final clips = find.byWidgetPredicate(
      (w) => w is ClipPath && w.clipper.runtimeType.toString() == part.$1,
    );
    if (geometry.reveal == 1) {
      continue; // At rest the shared full contour replaces both partitions.
    }
    expect(clips, findsOneWidget);
    final filters = find.descendant(
      of: clips,
      matching: find.byType(BackdropFilter),
    );
    expect(filters, findsOneWidget);
    expect(
      tester.widget<BackdropFilter>(filters).filter,
      NoteGlassSurface.filterFor(
        part.$2,
        brightness: Theme.of(tester.element(filters)).brightness,
      ),
    );
  }
}

void main() {
  testWidgets('explicit glass endpoints keep priority over ambient motion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await loadMenuFonts(tester);
    final capture = GlobalKey();
    final routeContext = GlobalKey();
    final inherited = GlobalKey(), full = GlobalKey(), hidden = GlobalKey();
    Widget surfaces() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        NoteGlassSurface(
          key: inherited,
          child: const SizedBox(
            width: 180,
            height: 160,
            child: Center(child: Text('继承进度')),
          ),
        ),
        const SizedBox(width: 12),
        NoteGlassSurface(
          key: full,
          reveal: 1,
          child: const SizedBox(
            width: 180,
            height: 160,
            child: Center(child: Text('显式 1')),
          ),
        ),
        const SizedBox(width: 12),
        NoteGlassSurface(
          key: hidden,
          reveal: 0,
          child: const SizedBox(width: 180, height: 160),
        ),
      ],
    );
    void check(GlobalKey key, double progress) {
      final filter = tester.widget<BackdropFilter>(
        find.descendant(
          of: find.byKey(key),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(
        filter.filter,
        NoteGlassSurface.filterFor(
          progress,
          brightness: Theme.of(tester.element(find.byKey(key))).brightness,
        ),
      );
      expect(filter.enabled, progress > 0);
      expect(
        tester.widget<NoteGlassSurface>(find.byKey(key)).reveal,
        key == hidden ? 0 : 1,
      );
    }

    for (final progress in [.2, .8]) {
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.dark),
            home: Scaffold(
              body: Stack(
                children: [
                  GridView.count(
                    crossAxisCount: 14,
                    physics: const NeverScrollableScrollPhysics(),
                    children: List.generate(
                      126,
                      (i) => ColoredBox(
                        color: (i + i ~/ 14).isEven
                            ? const Color(0xff587cad)
                            : const Color(0xffbb9879),
                      ),
                    ),
                  ),
                  Center(
                    child: NoteMotionInteraction(
                      enabled: false,
                      motion: AlwaysStoppedAnimation(progress),
                      child: surfaces(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      check(inherited, progress);
      check(full, 1);
      check(hidden, 0);
      await frame(tester, capture, 'explicit-endpoints-ambient-$progress');
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(key: routeContext, builder: (_) => const Scaffold()),
      ),
    );
    showDialog<void>(
      context: routeContext.currentContext!,
      builder: (_) => Center(child: surfaces()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final route = ModalRoute.of(tester.element(find.byKey(inherited)))!;
    expect(route.animation!.value, inExclusiveRange(0, 1));
    check(inherited, route.animation!.value);
    check(full, 1);
    check(hidden, 0);
    Navigator.of(tester.element(find.byKey(inherited))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'neutral glass pairs mapped brightness and foreground with their theme',
    (tester) async {
      late Color light, dark;
      late Color lightMapped, darkMapped;
      void expectThemeTokens(BuildContext context, Brightness brightness) {
        final theme = Theme.of(context);
        final accent = theme.extension<NoteAccentTheme>()!.accent!;
        final surface = NoteGlassSurface.backgroundOf(context);
        expect(surface, Colors.transparent);
        final foreground = brightness == Brightness.dark
            ? const Color(0xfff4f6fa)
            : const Color(0xff171b23);
        expect(NoteGlassSurface.foregroundOf(context), foreground);
        expect(
          NoteGlassSurface.secondaryForegroundOf(context),
          foreground.withValues(alpha: .95),
        );
        expect(NoteGlassSurface.accentOf(context), accent);
        final background = Color.alphaBlend(
          surface,
          NoteGlassSurface.toneMappedColor(
            theme.scaffoldBackgroundColor,
            brightness: brightness,
          ),
        );
        final ink = NoteGlassSurface.accentForegroundOf(context);
        final a = ink.computeLuminance(), b = background.computeLuminance();
        expect(
          ((a > b ? a : b) + .05) / ((a > b ? b : a) + .05),
          greaterThanOrEqualTo(4.5),
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Row(
            children: [
              Theme(
                data: buildNoteTheme(Brightness.light, seed: '3b82f6'),
                child: Builder(
                  builder: (context) {
                    light = NoteGlassSurface.backgroundOf(context);
                    lightMapped = NoteGlassSurface.toneMappedColor(
                      const Color(0xff808080),
                      brightness: Brightness.light,
                    );
                    expectThemeTokens(context, Brightness.light);
                    return const SizedBox.shrink();
                  },
                ),
              ),
              Theme(
                data: buildNoteTheme(Brightness.dark, seed: '3b82f6'),
                child: Builder(
                  builder: (context) {
                    dark = NoteGlassSurface.backgroundOf(context);
                    darkMapped = NoteGlassSurface.toneMappedColor(
                      const Color(0xff808080),
                      brightness: Brightness.dark,
                    );
                    expectThemeTokens(context, Brightness.dark);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ],
          ),
        ),
      );
      expect(light, Colors.transparent);
      expect(dark, Colors.transparent);
      expect(
        lightMapped.computeLuminance(),
        greaterThan(darkMapped.computeLuminance()),
      );
      expect(light.a, 0);
      expect(dark.a, 0);
    },
  );
  testWidgets(
    'explicit presence and popup glass ramp sigma with actual motion',
    (tester) async {
      late StateSetter update;
      var visible = false;
      final surface = GlobalKey();
      final contextKey = GlobalKey();
      Future<void> fixture(Widget child) =>
          tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
      for (final progress in [.25, .5, .75]) {
        await fixture(
          NoteGlassSurface(
            key: surface,
            reveal: progress,
            child: const SizedBox(width: 200, height: 200),
          ),
        );
        final filter = find.descendant(
          of: find.byKey(surface),
          matching: find.byType(BackdropFilter),
        );
        expect(
          tester.widget<BackdropFilter>(filter).filter,
          NoteGlassSurface.filterFor(progress, brightness: Brightness.light),
        );
      }
      await fixture(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return NotePresence(
              visible: visible,
              child: NoteGlassSurface(
                key: surface,
                child: const SizedBox(width: 200, height: 200),
              ),
            );
          },
        ),
      );
      update(() => visible = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      final motion = NoteMotionInteraction.motionOf(
        tester.element(find.byKey(surface)),
      )!;
      expect(motion.value, inExclusiveRange(0, 1));
      expect(
        tester
            .widget<BackdropFilter>(
              find.descendant(
                of: find.byKey(surface),
                matching: find.byType(BackdropFilter),
              ),
            )
            .filter,
        NoteGlassSurface.filterFor(motion.value, brightness: Brightness.light),
      );
      await tester.pumpAndSettle();
      await fixture(
        Builder(key: contextKey, builder: (_) => const SizedBox.expand()),
      );
      showDialog<void>(
        context: contextKey.currentContext!,
        builder: (_) => NoteGlassSurface(
          key: surface,
          child: const SizedBox(width: 200, height: 200),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final route = ModalRoute.of(tester.element(find.byKey(surface)))!;
      final progress = route.animation!.value;
      expect(progress, inExclusiveRange(0, 1));
      expect(
        tester
            .widget<BackdropFilter>(
              find.descendant(
                of: find.byKey(surface),
                matching: find.byType(BackdropFilter),
              ),
            )
            .filter,
        NoteGlassSurface.filterFor(progress, brightness: Brightness.light),
      );
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byKey(surface))).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  for (final dark in [false, true]) {
    testWidgets('shared material transmits actual backdrop color dark=$dark', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(680, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final root = GlobalKey();
      late Color current;
      final old = dark ? const Color(0xb82c2e36) : const Color(0x9e1c1c1e);
      Widget sample(Color tint) => SizedBox(
        width: 260,
        height: 260,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: ColoredBox(color: Color(0xff547caa))),
                Expanded(child: ColoredBox(color: Color(0xffbc9176))),
              ],
            ),
            NoteGlassSurface(
              materialColor: tint,
              child: const Center(child: Text('普通 · 衬线 · 等宽')),
            ),
          ],
        ),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
            debugShowCheckedModeBanner: false,
            home: Builder(
              builder: (context) {
                current = NoteGlassSurface.backgroundOf(context);
                return Scaffold(
                  body: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        sample(old),
                        const SizedBox(width: 32),
                        sample(current),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final raster = await frame(
        tester,
        root,
        '${dark ? 'dark' : 'light'}-controlled-color-transmission',
      );
      final oldBlue = rgb(raster, const Offset(104, 130));
      final oldWarm = rgb(raster, const Offset(280, 130));
      final newBlue = rgb(raster, const Offset(396, 130));
      final newWarm = rgb(raster, const Offset(572, 130));
      final oldSpread = difference(oldBlue, oldWarm);
      final newSpread = difference(newBlue, newWarm);
      expect(current.a, 0);
      expect(
        newSpread,
        greaterThan(oldSpread),
        reason: 'neutral mapped glass retains more backdrop color than the legacy thick tint',
      );
      await record(tester, '${dark ? 'dark' : 'light'}-controlled-rgba', {
        'oldBlue': oldBlue,
        'oldWarm': oldWarm,
        'newBlue': newBlue,
        'newWarm': newWarm,
        'oldSpread': oldSpread,
        'newSpread': newSpread,
        'transmissionRatio': newSpread / oldSpread,
      });
      for (final progress in [0.0, .25, .5, 1.0]) {
        expect(
          NoteGlassSurface.blurFor(progress),
          expectedGlassBlur(30 * progress),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final scene in [
    ('light', false, 1180.0, 1.0),
    ('dark', true, 1180.0, 1.0),
    ('phone-large', true, 390.0, 1.6),
  ]) {
    testWidgets('real winter library transmits backdrop ${scene.$1}', (
      tester,
    ) async {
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
      expect(
        wallpaper,
        findsWidgets,
        reason: 'the bundled winter image must actually be decoded',
      );
      await tester.pumpAndSettle();
      final before = await frame(
        tester,
        root,
        'library-${scene.$1}-background',
      );
      await tester.tap(
        find.byKey(ValueKey('note-card-${note.id}')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await menuFrames(tester, root, 'library-${scene.$1}');
      final libraryCommandFinder = find.widgetWithText(TextButton, '重命名');
      final libraryCommand = tester.widget<TextButton>(libraryCommandFinder);
      expect(
        libraryCommand.style!.foregroundColor!.resolve({}),
        NoteGlassSurface.foregroundOf(tester.element(libraryCommandFinder)),
      );
      final menu = cardGeometry(tester).menu as Rect;
      final after = await frame(tester, root, 'library-${scene.$1}-sampled');
      // Sample actual command-row interiors: adding export commands changes the
      // menu height, so fixed fractions no longer identify the same backdrop.
      final points = [
        for (final label in [
          '重命名',
          '复制',
          '移动',
          '收藏',
          '置顶',
          '导出 PDF / 图片',
          '导出可编辑笔记',
          '删除',
        ])
          Offset(
            menu.left + 18,
            tester.getRect(find.widgetWithText(TextButton, label)).center.dy,
          ),
      ];
      final colors = [for (final point in points) rgb(after, point)];
      final spatialSpread = [
        for (var i = 0; i < colors.length; i++)
          for (var j = i + 1; j < colors.length; j++)
            difference(colors[i], colors[j]),
      ].reduce((a, b) => a > b ? a : b);
      expect(
        spatialSpread,
        greaterThan(1),
        reason: 'the actual winter backdrop must retain spatial color variation through the menu',
      );
      await record(tester, 'library-${scene.$1}-raw-backdrop', [
        for (final p in points)
          {'point': '$p', 'before': rgb(before, p), 'glass': rgb(after, p)},
      ]);
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }

  for (final scene in [
    (
      darkPaper: false,
      darkApp: false,
      name: 'editor-white-paper',
      label: 'real editor properties over white paper',
    ),
    (
      darkPaper: true,
      darkApp: true,
      name: 'editor-dark-paper',
      label: 'real editor properties over dark paper',
    ),
    (
      darkPaper: false,
      darkApp: true,
      name: 'editor-app-theme-dark-paper-brightness-white',
      label: 'cross theme real editor dark app over white paper',
    ),
    (
      darkPaper: true,
      darkApp: false,
      name: 'editor-app-theme-light-paper-brightness-dark',
      label: 'cross theme real editor light app over dark paper',
    ),
  ]) {
    testWidgets(scene.label, (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadMenuFonts(tester);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'theme': scene.darkApp ? 'dark' : 'light'});
      await repo.createNotebook(
        '纸上材质',
        background: PageBackground(
          color: scene.darkPaper ? 0xff202632 : 0xffffffff,
        ),
      );
      final root = GlobalKey();
      final name = scene.name;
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
      await frame(tester, root, '$name-background');
      for (final command in [
        ('文件', '导入 PDF', 'file'),
        ('插入几何图形', '矩形', 'shape'),
      ]) {
        await tester.tap(find.byTooltip(command.$1));
        await tester.pumpAndSettle();
        final row = find.widgetWithText(TextButton, command.$2);
        final sameLayerForeground = Theme.of(tester.element(row))
            .textTheme
            .bodyLarge!
            .color;
        final glyph = find
            .descendant(of: row, matching: find.byType(RichText))
            .first;
        expect(
          tester.widget<RichText>(glyph).text.style!.color,
          sameLayerForeground,
          reason: 'connected command rows inherit their actual glass Theme without composing another layer',
        );
        await frame(tester, root, '$name-${command.$3}-menu-stable');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('插入文字'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await frame(tester, root, '$name-properties-middle');
      await tester.pumpAndSettle();
      if (scene.darkApp != scene.darkPaper) {
        await tester.enterText(
          find.byKey(const ValueKey('text-content')),
          '文字清晰度 Aa 123',
        );
        await tester.pump();
      }
      final field = find.descendant(
        of: find.byKey(const ValueKey('text-content')),
        matching: find.byType(EditableText),
      );
      final mappedPaper = Color.alphaBlend(
        NoteGlassSurface.backgroundOf(tester.element(field)),
        NoteGlassSurface.toneMappedColor(
          Color(scene.darkPaper ? 0xff202632 : 0xffffffff),
          brightness: scene.darkApp ? Brightness.dark : Brightness.light,
        ),
      );
      final expectedForeground = scene.darkApp
          ? const Color(0xfff4f6fa)
          : const Color(0xff171b23);
      expect(
        mappedPaper.computeLuminance(),
        scene.darkApp ? lessThan(.179) : greaterThan(.179),
      );
      final editable = tester.widget<EditableText>(field);
      expect(editable.style.color, expectedForeground);
      expect(editable.cursorColor, expectedForeground);
      final fileButton = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == '文件',
      );
      final fileGlyph = find
          .descendant(of: fileButton, matching: find.byType(RichText))
          .first;
      expect(
        tester.widget<RichText>(fileGlyph).text.style!.color,
        expectedForeground,
      );
      final fieldContext = tester.element(field);
      expect(NoteGlassSurface.backgroundOf(fieldContext).a, 0);
      await frame(tester, root, '$name-properties-stable');
      await tester.tap(find.byTooltip('字体'));
      await menuFrames(tester, root, '$name-font');
      final menuButtonFinder = find.widgetWithText(TextButton, '衬线');
      final menuContext = tester.element(menuButtonFinder);
      final expectedMenuForeground = NoteGlassSurface.foregroundOf(menuContext);
      final menuGlyph = find
          .descendant(of: menuButtonFinder, matching: find.byType(RichText))
          .first;
      expect(
        tester.widget<RichText>(menuGlyph).text.style!.color,
        expectedMenuForeground,
      );
      final live = find.byKey(const ValueKey('card-menu-live-source'));
      final sourceText = find.descendant(of: live, matching: find.text('默认'));
      final sourceGlyph = find
          .descendant(of: sourceText, matching: find.byType(RichText))
          .first;
      expect(
        tester.widget<RichText>(sourceGlyph).text.style!.color,
        expectedMenuForeground,
        reason: 'the live source uses the same newly composed glass foreground as the menu',
      );
      final sourceIcon = find
          .descendant(of: live, matching: find.byType(Icon))
          .first;
      final sourceIconGlyph = find
          .descendant(of: sourceIcon, matching: find.byType(RichText))
          .first;
      expect(
        tester.widget<RichText>(sourceIconGlyph).text.style!.color,
        expectedMenuForeground,
      );
      await tester.tap(find.widgetWithText(TextButton, '衬线'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text-content')), findsOneWidget);
      expect(find.text('衬线'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('设置'));
      await tester.tap(find.byTooltip('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final drawer = find.byKey(const ValueKey('editor-settings-panel'));
      final drawerGlass = find
          .descendant(of: drawer, matching: find.byType(NoteGlassSurface))
          .first;
      final drawerMotion = NoteMotionInteraction.motionOf(
        tester.element(drawerGlass),
      )!;
      expect(drawerMotion.value, inExclusiveRange(0, 1));
      final drawerFilter = find
          .descendant(of: drawerGlass, matching: find.byType(BackdropFilter))
          .first;
      expect(
        tester.widget<BackdropFilter>(drawerFilter).filter,
        NoteGlassSurface.filterFor(
          drawerMotion.value,
          sigma: 60,
          brightness: Theme.of(tester.element(drawerGlass)).brightness,
        ),
      );
      await frame(tester, root, '$name-settings-middle');
      await tester.pumpAndSettle();
      await frame(tester, root, '$name-settings-stable');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

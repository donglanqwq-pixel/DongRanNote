import 'dart:io';
import 'dart:convert';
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

import 'text_font_menu_visual_test.dart' show loadMenuFonts, cardGeometry;

const output = 'artifacts/reports/verification/adaptive-glass-20261126';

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
    await File('$output/$name.rgba').writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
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

Future<void> menuFrames(
  WidgetTester tester,
  GlobalKey key,
  String name, {
  VoidCallback? checkBounds,
}) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 144));
  await tester.pump(const Duration(milliseconds: 54));
  final early = cardGeometry(tester).reveal as double;
  expectCardBlur(tester);
  checkBounds?.call();
  await frame(tester, key, '$name-reveal-054ms');
  await tester.pump(const Duration(milliseconds: 54));
  final middle = cardGeometry(tester).reveal as double;
  expectCardBlur(tester);
  checkBounds?.call();
  await frame(tester, key, '$name-reveal-108ms');
  expect(early, greaterThan(0));
  expect(middle, greaterThan(early));
  expect(middle, lessThan(1));
  await tester.pumpAndSettle();
  expect(cardGeometry(tester).reveal, 1);
  expectCardBlur(tester);
  checkBounds?.call();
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

Future<void> expectDestructiveContrast(
  WidgetTester tester,
  img.Image raster,
  String scene,
) async {
  final command = find.widgetWithText(TextButton, '删除');
  final label = find.descendant(of: command, matching: find.text('删除'));
  final labelGlyph = tester.widget<RichText>(
    find.descendant(of: label, matching: find.byType(RichText)).first,
  );
  final icon = find.descendant(of: command, matching: find.byType(Icon));
  final iconGlyph = tester.widget<RichText>(
    find.descendant(of: icon, matching: find.byType(RichText)).first,
  );
  final row = tester.getRect(command);
  final point = Offset(row.right - 18, row.center.dy);
  final channels = rgb(raster, point);
  final background = Color.fromARGB(
    255,
    channels[0].toInt(),
    channels[1].toInt(),
    channels[2].toInt(),
  );
  final evidence = <String, Object>{
    'samplePoint': '$point',
    'backgroundRgb': channels,
  };
  for (final entry in [
    ('label', labelGlyph.text.style!.color!),
    ('icon', iconGlyph.text.style!.color!),
  ]) {
    expect(
      entry.$2,
      Theme.of(tester.element(command)).brightness == Brightness.dark
          ? noteDestructiveColor
          : noteDestructiveLightColor,
    );
    final a = background.computeLuminance(), b = entry.$2.computeLuminance();
    final contrast = ((a > b ? a : b) + .05) / ((a > b ? b : a) + .05);
    expect(
      contrast,
      greaterThanOrEqualTo(4.5),
      reason:
          'actual delete ${entry.$1} must remain readable over rendered glass in $scene',
    );
    evidence[entry.$1] = {
      'foreground': entry.$2.toARGB32(),
      'contrast': contrast,
    };
  }
  await record(tester, '$scene-destructive-contrast', evidence);
}

void main() {
  testWidgets('supplementary narrow real menu respects nonzero safe area', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    addTearDown(tester.view.reset);
    await loadMenuFonts(tester);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('安全区材质');
    final root = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: LibraryScreen(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final wallpaper = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image.runtimeType.toString() == '_StillImage',
    );
    for (var i = 0; i < 100 && wallpaper.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(wallpaper, findsOneWidget);
    Object? wallpaperError;
    await tester.runAsync(
      () => precacheImage(
        tester.widget<Image>(wallpaper).image,
        tester.element(wallpaper),
        onError: (error, _) => wallpaperError = error,
      ),
    );
    expect(wallpaperError, isNull);
    await tester.pumpAndSettle();
    final cardFinder = find.byKey(ValueKey('note-card-${note.id}'));
    final cardBefore = tester.getRect(cardFinder);
    final dynamic libraryState = tester.state(find.byType(LibraryScreen));
    expect(libraryState.grid, isTrue);
    await frame(tester, root, 'supplementary-safe-area-before');
    await tester.tap(
      cardFinder,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    final safe = const Rect.fromLTRB(0, 24, 390, 880);
    await menuFrames(
      tester,
      root,
      'supplementary-safe-area',
      checkBounds: () {
        final geometry = cardGeometry(tester);
        final envelope = (geometry.card as Rect).expandToInclude(
          geometry.menu as Rect,
        );
        expect(safe.inflate(.5).contains(envelope.topLeft), isTrue);
        expect(safe.inflate(.5).contains(envelope.bottomRight), isTrue);
      },
    );
    final raster = await frame(tester, root, 'supplementary-safe-area-stable');
    await expectDestructiveContrast(tester, raster, 'supplementary-safe-area');
    final geometry = cardGeometry(tester);
    final card = geometry.card as Rect;
    final menu = geometry.menu as Rect;
    final outlineBounds = card.expandToInclude(menu);
    expect(safe.inflate(.5).contains(outlineBounds.topLeft), isTrue);
    expect(safe.inflate(.5).contains(outlineBounds.bottomRight), isTrue);
    final commandBounds = <String, String>{};
    for (final label in [
      '重命名',
      '复制',
      '移动',
      '收藏',
      '置顶',
      '导出 PDF / 图片',
      '导出可编辑笔记',
      '删除',
    ]) {
      final command = find.widgetWithText(TextButton, label);
      expect(command.hitTestable(), findsOneWidget);
      final rect = tester.getRect(command);
      expect(safe.inflate(.5).contains(rect.topLeft), isTrue);
      expect(safe.inflate(.5).contains(rect.bottomRight), isTrue);
      commandBounds[label] = '$rect';
    }
    final command = find.widgetWithText(TextButton, '收藏');
    expect(MediaQuery.textScalerOf(tester.element(command)).scale(10), 16);
    await record(tester, 'supplementary-safe-area-bounds', {
      'safe': '$safe',
      'contourBounds': '$outlineBounds',
      'commands': commandBounds,
    });
    await tester.tap(command);
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.favorite, isTrue);
    expect(find.widgetWithText(TextButton, '重命名'), findsNothing);
    expect(find.byKey(const ValueKey('card-menu-live-source')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ClipPath &&
            widget.clipper.runtimeType.toString() == '_CardMenuClip',
      ),
      findsNothing,
    );
    final cardAfter = tester.getRect(cardFinder);
    expect(
      cardAfter,
      cardBefore,
      reason: 'closing the overlay restores the same centered grid card bounds',
    );
    expect(libraryState.grid, isTrue);
    await record(tester, 'supplementary-safe-area-grid-restoration', {
      'before': '$cardBefore',
      'menuSource': '$card',
      'after': '$cardAfter',
      'gridBefore': true,
      'gridAfter': libraryState.grid as bool,
      'overlayRemoved': true,
      'wallpaperPrecached': true,
    });
    await frame(tester, root, 'supplementary-safe-area-action-complete');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });

  testWidgets(
    'supplementary presence reversal keeps live filter and pixels continuous',
    (tester) async {
      tester.view.physicalSize = const Size(600, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = GlobalKey(), glass = GlobalKey();
      var visible = true;
      late StateSetter update;
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  const Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: ColoredBox(color: Colors.black)),
                      Expanded(child: ColoredBox(color: Colors.white)),
                    ],
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    top: 120,
                    height: 160,
                    child: StatefulBuilder(
                      builder: (_, setState) {
                        update = setState;
                        return NotePresence(
                          visible: visible,
                          child: NoteGlassSurface(
                            key: glass,
                            radius: 8,
                            borderColor: Colors.transparent,
                            child: const SizedBox.expand(),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final samples = <Map<String, Object>>[];
      Future<(double, List<double>, List<double>)> capture(String stage) async {
        final motion = NoteMotionInteraction.motionOf(
          tester.element(find.byKey(glass)),
        )!;
        final progress = motion.value;
        final filter = tester.widget<BackdropFilter>(
          find.descendant(
            of: find.byKey(glass),
            matching: find.byType(BackdropFilter),
          ),
        );
        expect(
          filter.filter,
          NoteGlassSurface.filterFor(progress, brightness: Brightness.light),
        );
        expect(filter.enabled, progress > 0);
        final raster = await frame(
          tester,
          root,
          'supplementary-reversal-$stage',
        );
        final black = rgb(raster, const Offset(100, 200));
        final white = rgb(raster, const Offset(500, 200));
        expect(rgb(raster, const Offset(100, 80)), [0.0, 0.0, 0.0]);
        expect(rgb(raster, const Offset(500, 80)), [255.0, 255.0, 255.0]);
        samples.add({
          'stage': stage,
          'progress': progress,
          'sigma': 30 * progress,
          'black': black,
          'white': white,
        });
        return (progress, black, white);
      }

      void continuous(
        (double, List<double>, List<double>) before,
        (double, List<double>, List<double>) after,
      ) {
        expect(after.$1, closeTo(before.$1, .000001));
        expect(difference(after.$2, before.$2), lessThanOrEqualTo(1));
        expect(difference(after.$3, before.$3), lessThanOrEqualTo(1));
      }

      var previous = await capture('stable');
      update(() => visible = false);
      await tester.pump();
      for (var i = 1; i <= 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final next = await capture('exit-${i * 16}ms');
        expect(next.$1, lessThan(previous.$1));
        expect(next.$2.first, lessThanOrEqualTo(previous.$2.first));
        expect(next.$3.first, greaterThanOrEqualTo(previous.$3.first));
        previous = next;
      }
      expect(previous.$1, inExclusiveRange(0, 1));
      update(() => visible = true);
      await tester.pump();
      continuous(previous, await capture('reverse-to-enter-0ms'));
      for (var i = 1; i <= 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final next = await capture('return-${i * 16}ms');
        expect(next.$1, greaterThan(previous.$1));
        expect(next.$2.first, greaterThanOrEqualTo(previous.$2.first));
        expect(next.$3.first, lessThanOrEqualTo(previous.$3.first));
        previous = next;
      }
      expect(previous.$1, inExclusiveRange(0, 1));
      update(() => visible = false);
      await tester.pump();
      continuous(previous, await capture('reverse-to-exit-0ms'));
      for (var i = 1; i <= 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final next = await capture('second-exit-${i * 16}ms');
        expect(next.$1, lessThan(previous.$1));
        expect(next.$2.first, lessThanOrEqualTo(previous.$2.first));
        expect(next.$3.first, greaterThanOrEqualTo(previous.$3.first));
        previous = next;
      }
      await tester.pumpAndSettle();
      expect(find.byKey(glass), findsNothing);
      final dismissed = await frame(
        tester,
        root,
        'supplementary-reversal-dismissed',
      );
      expect(rgb(dismissed, const Offset(100, 200)), [0.0, 0.0, 0.0]);
      expect(rgb(dismissed, const Offset(500, 200)), [255.0, 255.0, 255.0]);
      await record(tester, 'supplementary-reversal-frames', samples);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'actual backdrop converges toward paired theme tones dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadMenuFonts(tester);
        final capture = GlobalKey();
        final colors = <Color>[
          Colors.black,
          Colors.white,
          const Color(0xff808080),
          const Color(0xff547caa),
          const Color(0xffbc9176),
        ];
        final picture = await tester.runAsync(() async {
          final bytes = await rootBundle.load(
            'assets/branding/winter-window.jpg',
          );
          final codec = await ui.instantiateImageCodec(
            bytes.buffer.asUint8List(),
          );
          final decoded = await codec.getNextFrame();
          codec.dispose();
          return decoded.image;
        });
        addTearDown(picture!.dispose);
        final results = <String, Object>{};
        for (final progress in [0.0, .25, .5, .75, 1.0]) {
          await tester.pumpWidget(
            RepaintBoundary(
              key: capture,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(
                  dark ? Brightness.dark : Brightness.light,
                ),
                home: Scaffold(
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final color in colors)
                            Expanded(child: ColoredBox(color: color)),
                          Expanded(
                            child: RawImage(image: picture, fit: BoxFit.cover),
                          ),
                        ],
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 210,
                        height: 180,
                        child: NoteGlassSurface(
                          reveal: progress,
                          radius: 0,
                          borderColor: Colors.transparent,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final raster = await frame(
            tester,
            capture,
            'partition-${dark ? 'dark' : 'light'}-$progress',
          );
          final samples = [
            for (var i = 0; i < colors.length; i++)
              rgb(raster, Offset(100.0 + i * 200, 300)),
          ];
          results['$progress'] = samples;
          for (var i = 0; i < colors.length; i++) {
            final mapped = NoteGlassSurface.toneMappedColor(
              colors[i],
              progress: progress,
              brightness: dark ? Brightness.dark : Brightness.light,
            );
            expect(
              NoteGlassSurface.backgroundOf(
                tester.element(find.byType(NoteGlassSurface)),
              ),
              Colors.transparent,
            );
            for (var channel = 0; channel < 3; channel++) {
              final expected = [mapped.r, mapped.g, mapped.b][channel] * 255;
              expect(
                samples[i][channel],
                closeTo(expected, 3),
                reason:
                    'actual filter must match its numerical foreground predictor; region=$i progress=$progress channel=$channel',
              );
            }
          }
          final black = samples[0][0], white = samples[1][0];
          if (progress > 0) {
            expect(black, greaterThan(0));
            expect(white, lessThan(255));
            expect(black, lessThan(samples[2][0]));
            expect(white, greaterThan(samples[2][0]));
            // The neutral offset cancels between the two swatches. At full
            // compression the mean separation is 59 * .24 = 14.16 levels.
            final gain = 1 - .76 * progress;
            final cool = colors[3], warm = colors[4];
            final delta = [cool.r - warm.r, cool.g - warm.g, cool.b - warm.b];
            for (var channel = 0; channel < 3; channel++) {
              expect(
                samples[3][channel] - samples[4][channel],
                closeTo(delta[channel] * 255 * gain, 1),
                reason: 'backdrop hue at progress=$progress channel=$channel',
              );
            }
          }
          // The pixels outside the glass contour remain unmodified.
          expect(rgb(raster, const Offset(100, 100)), [0.0, 0.0, 0.0]);
          expect(rgb(raster, const Offset(300, 100)), [255.0, 255.0, 255.0]);
          expect(tester.takeException(), isNull);
        }
        await record(
          tester,
          'partition-${dark ? 'dark' : 'light'}-raw-pixels',
          results,
        );
        await tester.runAsync(
          () =>
              File('$output/partition-${dark ? 'dark' : 'light'}-pixels.json')
                  .writeAsString(jsonEncode(results)),
        );
      },
    );
  }

  for (final scene in [
    ('light', false, 1180.0, 1.0),
    ('dark', true, 1180.0, 1.0),
    ('phone-large-dark', true, 390.0, 1.6),
    ('phone-large-light', false, 390.0, 1.6),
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
      await expectDestructiveContrast(tester, after, 'library-${scene.$1}');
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      await frame(tester, root, 'library-${scene.$1}-exit-middle');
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
      name: 'editor-phone-large-light',
      label: 'narrow light editor with large dark text',
    ),
    (
      darkPaper: true,
      darkApp: true,
      name: 'editor-phone-large-dark',
      label: 'narrow dark editor with large light text',
    ),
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
      final narrow = scene.name.contains('phone');
      tester.view.physicalSize = Size(narrow ? 390 : 1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.6 : 1;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
          child: MediaQuery(
            data: MediaQueryData(
              size: tester.view.physicalSize,
              textScaler: TextScaler.linear(narrow ? 1.6 : 1),
            ),
            child: NotesApp(repository: repo),
          ),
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
      expect(
        MediaQuery.textScalerOf(tester.element(field)).scale(10),
        narrow ? 16 : 10,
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
      final stable = await frame(tester, root, '$name-properties-stable');
      final title = tester.getRect(find.text('插入文字'));
      final samplePoint = Offset(title.left + 8, title.bottom + 5);
      final backgroundRgb = rgb(stable, samplePoint);
      final renderedBackground = Color.fromARGB(
        255,
        backgroundRgb[0].toInt(),
        backgroundRgb[1].toInt(),
        backgroundRgb[2].toInt(),
      );
      final backgroundLuminance = renderedBackground.computeLuminance();
      final foregroundLuminance = expectedForeground.computeLuminance();
      final contrast =
          ((backgroundLuminance > foregroundLuminance
                  ? backgroundLuminance
                  : foregroundLuminance) +
              .05) /
          ((backgroundLuminance > foregroundLuminance
                  ? foregroundLuminance
                  : backgroundLuminance) +
              .05);
      expect(
        contrast,
        greaterThanOrEqualTo(4.5),
        reason: 'actual rendered glass must keep body text readable',
      );
      await record(tester, '$name-rendered-contrast', {
        'point': '$samplePoint',
        'backgroundRgb': backgroundRgb,
        'foreground': expectedForeground.toARGB32(),
        'contrast': contrast,
      });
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      await frame(tester, root, '$name-font-exit-middle');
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
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await frame(tester, root, '$name-settings-exit-middle');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await repo.close();
    });
  }
}

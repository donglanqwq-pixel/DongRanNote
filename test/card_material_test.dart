import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_snapshots_dialog.dart';

import 'support/font_fixtures.dart';
import 'support/library_actions.dart';

const _output = 'artifacts/reports/verification/library-card-no-overflow-20261125';

Future<img.Image> _pixels(
  WidgetTester tester,
  GlobalKey key,
) async => (await tester.runAsync(() async {
  final image =
      await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
          .toImage();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: bytes!.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
  } finally {
    image.dispose();
  }
}))!;

dynamic _layout(WidgetTester tester) =>
    (tester
                .widgetList<ClipPath>(find.byType(ClipPath))
                .firstWhere(
                  (widget) =>
                      widget.clipper.runtimeType.toString() == '_CardMenuClip',
                )
                .clipper
            as dynamic)
        .layout;

Rect _paintBounds(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

List<int> _rgb(img.Image image, Offset point) {
  final pixel = image.getPixel(point.dx.round(), point.dy.round());
  return [pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

Future<void> _preview(
  WidgetTester tester,
  GlobalKey capture,
  String name,
) async {
  final raster = await _pixels(tester, capture);
  await tester.runAsync(
    () =>
        File('$_output/$name.jpg')
            .writeAsBytes(img.encodeJpg(raster, quality: 90)),
  );
}

Future<List<int>> _checkMaterial(
  WidgetTester tester,
  GlobalKey capture,
  String name,
  Size sourceSize,
) async {
  final dynamic layout = _layout(tester);
  final Rect card = layout.card;
  final Rect menu = layout.menu;
  expect(card.width, closeTo(sourceSize.width * 1.2, .01));
  expect(card.height, closeTo(sourceSize.height * 1.2, .01));
  final live = _paintBounds(
    tester,
    find.byKey(const ValueKey('card-menu-live-source')),
  );
  for (final delta in [
    live.left - card.left,
    live.top - card.top,
    live.right - card.right,
    live.bottom - card.bottom,
  ]) {
    expect(
      delta,
      closeTo(0, .01),
      reason: 'real source follows lifted geometry',
    );
  }
  expect(find.byKey(const ValueKey('card-menu-items')), findsOneWidget);
  expect(layout.corner as double, closeTo(9.6, .01));
  final bool horizontal = layout.horizontal;
  final Offset neck = horizontal
      ? Offset(
          menu.center.dx > card.center.dx
              ? (card.right + menu.left) / 2
              : (menu.right + card.left) / 2,
          card.center.dy.clamp(menu.top + 12, menu.bottom - 12),
        )
      : Offset(
          card.center.dx.clamp(menu.left + 12, menu.right - 12),
          menu.center.dy > card.center.dy
              ? (card.bottom + menu.top) / 2
              : (menu.bottom + card.top) / 2,
        );
  // Insets avoid outline antialiasing, menu labels, source paper and controls.
  final points = <String, Offset>{
    'source': Offset(card.left + 8, card.center.dy),
    'neck': neck,
    'menu': Offset(menu.left + 8, menu.top + 14),
  };
  final raster = await _pixels(tester, capture);
  final colors = points.map(
    (label, point) => MapEntry(label, _rgb(raster, point)),
  );
  for (final color in colors.values) {
    for (var channel = 0; channel < 3; channel++) {
      expect(
        color[channel],
        closeTo(colors['neck']![channel], 1),
        reason: '$name same flat backdrop: $points / $colors',
      );
    }
  }
  final Path path = layout.path;
  final contours = path.computeMetrics().toList();
  expect(contours, hasLength(1), reason: 'one connected outline');
  expect(contours.single.isClosed, isTrue, reason: 'outline remains closed');
  expect(path.contains(card.center), isTrue);
  expect(path.contains(neck), isTrue);
  expect(
    path.contains(
      neck + (horizontal ? const Offset(0, 23) : const Offset(23, 0)),
    ),
    isTrue,
    reason: 'large-card connection spans at least one 48px command row',
  );
  expect(
    path.contains(
      neck - (horizontal ? const Offset(0, 23) : const Offset(23, 0)),
    ),
    isTrue,
  );
  expect(path.contains(menu.center), isTrue);
  expect(
    path.contains(card.topLeft),
    isFalse,
    reason: 'source rounded corner retained',
  );
  expect(
    path.contains(menu.topRight),
    isFalse,
    reason: 'menu rounded corner retained',
  );
  await tester.runAsync(() async {
    await Directory(_output).create(recursive: true);
    await File('$_output/$name.jpg')
        .writeAsBytes(img.encodeJpg(raster, quality: 90));
    await File('$_output/pixels.txt').writeAsString(
      '$name card=$card menu=$menu points=$points RGB=$colors\n',
      mode: FileMode.append,
    );
  });
  return colors['source']!;
}

int _colorCount(
  img.Image raster,
  Rect rect,
  List<int> rgb, {
  int tolerance = 2,
}) {
  var count = 0;
  for (var y = rect.top.ceil(); y < rect.bottom.floor(); y++) {
    for (var x = rect.left.ceil(); x < rect.right.floor(); x++) {
      final pixel = raster.getPixel(x, y);
      if ((pixel.r - rgb[0]).abs() <= tolerance &&
          (pixel.g - rgb[1]).abs() <= tolerance &&
          (pixel.b - rgb[2]).abs() <= tolerance) {
        count++;
      }
    }
  }
  return count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Directory(_output).create(recursive: true);
    await File('$_output/pixels.txt')
        .writeAsString('Raw RGBA samples; JPEG is preview only.\n');
    for (final font in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(font.key)..addFont(loadFontFixture(font.value))).load();
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'real library normal and selected source share menu material $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.setLibraryBackground(null);
        final bitmap = img.Image(width: 12, height: 12);
        img.fill(bitmap, color: img.ColorRgb8(200, 120, 60));
        final asset = await repo.putAsset(
          Uint8List.fromList(img.encodePng(bitmap)),
          filename: 'cover.png',
          mimeType: 'image/png',
        );
        await repo.saveNotebook(
          Notebook(
            id: 'material',
            title: '暖纸封面',
            pages: [
              NotePage(
                id: 'paper',
                width: 120,
                height: 180,
                background: const PageBackground(color: 0xffe6cc99),
                objects: [
                  NoteObject(
                    id: 'cover',
                    type: ObjectType.image,
                    assetId: asset.id,
                    position: const Offset(25, 45),
                    width: 70,
                    height: 70,
                  ),
                ],
              ),
            ],
          ),
        );
        final capture = GlobalKey();
        final visible = ValueNotifier(true);
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: ColoredBox(
                color: const Color(0xff8090a0),
                child: ValueListenableBuilder<bool>(
                  valueListenable: visible,
                  builder: (_, value, child) =>
                      Opacity(opacity: value ? 1 : 0, child: child),
                  child: LibraryScreen(repository: repo),
                ),
              ),
            ),
          ),
        );
        final thumbnail = find.byKey(const ValueKey('thumbnail-paper'));
        for (
          var frame = 0;
          frame < 200 && thumbnail.evaluate().isEmpty;
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pumpAndSettle();
        expect(thumbnail, findsOneWidget);
        final card = find.byKey(const ValueKey('note-card-material'));
        final sourceSize = tester.getSize(card);
        final original = await _pixels(tester, capture);
        expect(
          _colorCount(original, tester.getRect(card), [230, 204, 153]),
          greaterThan(500),
        );
        expect(
          _colorCount(original, tester.getRect(card), [200, 120, 60]),
          greaterThan(200),
        );
        List<int>? normal;
        for (final selected in [false, true]) {
          if (selected) {
            await tester.tap(find.text('选择'));
            await tester.pumpAndSettle();
            await tester.tap(
              find.descendant(of: card, matching: find.byType(Checkbox)),
            );
            await tester.pumpAndSettle();
          }
          final resting = tester.widget<Card>(card).color;
          final darkCard = brightness == Brightness.dark;
          expect(
            resting,
            selected
                ? (darkCard
                      ? const Color(0x2effffff)
                      : const Color(0xeaffffff))
                : (darkCard
                      ? const Color(0x16ffffff)
                      : const Color(0xb8ffffff)),
          );
          await openLibraryCardMenu(tester, card);
          final name =
              'library-${brightness.name}-${selected ? 'selected' : 'normal'}';
          await _preview(tester, capture, '$name-actual');
          visible.value = false;
          await tester.pumpAndSettle();
          final color = await _checkMaterial(tester, capture, name, sourceSize);
          if (normal != null) {
            expect(
              color,
              normal,
              reason: 'selection tint must not be baked into lifted source',
            );
          }
          normal = color;
          final Rect lifted = _layout(tester).card;
          final raster = await _pixels(tester, capture);
          expect(
            _colorCount(raster, lifted, [230, 204, 153]),
            greaterThan(700),
            reason: 'non-white paper retained',
          );
          expect(
            _colorCount(raster, lifted, [200, 120, 60]),
            greaterThan(280),
            reason: 'decoded cover retains original RGB',
          );
          expect(
            _colorCount(
              raster,
              Rect.fromLTRB(
                lifted.left,
                lifted.bottom - 60,
                lifted.right,
                lifted.bottom,
              ),
              brightness == Brightness.dark
                  ? const [244, 246, 250]
                  : const [23, 27, 35],
              tolerance: 18,
            ),
            greaterThan(10),
            reason: 'title glyphs retained',
          );
          visible.value = true;
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        visible.dispose();
        await repo.close();
      },
    );
  }

  for (final selected in [false, true]) {
    testWidgets(
      'real snapshot ${selected ? 'selected' : 'normal'} source shares menu material',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var now = DateTime.utc(2026, 11, 25);
        final store = await PageBlockStore.open(
          MemoryKeyValueStore(),
          snapshots: AutomaticSnapshotPolicy(
            interval: const Duration(minutes: 15),
          ),
          now: () => now,
        );
        final repo = await LibraryRepository.open(store: store);
        for (var i = 0; i < 2; i++) {
          await repo.saveNotebook(
            Notebook(
              id: 'n',
              title: '历史材质',
              pages: [NotePage(id: 'p', label: '历史 $i')],
            ),
          );
          now = now.add(const Duration(minutes: 16));
        }
        final versions = await repo.noteSnapshots('n');
        expect(versions, hasLength(2));
        final version = selected ? versions.first : versions.last;
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(Brightness.light),
              home: Scaffold(
                backgroundColor: const Color(0xff8090a0),
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () =>
                        showAutomaticNoteSnapshots(context, repo, 'n'),
                    child: const Text('打开快照'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开快照'));
        await tester.pumpAndSettle();
        final source = find.byKey(ValueKey('note-snapshot-${version.id}'));
        expect(tester.widget<Semantics>(source).properties.selected, selected);
        final sourceSize = tester.getSize(source);
        final fade = find
            .ancestor(
              of: find.byType(NoteDialog),
              matching: find.byType(FadeTransition),
            )
            .first;
        final opacity = tester.renderObject<RenderAnimatedOpacity>(fade);
        final originalOpacity = opacity.opacity;
        await tester.tap(
          find.descendant(of: source, matching: find.byTooltip('快照操作')),
        );
        await tester.pumpAndSettle();
        await _preview(
          tester,
          capture,
          'snapshot-${selected ? 'selected' : 'normal'}-actual',
        );
        // The live source has moved to the overlay. Remove only the underlying
        // dialog paint so all three samples see the same flat scaffold/barrier.
        opacity.opacity = const AlwaysStoppedAnimation(0);
        await tester.pump();
        await _checkMaterial(
          tester,
          capture,
          'snapshot-${selected ? 'selected' : 'normal'}',
          sourceSize,
        );
        opacity.opacity = originalOpacity;
        await tester.pump();
        await tester.tap(find.text('另存笔记'));
        await tester.pumpAndSettle();
        final copy = repo.notebooks.singleWhere((note) => note.id != 'n');
        expect(copy.pages.single.label, selected ? '历史 1' : '历史 0');
        expect(repo.notebook('n')!.pages.single.label, '历史 1');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
}

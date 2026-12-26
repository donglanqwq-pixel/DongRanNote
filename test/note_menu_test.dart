import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/platform/native_dialogs.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/card_menu.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

dynamic menuGeometry(WidgetTester tester) =>
    (tester
                .widget<ClipPath>(
                  find.byWidgetPredicate(
                    (w) =>
                        w is ClipPath &&
                        w.clipper.runtimeType.toString() == '_CardMenuClip',
                  ),
                )
                .clipper
            as dynamic)
        .layout;

void main() {
  setUpAll(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  Future<void> jpeg(
    WidgetTester tester,
    GlobalKey key,
    String name,
  ) => tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject() as RenderRepaintBoundary)
            .toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final raster = img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: data!.buffer,
        numChannels: 4,
      );
      final file = File(
        'artifacts/reports/verification/library-connector-20261125/$name.jpg',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(raster, quality: 88));
    } finally {
      image.dispose();
    }
  });

  for (final dark in [false, true]) {
    testWidgets(
      'choice labels are centered, including wrapped large text $dark',
      (tester) async {
        tester.view.physicalSize = const Size(240, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.6),
                  padding: const EdgeInsets.only(top: 24, bottom: 20),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topCenter,
                  child: NoteMenuButton<int>(
                    tooltip: '形状选项',
                    icon: const Icon(LucideIcons.triangle),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 1, child: Text('直线')),
                      PopupMenuItem(value: 2, child: Text('三角形')),
                      PopupMenuItem(value: 3, child: Text('较长的选项文字需要换行')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byTooltip('形状选项'));
        await tester.pumpAndSettle();
        for (final label in ['直线', '三角形', '较长的选项文字需要换行']) {
          final text = find.text(label);
          final row = find.widgetWithText(TextButton, label);
          expect(
            tester.getCenter(text).dx,
            closeTo(tester.getCenter(row).dx, .01),
          );
          expect(
            tester.getCenter(text).dy,
            closeTo(tester.getCenter(row).dy, .01),
          );
          expect(
            tester.renderObject<RenderParagraph>(text).textAlign,
            TextAlign.center,
          );
        }
        await jpeg(
          tester,
          capture,
          'centered-choice-${dark ? 'dark' : 'light'}',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('page region connects at edge with no cap over paper $dark', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final capture = GlobalKey();
      const source = Rect.fromLTWH(105, 90, 170, 240);
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fromRect(
                    rect: source,
                    child: const ColoredBox(color: Colors.white),
                  ),
                  Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showNoteCommandMenu<int>(
                        context: context,
                        anchor: source,
                        anchorIsRegion: true,
                        label: '页面操作',
                        entries: const [
                          PopupMenuItem(value: 1, child: Text('新增页面')),
                          PopupMenuItem(
                            value: 2,
                            textStyle: noteDestructiveTextStyle,
                            child: Text('删除当前页'),
                          ),
                        ],
                      ),
                      child: const Text('打开'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final body = tester.getRect(
        find.byKey(const ValueKey('note-command-menu-entries')),
      );
      expect(body.top - source.bottom, 28);
      final clip = tester
          .widget<ClipPath>(find.byType(ClipPath).first)
          .clipper!
          .getClip(const Size(390, 780));
      expect(clip.contains(source.center), isFalse);
      expect(
        clip.contains(Offset(source.center.dx, source.bottom - 4)),
        isFalse,
      );
      expect(
        clip.contains(Offset(source.center.dx, source.bottom + 4)),
        isTrue,
      );
      final outline = tester.widget<CustomPaint>(
        find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.foregroundPainter != null &&
              widget.foregroundPainter.runtimeType.toString() ==
                  '_PopoverOutline',
        ),
      );
      // Inspect what the real painter draws, not merely the layout rectangle.
      final recorder = ui.PictureRecorder();
      outline.foregroundPainter!.paint(Canvas(recorder), const Size(390, 780));
      final picture = recorder.endRecording();
      final image = await tester.runAsync(() => picture.toImage(390, 780));
      final rgba = await tester.runAsync(
        () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      for (var y = source.top.toInt(); y < source.bottom.toInt(); y++) {
        for (var x = source.left.toInt(); x < source.right.toInt(); x++) {
          expect(rgba!.getUint8((y * 390 + x) * 4 + 3), 0);
        }
      }
      image!.dispose();
      picture.dispose();
      await jpeg(tester, capture, 'page-region-${dark ? 'dark' : 'light'}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('destructive menu colors reach nested tiles and disabled rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.dark),
        home: Scaffold(
          body: NoteMenuButton<String>(
            tooltip: '危险操作',
            onSelected: (_) {},
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'remove',
                textStyle: noteDestructiveTextStyle,
                child: ListTile(title: Text('移除背景')),
              ),
              PopupMenuItem(
                value: 'disabled',
                enabled: false,
                textStyle: noteDestructiveTextStyle,
                child: ListTile(title: Text('删除禁用项')),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('危险操作'));
    await tester.pumpAndSettle();
    expect(
      DefaultTextStyle.of(tester.element(find.text('移除背景'))).style.color,
      noteDestructiveColor,
    );
    expect(
      DefaultTextStyle.of(tester.element(find.text('删除禁用项'))).style.color,
      noteDestructiveColor.withValues(alpha: .38),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  Future<void> host(
    WidgetTester tester,
    ValueChanged<String> selected, {
    Size size = const Size(390, 844),
    double scale = 1,
    Brightness brightness = Brightness.light,
    Alignment alignment = Alignment.topRight,
    GlobalKey? boundary,
    int count = 3,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness),
          home: Scaffold(
            body: SafeArea(
              child: Align(
                alignment: alignment,
                child: NoteMenuButton<String>(
                  tooltip: '操作',
                  onSelected: selected,
                  itemBuilder: (_) => [
                    for (var i = 0; i < count; i++)
                      PopupMenuItem(
                        value: 'value-$i',
                        enabled: i != 1,
                        child: Text('菜单项目 $i'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'live source eases in two phases; duplicate selection fires once immediately',
    (tester) async {
      final selected = <String>[];
      await host(tester, selected.add);
      final source = tester.getRect(find.byType(NoteCardMenuAnchor));
      final origin = ModalRoute.of(tester.element(find.byTooltip('操作')));
      await tester.tap(find.byTooltip('操作'));
      await tester.pump();
      await tester.pump();
      expect(origin!.isCurrent, true);
      expect(
        ModalRoute.of(tester.element(find.text('菜单项目 0'))),
        isNot(isA<PopupRoute>()),
      );
      await tester.pump(const Duration(milliseconds: 36));
      expect(
        (menuGeometry(tester).card as Rect).width,
        closeTo(
          source.width * (1 + .2 * Curves.easeInOutCubic.transform(.25)),
          .1,
        ),
      );
      await tester.pump(const Duration(milliseconds: 36));
      expect(
        (menuGeometry(tester).card as Rect).width,
        closeTo(
          source.width * (1 + .2 * Curves.easeInOutCubic.transform(.5)),
          .1,
        ),
      );
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(
        focused?.findAncestorWidgetOfExactType<TextButton>(),
        isNot(
          same(
            tester.widget<TextButton>(
              find.widgetWithText(TextButton, '菜单项目 0'),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 72));
      expect(
        (menuGeometry(tester).card as Rect).width,
        closeTo(source.width * 1.2, .1),
      );
      await tester.pump(const Duration(milliseconds: 216));
      await tester.pumpAndSettle();
      final readyFocus = FocusManager.instance.primaryFocus?.context;
      expect(
        readyFocus?.findAncestorWidgetOfExactType<TextButton>(),
        isNot(
          same(
            tester.widget<TextButton>(
              find.widgetWithText(TextButton, '菜单项目 0'),
            ),
          ),
        ),
      );
      final button = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '菜单项目 0'),
      );
      button.onPressed!();
      button.onPressed!();
      await tester.pump();
      expect(selected, [
        'value-0',
      ], reason: 'selection does not wait for the 280ms exit');
      expect(find.text('菜单项目 0'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 279));
      expect(selected, ['value-0']);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump();
      expect(find.text('菜单项目 0'), findsNothing);
    },
  );

  testWidgets(
    'keyboard skips disabled entries, Enter selects and Escape cancels',
    (tester) async {
      final selected = <String>[];
      await host(tester, selected.add);
      await tester.tap(find.byTooltip('操作'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '菜单项目 1'))
            .onPressed,
        isNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, ['value-2']);
      await tester.tap(find.byTooltip('操作'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('菜单项目 0'), findsNothing);
      expect(selected.length, 1);
    },
  );

  testWidgets('repeated Escape during close cannot pop parent route', (
    tester,
  ) async {
    await host(tester, (_) {});
    final context = tester.element(find.byType(NoteMenuButton<String>));
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: NoteMenuButton<String>(
            tooltip: 'nested-menu',
            onSelected: (_) {},
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'a', child: Text('nested-action')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('nested-menu'));
    await tester.pumpAndSettle();
    final anchor = tester.state<NoteCardMenuAnchorState>(
      find.byType(NoteCardMenuAnchor),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    // Also exercise an already queued dismissal during the outgoing animation.
    anchor.dismiss();
    await tester.pumpAndSettle();
    expect(find.byTooltip('nested-menu'), findsOneWidget);
    expect(find.text('nested-action'), findsNothing);
  });

  testWidgets('outside tap and back cancel with full entrance and exit', (
    tester,
  ) async {
    final selected = <String>[];
    await host(tester, selected.add);
    final barriers = find.byType(ModalBarrier).evaluate().length;
    await tester.tap(find.byTooltip('操作'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('card-menu-live-source')), findsOneWidget);
    expect(find.byType(ModalBarrier), findsNWidgets(barriers));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 700));
    await tester.pumpAndSettle();
    expect(find.text('菜单项目 0'), findsNothing);
    await tester.tap(find.byTooltip('操作'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(find.text('菜单项目 0'), findsNothing);
  });

  testWidgets('live menu rejects activation after caller is covered', (
    tester,
  ) async {
    final selected = <String>[];
    await host(tester, selected.add);
    final caller = tester.element(find.byType(NoteMenuButton<String>));
    await tester.tap(find.byTooltip('操作'));
    await tester.pumpAndSettle();
    final activate = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '菜单项目 0'))
        .onPressed!;
    Navigator.of(caller).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('cover')),
      ),
    );
    await tester.pumpAndSettle();
    activate();
    await tester.pumpAndSettle();
    expect(caller.mounted, isTrue);
    expect(selected, isEmpty);
    expect(find.text('cover'), findsOneWidget);
  });

  testWidgets('command menus share glass and selection across platforms', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      NativeDialogs.channel,
      (_) async => fail('command menu must use shared Flutter surface'),
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(NativeDialogs.channel, null),
    );
    final selected = <String>[];
    await host(tester, selected.add);
    await tester.tap(find.byTooltip('操作'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    final glass = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    expect(
      glass.filter,
      NoteGlassSurface.filterFor(
        1,
        brightness: Theme.of(tester.element(find.byType(BackdropFilter)))
            .brightness,
      ),
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is ClipPath &&
            w.clipper.runtimeType.toString() == '_CardMenuClip',
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '菜单项目 1'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('菜单项目 2'));
    await tester.pumpAndSettle();
    expect(selected, ['value-2']);
    expect(find.byType(BackdropFilter), findsNothing);
  }, variant: TargetPlatformVariant.all());

  for (final brightness in Brightness.values) {
    for (final size in [const Size(320, 640), const Size(1100, 850)]) {
      testWidgets('anchored menu $brightness $size large text fits and scrolls', (
        tester,
      ) async {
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
        final selected = <String>[];
        final boundary = GlobalKey();
        await host(
          tester,
          selected.add,
          size: size,
          scale: 1.6,
          brightness: brightness,
          alignment: Alignment.bottomRight,
          boundary: boundary,
          count: 16,
        );
        await tester.tap(find.byTooltip('操作'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(find.widgetWithText(TextButton, '菜单项目 0'));
        final second = tester.getRect(
          find.widgetWithText(TextButton, '菜单项目 1'),
        );
        expect(second.top, rect.bottom);
        expect(second.left, rect.left);
        expect(second.right, rect.right);
        expect(rect.left, greaterThanOrEqualTo(8));
        expect(rect.right, lessThanOrEqualTo(size.width - 8));
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/donglan/command-menu-${brightness.name}-${size.width.toInt()}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        await tester.ensureVisible(find.text('菜单项目 15'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('菜单项目 15'));
        await tester.pumpAndSettle();
        expect(selected, ['value-15']);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

import 'support/font_fixtures.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/appearance_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/settings_screen.dart';

class DelayedStore extends MemoryKeyValueStore {
  Completer<void>? gate;
  int active = 0;
  int maxActive = 0;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    active++;
    if (active > maxActive) maxActive = active;
    try {
      await gate?.future;
      await super.commit(writes, deletes: deletes);
    } finally {
      active--;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<LibraryRepository> open(
    WidgetTester tester,
    MemoryKeyValueStore store,
  ) async {
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: SettingsScreen(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('主题色'));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets(
    'presets apply immediately, reopen persists, default is immediate',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await open(tester, store);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('保存主题'), findsNothing);
      expect(find.text('取消'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(AppearanceDialog),
          matching: find.byType(Slider),
        ),
        findsNWidgets(3),
      );
      for (final name in ['暮石', '银灰', '海蓝', '薄暮紫', '暖玫瑰', '炉边铜']) {
        final rect = tester.getRect(find.byKey(ValueKey('theme-preset-$name')));
        expect(rect.width, closeTo(rect.height, 0.001));
        expect(rect.width, greaterThanOrEqualTo(44));
      }
      await tester.tap(find.byKey(const ValueKey('theme-preset-暖玫瑰')));
      await tester.pumpAndSettle();
      expect(repo.settings['themeColor'], '#AE4058');
      expect(find.byType(AppearanceDialog), findsOneWidget);
      await tester.tap(find.byTooltip('关闭主题配色'));
      await tester.pumpAndSettle();
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings['themeColor'], '#AE4058');
      await tester.tap(find.byTooltip('主题色'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('恢复默认'));
      await tester.pumpAndSettle();
      expect(repo.settings['themeColor'], '#59545E');
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceDialog), findsNothing);
    },
  );

  testWidgets('HSL green is blocked and other HSL values persist', (
    tester,
  ) async {
    final repo = await open(tester, MemoryKeyValueStore());
    await tester.tap(find.byKey(const ValueKey('theme-preset-暖玫瑰')));
    await tester.pumpAndSettle();
    tester.widget<Slider>(find.byKey(const ValueKey('theme-H'))).onChanged!(
      120,
    );
    await tester.pumpAndSettle();
    expect(find.text('主题色不允许使用绿色'), findsOneWidget);
    expect(repo.settings['themeColor'], '#AE4058');
    tester.widget<Slider>(find.byKey(const ValueKey('theme-H'))).onChanged!(
      240,
    );
    await tester.pumpAndSettle();
    expect(
      isForbiddenThemeGreen(parseThemeSeed(repo.settings['themeColor'])),
      false,
    );
    expect(repo.settings['themeColor'], isNot('#AE4058'));
  });

  testWidgets('HSL drag previews locally and commits once on release', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await open(tester, store);
    await tester.tap(find.byKey(const ValueKey('theme-preset-海蓝')));
    await tester.pumpAndSettle();
    final initial = repo.settings['themeColor'];
    final commits = store.commitCount;
    var notifications = 0;
    repo.preferences.addListener(() => notifications++);
    final hue = find.byKey(const ValueKey('theme-H'));
    tester.widget<Slider>(hue).onChangeStart!(240);
    for (final value in [250.0, 260.0, 270.0, 280.0]) {
      tester.widget<Slider>(hue).onChanged!(value);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.widget<Slider>(hue).value, value);
      expect(repo.settings['themeColor'], initial);
      expect(store.commitCount, commits);
      expect(notifications, 0);
    }
    tester.widget<Slider>(hue).onChangeEnd!(280);
    await tester.pumpAndSettle();
    expect(store.commitCount - commits, 1);
    expect(notifications, 1);
    expect(
      HSLColor.fromColor(parseThemeSeed(repo.settings['themeColor'])).hue,
      closeTo(280, 1),
    );
    await tester.tap(find.byTooltip('关闭主题配色'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('entry and dismissal retain their transition', (tester) async {
    await open(tester, MemoryKeyValueStore());
    await tester.tap(find.byTooltip('关闭主题配色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(AppearanceDialog), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsNothing);
    await tester.tap(find.byTooltip('主题色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(AppearanceDialog), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final axis in ['H', 'S', 'L']) {
    testWidgets('$axis pointer stays local until pointer up', (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await open(tester, store);
      await tester.tap(find.byKey(const ValueKey('theme-preset-海蓝')));
      await tester.pumpAndSettle();
      final initial = repo.settings['themeColor'];
      final commits = store.commitCount;
      final slider = find.byKey(ValueKey('theme-$axis'));
      final rect = tester.getRect(slider);
      final gesture = await tester.startGesture(rect.center);
      await gesture.moveTo(Offset(rect.right - 24, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 600));
      expect(repo.settings['themeColor'], initial);
      expect(store.commitCount, commits);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(repo.settings['themeColor'], isNot(initial));
      expect(store.commitCount - commits, 1);
      await tester.tap(find.byTooltip('关闭主题配色'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  testWidgets('failed commit remains retryable and close does not discard it', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await open(tester, store);
    store.failNextCommit = true;
    await tester.tap(find.byKey(const ValueKey('theme-preset-薄暮紫')));
    await tester.pumpAndSettle();
    expect(find.text('保存失败，请重试'), findsOneWidget);
    store.failNextCommit = true;
    await tester.tap(find.byTooltip('关闭主题配色'));
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('重试保存主题'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重试保存主题'));
    await tester.pumpAndSettle();
    expect(repo.settings['themeColor'], '#7957A6');
    await tester.ensureVisible(find.byTooltip('关闭主题配色'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭主题配色'));
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsNothing);
  });

  testWidgets('drag writes serialize, coalesce latest, and close waits', (
    tester,
  ) async {
    final store = DelayedStore();
    final repo = await open(tester, store);
    final start = store.commitCount;
    store.gate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('theme-preset-海蓝')));
    await tester.pump();
    for (final v in [250.0, 260.0, 270.0, 280.0]) {
      tester.widget<Slider>(find.byKey(const ValueKey('theme-H'))).onChanged!(
        v,
      );
      await tester.pump();
    }
    final slider = tester.widget<Slider>(find.byKey(const ValueKey('theme-H')));
    expect(slider.value, 280);
    await tester.tap(find.byTooltip('关闭主题配色'));
    await tester.pump();
    expect(find.byType(AppearanceDialog), findsOneWidget);
    store.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsNothing);
    expect(store.maxActive, 1);
    expect(store.commitCount - start, 2);
    expect(
      HSLColor.fromColor(parseThemeSeed(repo.settings['themeColor'])).hue,
      closeTo(280, 1),
    );
  });

  testWidgets('short narrow viewport scrolls HSL and flushes on dismissal', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryKeyValueStore();
    final repo = await open(tester, store);
    final lightness = find.byKey(const ValueKey('theme-L'));
    expect(lightness.hitTestable(), findsNothing);
    await tester.ensureVisible(lightness);
    await tester.pumpAndSettle();
    expect(lightness.hitTestable(), findsOneWidget);
    await tester.drag(lightness, const Offset(35, 0));
    await tester.pumpAndSettle();
    final color = repo.settings['themeColor'];
    expect(color, isNotNull);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(AppearanceDialog), findsNothing);
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.settings['themeColor'], color);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 1100.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('theme render $width $brightness large text', (tester) async {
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
        tester.view.physicalSize = Size(width, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildNoteTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(1.6),
                  padding: const EdgeInsets.only(top: 24, bottom: 20),
                ),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => showAppearanceDialog(context, repo),
                      child: const Text('配色'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('配色'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(find.byType(NoteGlassSurface));
        expect(rect.left, greaterThanOrEqualTo(16));
        expect(rect.right, lessThanOrEqualTo(width - 16));
        final presets = find.descendant(
          of: find.byType(AppearanceDialog),
          matching: find.byWidgetPredicate((widget) {
            final key = widget.key;
            return widget is InkWell &&
                key is ValueKey<String> &&
                key.value.startsWith('theme-preset-');
          }),
        );
        expect(presets, findsNWidgets(24));
        for (final preset in presets.evaluate()) {
          final box = preset.renderObject! as RenderBox;
          expect(box.size.width, closeTo(box.size.height, 0.001));
          expect(box.size.width, greaterThanOrEqualTo(44));
        }
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/theme-hsl/${brightness.name}-${width.toInt()}-1.6.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        final lightness = find.byKey(const ValueKey('theme-L'));
        await tester.ensureVisible(lightness);
        await tester.pumpAndSettle();
        await tester.drag(lightness, const Offset(35, 0));
        await tester.pumpAndSettle();
        expect(repo.settings['themeColor'], isNotNull);
        final lastColor = repo.settings['themeColor'];
        await tester.tapAt(const Offset(8, 8));
        await tester.pumpAndSettle();
        expect(find.byType(AppearanceDialog), findsNothing);
        await repo.flush();
        expect(repo.settings['themeColor'], lastColor);
      });
    }
  }
}

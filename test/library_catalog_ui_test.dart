import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/font_fixtures.dart';

class _ReadingStore extends MemoryKeyValueStore {
  final reads = <String>[];
  String? failPage;
  @override
  Future<Uint8List?> read(String key) async {
    reads.add(key);
    if (key == failPage) {
      failPage = null;
      throw StateError('temporary page read failure');
    }
    return super.read(key);
  }
}

void main() {
  Future<LibraryRepository> prepare(
    WidgetTester tester,
    _ReadingStore store,
  ) async {
    return (await tester.runAsync(() async {
      final writer = await LibraryRepository.open(store: store);
      await writer.saveNotebook(
        Notebook(
          id: 'n',
          title: '目录测试',
          pages: [
            NotePage(
              id: 'first',
              width: 400,
              height: 500,
              background: const PageBackground(color: 0xffffe4bc),
            ),
            NotePage(id: 'second', label: '完整第二页'),
            NotePage(id: 'auto', automaticBlank: true),
          ],
        ),
      );
      await writer.close();
      final repo = await LibraryRepository.openCatalog(store: store);
      store.reads.clear();
      await (FontLoader('NotoSansSC')
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
      return repo;
    }))!;
  }

  Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
    await tester.runAsync(() async {
      final frame =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final rgba = (await frame.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final image = img.Image.fromBytes(
        width: frame.width,
        height: frame.height,
        bytes: rgba.buffer,
        numChannels: 4,
      );
      final file = File('artifacts/reports/verification/catalog-ui/$name.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodeJpg(image, quality: 75));
      frame.dispose();
    });
  }

  testWidgets(
    'catalog grid reads only its real cover and opens the full notebook',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _ReadingStore();
      final repo = await prepare(tester, store);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(repo.notebooks, isEmpty);
      expect(store.reads.where((key) => key.startsWith('page/')), [
        'page/n/first',
      ]);
      expect(find.textContaining('2 页'), findsOneWidget);
      expect(
        tester.widget<PageThumbnail>(find.byType(PageThumbnail)).page.id,
        'first',
      );
      await capture(tester, key, 'wide-light');
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await repo.saveSettings({...repo.settings, 'theme': 'dark'});
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await capture(tester, key, 'narrow-dark-large');
      await tester.tap(find.text('目录测试'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      final editor = tester.state(find.byType(EditorScreen)) as dynamic;
      // Opening now publishes the first writable page before background reads.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        editor.editor.notebook.pages.any((NotePage p) => p.label == '完整第二页'),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets('cover and full-notebook read errors can both be retried', (
    tester,
  ) async {
    final store = _ReadingStore();
    final repo = await prepare(tester, store);
    store.failPage = 'page/n/first';
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    final retry = find.byWidgetPredicate(
      (w) => w is IconButton && (w.tooltip?.startsWith('封面加载失败') ?? false),
    );
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PageThumbnail), findsOneWidget);
    expect(repo.notebooks, isEmpty);
    store.failPage = 'page/n/second';
    await tester.tap(find.text('目录测试'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('其余页面读取失败'), findsOneWidget);
    expect(repo.notebooks, isEmpty);
    final dynamic screen = tester.state(find.byType(EditorScreen));
    await tester.tap(find.text('重试读取'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsOneWidget);
    expect(screen.editor.notebookComplete, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    await repo.close();
  });
}

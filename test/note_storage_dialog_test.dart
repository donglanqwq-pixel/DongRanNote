import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_storage.dart';
import 'package:lightweight_notes/platform/derived_cache_io.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lightweight_notes/ui/note_storage_dialog.dart';
import 'package:lightweight_notes/ui/settings_base.dart';

import 'support/font_fixtures.dart';

const _gib = 1024 * 1024 * 1024;
const _large = NoteStorageUsage(
  libraryBytes: 3 * _gib,
  journalBytes: 22 * _gib,
  attachmentBytes: 4 * _gib,
  syncOtherBytes: 256 * 1024 * 1024,
  cacheBytes: 512 * 1024 * 1024,
  otherBytes: 256 * 1024 * 1024,
);
const _report = 'artifacts/reports/verification/dev81/storage/ui-dev';

Future<void> _shot(WidgetTester tester, GlobalKey boundary, String name) async {
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final rendered =
        await (boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage();
    final pixels = (await rendered.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    final decoded = image.Image.fromBytes(
      width: rendered.width,
      height: rendered.height,
      bytes: pixels.buffer,
      numChannels: 4,
    );
    final file = File('$_report/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(image.encodeJpg(decoded, quality: 82));
    rendered.dispose();
  });
}

Future<void> _open(
  WidgetTester tester, {
  required GlobalKey boundary,
  required Future<NoteStorageUsage> Function() read,
  required Future<NoteStorageCleanup> Function() clean,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildNoteTheme(brightness),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showNoteDialog<void>(
                context: context,
                builder: (_) =>
                    NoteStorageDialog(readUsage: read, cleanup: clean),
              ),
              child: const Text('存储明细入口'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('存储明细入口'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  for (final brightness in Brightness.values) {
    testWidgets('delayed storage motion ${brightness.name}', (tester) async {
      final first = Completer<NoteStorageUsage>();
      final cleaning = Completer<NoteStorageCleanup>();
      var reads = 0;
      final boundary = GlobalKey();
      await _open(
        tester,
        boundary: boundary,
        brightness: brightness,
        read: () => ++reads == 1
            ? first.future
            : Future.value(
                const NoteStorageUsage(libraryBytes: _gib, cacheBytes: 8192),
              ),
        clean: () => cleaning.future,
      );
      await _shot(tester, boundary, 'motion-${brightness.name}-loading');
      first.complete(
        const NoteStorageUsage(libraryBytes: _gib, cacheBytes: 16384),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      await _shot(tester, boundary, 'motion-${brightness.name}-statistics-mid');
      await tester.pumpAndSettle();
      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
      await tester.pumpAndSettle();
      await _shot(tester, boundary, 'motion-${brightness.name}-cleaning');
      cleaning.complete(
        const NoteStorageCleanup(releasedBytes: 8192, incomplete: true),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      await _shot(tester, boundary, 'motion-${brightness.name}-cleaned-mid');
      await tester.pumpAndSettle();
      await _shot(tester, boundary, 'motion-${brightness.name}-cleaned-end');
      expect(find.textContaining('已释放 8.0 KiB，部分缓存未能清理'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'closing during cleanup then reopening does not repeat deletion or report stale success',
    (tester) async {
      var calls = 0;
      final pending = Completer<NoteStorageCleanup>();
      final boundary = GlobalKey();
      await _open(
        tester,
        boundary: boundary,
        read: () async => const NoteStorageUsage(cacheBytes: 8192),
        clean: () {
          calls++;
          return pending.future;
        },
      );
      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('存储明细入口'));
      await tester.pumpAndSettle();
      pending.complete(const NoteStorageCleanup(releasedBytes: 8192));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('已释放'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [390.0, 1180.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('large storage $width ${brightness.name} 1.6x', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 28, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        var reads = 0;
        var cleans = 0;
        final boundary = GlobalKey();
        await _open(
          tester,
          boundary: boundary,
          brightness: brightness,
          read: () async {
            reads++;
            return reads == 1
                ? _large
                : const NoteStorageUsage(
                    libraryBytes: 3 * _gib,
                    journalBytes: 22 * _gib,
                    attachmentBytes: 4 * _gib,
                    syncOtherBytes: 256 * 1024 * 1024,
                    otherBytes: 256 * 1024 * 1024,
                  );
          },
          clean: () async {
            cleans++;
            return const NoteStorageCleanup(
              releasedBytes: 512 * 1024 * 1024,
              incomplete: true,
            );
          },
        );
        expect(reads, 1);
        expect(find.text('30.0 GiB'), findsOneWidget);
        final tag = '${width.toInt()}-${brightness.name}-160';
        await _shot(tester, boundary, '$tag-details');
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -700),
        );
        await tester.pumpAndSettle();
        expect(find.text('其他文件').hitTestable(), findsOneWidget);
        expect(find.text('清理缓存').hitTestable(), findsOneWidget);
        await _shot(tester, boundary, '$tag-details-bottom');
        await tester.tap(find.text('清理缓存'));
        await tester.pumpAndSettle();
        expect(find.textContaining('保留笔记'), findsOneWidget);
        await _shot(tester, boundary, '$tag-confirm');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(cleans, 0);
        await tester.tap(find.text('清理缓存'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
        await tester.pumpAndSettle();
        expect(cleans, 1);
        expect(reads, 2);
        expect(find.text('29.5 GiB'), findsOneWidget);
        expect(find.text('22.0 GiB'), findsOneWidget);
        expect(find.textContaining('已释放 512 MiB'), findsOneWidget);
        expect(find.textContaining('部分缓存未能清理'), findsOneWidget);
        await _shot(tester, boundary, '$tag-cleaned');
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('存储明细入口'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'partial statistics and errors retry without losing usable totals',
    (tester) async {
      var reads = 0;
      var cleans = 0;
      await _open(
        tester,
        boundary: GlobalKey(),
        read: () async {
          reads++;
          if (reads == 1) throw StateError('fixture');
          return const NoteStorageUsage(
            libraryBytes: 4831838208,
            incomplete: true,
          );
        },
        clean: () async {
          cleans++;
          if (cleans == 1) throw StateError('fixture');
          return const NoteStorageCleanup(releasedBytes: 0);
        },
      );
      expect(find.text('存储统计未完成，请重试。'), findsOneWidget);
      await tester.tap(find.text('重试统计'));
      await tester.pumpAndSettle();
      expect(find.text('已统计'), findsOneWidget);
      expect(find.text('4.5 GiB'), findsNWidgets(2));
      expect(find.textContaining('部分项目未能统计'), findsOneWidget);
      expect(find.text('同步记录'), findsNothing);
      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
      await tester.pumpAndSettle();
      expect(cleans, 1);
      expect(find.text('清理未完成，请重试。'), findsOneWidget);
      expect(find.text('4.5 GiB'), findsNWidgets(2));
      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
      await tester.pumpAndSettle();
      expect(cleans, 2);
      expect(find.text('已释放 0 B。'), findsOneWidget);
      expect(find.text('清理未完成，请重试。'), findsNothing);
    },
  );

  testWidgets('statistics can be closed while work is pending', (tester) async {
    final pending = Completer<NoteStorageUsage>();
    await _open(
      tester,
      boundary: GlobalKey(),
      read: () => pending.future,
      clean: () async => const NoteStorageCleanup(),
    );
    expect(find.text('正在统计…'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    pending.complete(_large);
    await tester.pumpAndSettle();
    expect(find.text('存储明细入口'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'native settings entry opens storage on demand and preserves resource cleanup',
    (tester) async {
      late Directory directory;
      late LibraryRepository repo;
      late NoteStorageUsage before;
      await tester.runAsync(() async {
        final root = await Directory('build/tool-temp/storage-ui')
            .create(recursive: true);
        directory = await root.createTemp('entry-');
        repo = await LibraryRepository.open(
          store: await FileKeyValueStore.open(directory),
        );
        final cache = FileDerivedCache(
          Directory('${directory.path}/derived-cache-v1'),
        );
        await cache.put('ui-storage-fixture', 'v1', Uint8List(8192));
        await cache.close();
        before = await readNoteStorage(repo);
        expect(before.cacheBytes, greaterThan(0));
      });
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(Brightness.light),
            home: SettingsScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NoteStorageDialog), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('note-storage-open')),
        400,
      );
      await tester.pumpAndSettle();
      expect(find.text('清理未使用资源'), findsOneWidget);
      await _shot(tester, boundary, 'settings-entry');
      await tester.tap(find.byKey(const ValueKey('note-storage-open')));
      await tester.pump();
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.text('正在清理…').evaluate().isEmpty &&
            find.text('正在统计…').evaluate().isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(find.byType(NoteStorageDialog), findsOneWidget);
      expect(find.text('总占用'), findsOneWidget);
      await _shot(tester, boundary, 'settings-real-statistics');
      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理缓存').last);
      await tester.pumpAndSettle();
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.textContaining('已释放').evaluate().isNotEmpty &&
            find.text('正在清理…').evaluate().isEmpty &&
            find.text('正在统计…').evaluate().isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('已释放'), findsOneWidget);
      await tester.runAsync(() async {
        final after = await readNoteStorage(repo);
        expect(after.cacheBytes, lessThan(before.cacheBytes));
        expect(after.libraryBytes, before.libraryBytes);
        await File('$_report/real-entry-result.txt').writeAsString(
          'Isolated native file store, actual settings entry and confirmed cleanup.\n'
          'cache before=${before.cacheBytes} after=${after.cacheBytes}\n'
          'library before=${before.libraryBytes} after=${after.libraryBytes}\n',
        );
      });
      await _shot(tester, boundary, 'settings-real-cleaned');
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await repo.close();
        await directory.delete(recursive: true);
      });
      expect(tester.takeException(), isNull);
    },
  );
}

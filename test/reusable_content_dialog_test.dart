import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/reusable_content_dialog.dart';
import 'package:lightweight_notes/ui/library_screen.dart' show PageThumbnail;
import 'package:lightweight_notes/ui/note_menu.dart' show NoteGlassSurface;

import 'support/font_fixtures.dart';

/// Keep real storage/catalog behavior; control only the asynchronous full read.
class _ReadGateRepository extends ChangeNotifier implements LibraryRepository {
  _ReadGateRepository(this.source) {
    source.addListener(notifyListeners);
  }
  final LibraryRepository source;
  Completer<Notebook>? gate;
  bool failRead = false;
  int coverReads = 0;

  @override
  int get restoreEpoch => source.restoreEpoch;
  @override
  Future<Notebook> loadNotebook(String id) async {
    if (failRead) throw StateError('read fixture');
    return gate == null ? source.loadNotebook(id) : gate!.future;
  }

  @override
  Future<NotePage?> loadNotebookCover(String id) {
    coverReads++;
    return source.loadNotebookCover(id);
  }

  @override
  List<NotebookCatalogEntry> queryCatalog({
    String? folderId,
    String query = '',
    bool recursive = false,
    bool favoritesOnly = false,
    bool trash = false,
    bool allFolders = false,
    LibrarySort sort = LibrarySort.updated,
    NotebookKind? kind = NotebookKind.note,
  }) => source.queryCatalog(
    folderId: folderId,
    query: query,
    recursive: recursive,
    favoritesOnly: favoritesOnly,
    trash: trash,
    allFolders: allFolders,
    sort: sort,
    kind: kind,
  );
  @override
  Future<void> renameNotebook(String id, String title) =>
      source.renameNotebook(id, title);
  @override
  Future<void> trashNotebooks(Iterable<String> ids) =>
      source.trashNotebooks(ids);
  @override
  void dispose() {
    source.removeListener(notifyListeners);
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  Future<LibraryRepository> fixture() async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    for (final (id, title, kind) in [
      ('template', '方格模板', NotebookKind.template),
      ('material', '箭头素材', NotebookKind.material),
      ('ordinary', '普通笔记', NotebookKind.note),
    ]) {
      await repo.saveNotebook(
        Notebook(
          id: id,
          title: title,
          kind: kind,
          pages: [NotePage(id: '$id-page')],
        ),
      );
    }
    return repo;
  }

  Future<void> open(
    WidgetTester tester,
    LibraryRepository repo, {
    bool picking = true,
    ValueChanged<Notebook?>? onResult,
    double textScale = 1,
    bool dark = false,
    GlobalKey? boundary,
  }) async {
    final app = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        fontFamily: 'sans-serif',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showReusableContentLibrary(
                context,
                repository: repo,
                picking: picking,
              );
              onResult?.call(result);
            },
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      boundary == null ? app : RepaintBoundary(key: boundary, child: app),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  bool insertEnabled(WidgetTester tester, String label) =>
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, label))
          .onPressed !=
      null;

  testWidgets(
    'category and name filters exclude ordinary notes; selection returns full original',
    (tester) async {
      final repo = await fixture();
      Notebook? result;
      await open(tester, repo, onResult: (value) => result = value);
      expect(find.text('方格模板'), findsOneWidget);
      expect(find.text('普通笔记'), findsNothing);
      expect(find.text('箭头素材'), findsNothing);
      expect(insertEnabled(tester, '插入模板'), isFalse);
      await tester.tap(find.text('素材'));
      await tester.pumpAndSettle();
      expect(find.text('箭头素材'), findsOneWidget);
      expect(find.text('方格模板'), findsNothing);
      await tester.enterText(find.byType(TextField), '不存在');
      await tester.pumpAndSettle();
      expect(find.text('箭头素材'), findsNothing);
      await tester.enterText(find.byType(TextField), '箭头');
      await tester.pumpAndSettle();
      await tester.tap(find.text('箭头素材'));
      await tester.pumpAndSettle();
      expect(insertEnabled(tester, '插入素材'), isTrue);
      await tester.tap(find.text('插入素材'));
      await tester.pumpAndSettle();
      expect(result?.id, 'material');
      expect(result?.pages.single.id, 'material-page');
      expect(repo.catalogEntry('material')?.title, '箭头素材');
    },
  );

  testWidgets('rename and trash invalidate the selected original', (
    tester,
  ) async {
    final repo = await fixture();
    await open(tester, repo);
    await tester.tap(find.text('方格模板'));
    await tester.pumpAndSettle();
    expect(insertEnabled(tester, '插入模板'), isTrue);
    await repo.renameNotebook('template', '新名称');
    await tester.pumpAndSettle();
    expect(insertEnabled(tester, '插入模板'), isFalse);
    await tester.tap(find.text('新名称'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('新名称'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(repo.catalogEntry('template')?.deletedAt, isNotNull);
    expect(insertEnabled(tester, '插入模板'), isFalse);
    expect(find.text('康奈尔笔记'), findsOneWidget);
  });

  for (final variant in [
    (const Size(1180, 900), false, 1.0),
    (const Size(1180, 900), true, 1.0),
    (const Size(390, 844), false, 1.6),
    (const Size(390, 844), true, 1.6),
  ]) {
    testWidgets('category crossfade keeps outgoing previews and rapid return has no blank frame '
        '${variant.$1.width.toInt()} ${variant.$2 ? "dark" : "light"}', (tester) async {
      tester.view.physicalSize = variant.$1;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      addTearDown(tester.view.reset);
      final source = await fixture();
      final repo = _ReadGateRepository(source);
      final boundary = GlobalKey();
      await open(
        tester,
        repo,
        boundary: boundary,
        dark: variant.$2,
        textScale: variant.$3,
      );
      Future<void> shot(String name) async {
        // Capture the current painted frame without advancing animation time.
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final file = File(
            'artifacts/reports/ux-66/templates/'
            '${variant.$1.width.toInt()}-${variant.$2 ? "dark" : "light"}-$name.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes);
          image.dispose();
        });
      }

      await shot('stable-template');
      final before = repo.coverReads;
      final originalPreview = tester.element(
        find.byWidgetPredicate(
          (widget) =>
              widget is PageThumbnail && widget.page.id == 'template-page',
        ),
      );

      double opacityOf(String title) {
        var opacity = 0.0;
        for (final element in find.text(title).evaluate()) {
          var value = 1.0;
          element.visitAncestorElements((ancestor) {
            if (ancestor.widget case FadeTransition(:final opacity)) {
              value *= opacity.value;
            }
            return true;
          });
          opacity += value;
        }
        return opacity;
      }

      await tester.tap(find.text('素材'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      // The exiting grid must not pick up the incoming category's key and
      // restart its FutureBuilder while its last preview is still visible.
      expect(originalPreview.mounted, isTrue);
      expect(repo.coverReads, before + 1);
      expect(opacityOf('方格模板') + opacityOf('箭头素材'), greaterThan(.5));
      await tester.pump(const Duration(milliseconds: 55));
      expect(opacityOf('方格模板') + opacityOf('箭头素材'), greaterThan(.5));
      await shot('midpoint-110ms');

      await tester.tap(find.text('模板'));
      await tester.pump();
      for (var frame = 0; frame < 14; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(opacityOf('方格模板') + opacityOf('箭头素材'), greaterThan(.1));
        expect(tester.takeException(), isNull);
        if (frame == 5) await shot('rapid-return-96ms');
      }
      await tester.pumpAndSettle();
      await shot('stable-return');
      expect(find.text('箭头素材'), findsNothing);
      expect(find.text('方格模板'), findsOneWidget);
      await tester.tap(find.text('素材'));
      await tester.pumpAndSettle();
      await shot('stable-material');
      await tester.tap(find.text('模板'));
      await tester.pumpAndSettle();
      // Reproduce the real empty-material path rather than a filtered list.
      await source.trashNotebooks(['material']);
      await tester.pumpAndSettle();
      expect(
        source.queryCatalog(kind: NotebookKind.material, allFolders: true),
        isEmpty,
      );
      final materialTab = tester.getCenter(find.text('素材'));
      double dialogHeight() =>
          tester.getSize(find.byType(NoteGlassSurface).first).height;
      void expectCenteredDialog() {
        final rect = tester.getRect(find.byType(NoteGlassSurface).first);
        // The route keeps the existing 24/20 safe areas and symmetric dialog
        // margins. Both edges move equally around this available-area center.
        final center = Offset(
          variant.$1.width / 2,
          (variant.$1.height + 24 - 20) / 2,
        );
        expect(rect.center.dx, closeTo(center.dx, .01));
        expect(rect.center.dy, closeTo(center.dy, .01));
        expect(find.text('模板与素材'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      final fullHeight = dialogHeight();
      expectCenteredDialog();
      await shot('empty-path-full');
      await tester.tapAt(materialTab);
      await tester.pump();
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 55));
        expectCenteredDialog();
        if (frame == 1) await shot('empty-path-shrinking-110ms');
      }
      await tester.pumpAndSettle();
      expectCenteredDialog();
      expect(find.text('还没有素材'), findsOneWidget);
      expect(dialogHeight(), lessThan(fullHeight));
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '素材'))
            .selected,
        isTrue,
      );
      await shot('empty-path-stable');
      // The centered dialog moves its tabs as its height changes. Hit the
      // actual visible tab after shrink, then verify the route stays open.
      await tester.tapAt(tester.getCenter(find.text('模板')));
      await tester.pump();
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 55));
        expectCenteredDialog();
        if (frame == 1) await shot('empty-path-growing-110ms');
      }
      await tester.pumpAndSettle();
      expectCenteredDialog();
      expect(find.text('康奈尔笔记'), findsOneWidget);
      expect(dialogHeight(), closeTo(fullHeight, .01));
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '模板'))
            .selected,
        isTrue,
      );
      await shot('empty-path-restored');
      await tester.enterText(find.byType(TextField), '方格');
      await tester.pumpAndSettle();
      await tester.tap(find.text('方格模板'));
      await tester.pumpAndSettle();
      expect(insertEnabled(tester, '插入模板'), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      repo.dispose();
      await source.close();
    });
  }

  testWidgets(
    'failed full read can retry; switching category rejects a late read',
    (tester) async {
      final source = await fixture();
      final repo = _ReadGateRepository(source)..failRead = true;
      await open(tester, repo);
      await tester.tap(find.text('方格模板'));
      await tester.pumpAndSettle();
      expect(find.text('读取失败'), findsOneWidget);
      expect(insertEnabled(tester, '插入模板'), isFalse);
      repo.failRead = false;
      await tester.ensureVisible(find.text('重试读取'));
      await tester.tap(find.text('重试读取'));
      await tester.pumpAndSettle();
      expect(insertEnabled(tester, '插入模板'), isTrue);
      repo.gate = Completer<Notebook>();
      await tester.ensureVisible(find.text('方格模板'));
      await tester.tap(find.text('方格模板'));
      await tester.pump();
      await tester.tap(find.text('素材'));
      await tester.pumpAndSettle();
      repo.gate!.complete(await source.loadNotebook('template'));
      await tester.pumpAndSettle();
      expect(insertEnabled(tester, '插入素材'), isFalse);
      expect(find.text('读取失败'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      repo.dispose();
    },
  );

  testWidgets(
    'management renames through the card menu and closes without a pick',
    (tester) async {
      final repo = await fixture();
      var returned = false;
      Notebook? result;
      await open(
        tester,
        repo,
        picking: false,
        onResult: (value) {
          returned = true;
          result = value;
        },
      );
      expect(find.byType(FilledButton), findsNothing);
      await tester.longPress(find.text('方格模板'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '管理重命名');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(repo.catalogEntry('template')?.title, '管理重命名');
      expect(find.text('管理重命名'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(returned, isTrue);
      expect(result, isNull);
    },
  );

  testWidgets('deletion during an in-flight full read discards the result', (
    tester,
  ) async {
    final source = await fixture();
    final original = await source.loadNotebook('template');
    final repo = _ReadGateRepository(source)..gate = Completer<Notebook>();
    await open(tester, repo);
    await tester.tap(find.text('方格模板'));
    await tester.pump();
    await source.trashNotebooks(['template']);
    await tester.pump();
    repo.gate!.complete(original);
    await tester.pumpAndSettle();
    expect(insertEnabled(tester, '插入模板'), isFalse);
    expect(find.text('康奈尔笔记'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    repo.dispose();
  });

  testWidgets(
    '390 wide short screen retains large text and reachable fixed actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repo = await fixture();
      await open(tester, repo, textScale: 1.6);
      expect(tester.takeException(), isNull);
      expect(find.text('关闭').hitTestable(), findsOneWidget);
      expect(find.text('插入模板').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('方格模板'));
      await tester.tap(find.text('方格模板'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(insertEnabled(tester, '插入模板'), isTrue);
    },
  );
  testWidgets('large catalog only loads visible previews', (tester) async {
    final source = await fixture();
    for (var index = 0; index < 80; index++) {
      await source.saveNotebook(
        Notebook(
          id: 'extra-$index',
          title: '模板$index',
          kind: NotebookKind.template,
          pages: [NotePage(id: 'extra-page-$index')],
        ),
      );
    }
    final repo = _ReadGateRepository(source);
    await open(tester, repo);
    expect(repo.coverReads, greaterThan(0));
    expect(repo.coverReads, lessThan(30));
    final before = repo.coverReads;
    await tester.drag(find.byType(GridView), const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(repo.coverReads, greaterThan(before));
    await tester.pumpWidget(const SizedBox.shrink());
    repo.dispose();
  });

  testWidgets(
    'very tall material fits its preview envelope at large text scale',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repo = await fixture();
      await repo.saveNotebook(
        Notebook(
          id: 'tall',
          title: '极窄长素材的完整名称保留在提示中',
          kind: NotebookKind.material,
          pages: [NotePage(id: 'tall-page', width: 20, height: 20000)],
        ),
      );
      await open(tester, repo, textScale: 1.6);
      await tester.tap(find.text('素材'));
      await tester.pumpAndSettle();
      final preview = find.byWidgetPredicate(
        (widget) => widget is PageThumbnail && widget.page.id == 'tall-page',
      );
      final size = tester.getSize(preview);
      expect(size.height, lessThanOrEqualTo(160));
      expect(size.width / size.height, closeTo(20 / 20000, 1e-9));
      expect(find.byTooltip('极窄长素材的完整名称保留在提示中'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.text('关闭').hitTestable(), findsOneWidget);
      expect(find.text('插入素材').hitTestable(), findsOneWidget);
    },
  );
}

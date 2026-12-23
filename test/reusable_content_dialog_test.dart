import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/reusable_content_dialog.dart';
import 'package:lightweight_notes/ui/library_screen.dart' show PageThumbnail;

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
  }) async {
    await tester.pumpWidget(
      MaterialApp(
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
      ),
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


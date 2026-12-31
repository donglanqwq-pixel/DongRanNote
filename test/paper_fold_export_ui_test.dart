import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/export_preview.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_view.dart';
import 'support/test_frame.dart';
import 'support/font_fixtures.dart';

const _captureFrames = bool.fromEnvironment('PAPER_WORKSPACE_CAPTURE');
const _onlyView = String.fromEnvironment('PAPER_WORKSPACE_VIEW');

Future<void> _settleExport(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pump();
}

Future<void> _captureExport(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  if (!_captureFrames) return;
  await tester.runAsync(
    () => saveTestFrame(
      key,
      'artifacts/reports/paper-space/$name.jpg',
      jpegQuality: 88,
      rawRgba: true,
    ),
  );
}

NotePage _page() => NotePage(
  id: 'fold-preview',
  width: 100,
  height: 100,
  background: const PageBackground(kind: BackgroundKind.ruled),
  objects: [NoteObject(id: 'mark', type: ObjectType.shape)],
);

void main() {
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  for (final view in [
    (name: 'wide-light', size: const Size(1220, 860), scale: 1.0, dark: false),
    (name: 'narrow-dark', size: const Size(390, 900), scale: 1.6, dark: true),
  ].where((view) => _onlyView.isEmpty || view.name == _onlyView)) {
    testWidgets('fold export review evidence ${view.name}', (tester) async {
      tester.useView(
        view.size,
        textScale: view.scale,
        safeArea: const FakeViewPadding(top: 24, bottom: 20),
      );
      final repo = (await tester.runAsync(
        () => LibraryRepository.open(store: MemoryKeyValueStore()),
      ))!;
      final media = MediaService(repo);
      final exporter = ExportService(media);
      final capture = GlobalKey();
      final page =
          NotePage(
            id: 'review-paper',
            width: 400,
            height: 600,
            background: const PageBackground(kind: BackgroundKind.ruled),
            objects: [
              NoteObject(
                id: 'question-one',
                type: ObjectType.text,
                text: '1. 求数列的极限。',
                position: const Offset(40, 65),
                width: 320,
                height: 40,
                fontSize: 22,
              ),
              NoteObject(
                id: 'question-two',
                type: ObjectType.text,
                text: '2. 证明函数连续。',
                position: const Offset(40, 330),
                width: 320,
                height: 40,
                fontSize: 22,
              ),
            ],
          ).insertFold(220, 160).appendObjects([
            NoteObject(
              id: 'working',
              type: ObjectType.ink,
              position: const Offset(70, 250),
              width: 150,
              height: 30,
              points: const [
                InkPoint(0, 15),
                InkPoint(70, 0),
                InkPoint(150, 30),
              ],
            ),
          ]);
      final note = Notebook(id: 'review', title: '两题之间的演算', pages: [page]);
      ExportRequest? request;
      final rendered = <ExportFoldMode>[];
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await _settleExport(tester);
        media.dispose();
        await tester.runAsync(repo.close);
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              brightness: view.dark ? Brightness.dark : Brightness.light,
              fontFamily: 'NotoSansSC',
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => showExportDialog(
                      context,
                      note,
                      0,
                      preview: (input, options) async {
                        final bytes = await exporter.renderImage(
                          input,
                          options,
                          maxEdge: 800,
                        );
                        rendered.add(options.foldMode);
                        return bytes;
                      },
                      prepare: (value) async {
                        request = value;
                        return null;
                      },
                    ),
                    child: const Text('导出笔记'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导出笔记'));
      await _settleExport(tester);
      final preview = find.byKey(
        const ValueKey('export-preview-paper-review-paper'),
      );
      await tester.ensureVisible(preview);
      await _settleExport(tester);
      expect(
        find.descendant(of: preview, matching: find.byType(Image)),
        findsWidgets,
      );
      expect(rendered, contains(ExportFoldMode.original));
      expect(tester.getSize(preview).aspectRatio, closeTo(400 / 760, .001));
      await _captureExport(tester, capture, '${view.name}-export-expanded');

      final choice = find.byTooltip('折痕');
      await tester.ensureVisible(choice);
      await _settleExport(tester);
      expect(choice.hitTestable(), findsOneWidget);
      await tester.tap(choice.hitTestable());
      await _settleExport(tester);
      expect(find.text('全部展开').hitTestable(), findsOneWidget);
      expect(find.text('全部收起').hitTestable(), findsOneWidget);
      await _captureExport(tester, capture, '${view.name}-export-fold-menu');
      await tester.tap(find.text('全部收起').hitTestable());
      await _settleExport(tester);
      await tester.ensureVisible(preview);
      await _settleExport(tester);
      expect(rendered, contains(ExportFoldMode.collapsed));
      expect(
        find.descendant(of: preview, matching: find.byType(Image)),
        findsWidgets,
      );
      expect(tester.getSize(preview).aspectRatio, closeTo(400 / 600, .001));
      await _captureExport(tester, capture, '${view.name}-export-collapsed');

      final save = find.text('保存文件');
      await tester.ensureVisible(save);
      await _settleExport(tester);
      expect(save.hitTestable(), findsOneWidget);
      await tester.tap(save.hitTestable());
      await _settleExport(tester);
      expect(request, isNotNull);
      expect(request!.options.foldMode, ExportFoldMode.collapsed);
      final output = request!.options.pagesOf(note).single.page;
      expect(output.height, 600);
      expect(
        output.objects.map((object) => object.id),
        isNot(contains('working')),
      );
      expect(page.height, 760);
      expect(page.objects.map((object) => object.id), contains('working'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'fold choice is conditional, follows this notebook by default and reaches export',
    (tester) async {
      tester.useView(const Size(1000, 1400));
      var current = _page();
      ExportRequest? request;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showExportDialog(
                  context,
                  Notebook(id: 'note', title: 'Fold', pages: [current]),
                  0,
                  prepare: (value) async {
                    request = value;
                    return null;
                  },
                ),
                child: const Text('导出'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('折痕'), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      current = current.insertFold(50, 40);
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('折痕'), findsOneWidget);
      await tester.tap(find.text('保存文件'));
      await tester.pumpAndSettle();
      expect(request!.options.foldMode, ExportFoldMode.original);
      await tester.tap(find.byTooltip('折痕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部收起'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存文件'));
      await tester.pumpAndSettle();
      expect(request!.options.foldMode, ExportFoldMode.collapsed);
      expect(
        request!.options
            .pagesOf(Notebook(id: 'n', title: '', pages: [current]))
            .single
            .page
            .height,
        100,
      );
      expect(current.height, 140);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存文件'));
      await tester.pumpAndSettle();
      expect(request!.options.foldMode, ExportFoldMode.original);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'preview projection changes aspect ratio and schedules a new render',
    (tester) async {
      final page = _page().insertFold(50, 40);
      final rendered = <ExportFoldMode>[];
      Future<Uint8List> render(NotePage _, ExportOptions options) {
        rendered.add(options.foldMode);
        return Completer<Uint8List>().future;
      }

      Widget host(ExportOptions options) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 220,
              child: ExportPreview(
                page: page,
                options: options,
                render: render,
              ),
            ),
          ),
        ),
      );
      final paper = find.byKey(ValueKey('export-preview-paper-${page.id}'));
      await tester.pumpWidget(host(const ExportOptions()));
      expect(tester.getSize(paper).aspectRatio, closeTo(100 / 140, .001));
      // Change before the debounce expires: only the latest projection is queued.
      await tester.pumpWidget(
        host(const ExportOptions(foldMode: ExportFoldMode.collapsed)),
      );
      expect(tester.getSize(paper).aspectRatio, closeTo(1, .001));
      await tester.pump(const Duration(milliseconds: 160));
      expect(rendered, [ExportFoldMode.collapsed]);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

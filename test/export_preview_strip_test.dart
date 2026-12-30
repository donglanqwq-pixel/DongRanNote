import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_preferences.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/export_preview.dart';

import 'support/test_frame.dart';
import 'support/test_view.dart';
import 'support/font_fixtures.dart';
import 'support/host_pdfium.dart';

final _png = Uint8List.fromList(
  img.encodePng(img.Image(width: 12, height: 16)),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(tester.takeException(), isNull);
}

Widget _host(
  List<({int number, NotePage page})> pages,
  Future<Uint8List> Function(NotePage, ExportOptions) render, {
  ExportOptions options = const ExportOptions(),
}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 360,
        child: ExportPreviewStrip(
          pages: pages,
          options: options,
          render: render,
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'lazy strip reaches final page by mouse drag and serializes tiles',
    (tester) async {
      final pages = [
        for (var i = 0; i < 40; i++) (number: i + 1, page: NotePage(id: 'p$i')),
      ];
      final calls = <String>[];
      final first = Completer<Uint8List>();
      var active = 0;
      var maximum = 0;
      Future<Uint8List> render(NotePage page, ExportOptions options) async {
        active++;
        maximum = math.max(maximum, active);
        calls.add(page.id);
        try {
          return calls.length == 1 ? await first.future : _png;
        } finally {
          active--;
        }
      }

      await tester.pumpWidget(_host(pages, render));
      await tester.pump(const Duration(milliseconds: 160));
      expect(calls, ['p0']);
      first.complete(_png);
      await _settle(tester);
      expect(maximum, 1);
      expect(calls.length, lessThanOrEqualTo(3));
      final list = find.byKey(const ValueKey('export-preview-pages'));
      final scroll = tester.widget<ListView>(list).controller!;
      await tester.drag(
        list,
        const Offset(-250, 0),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      expect(scroll.offset, greaterThan(0));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await _settle(tester);
      expect(find.text('第 40 页'), findsOneWidget);
      expect(calls, contains('p39'));
      expect(calls.length, lessThan(10));
      expect(maximum, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a running preview survives scrolling but not a changed appearance or page',
    (tester) async {
      final pages = [
        for (var i = 0; i < 6; i++) (number: i + 1, page: NotePage(id: 'p$i')),
      ];
      final calls = <String>[];
      final first = Completer<Uint8List>();
      Future<Uint8List> render(NotePage page, ExportOptions options) async {
        calls.add(page.id);
        if (calls.length == 1) return first.future;
        return Uint8List.fromList(_png);
      }

      await tester.pumpWidget(_host(pages, render));
      await tester.pump(const Duration(milliseconds: 160));
      final scroll = tester
          .widget<ListView>(find.byKey(const ValueKey('export-preview-pages')))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(find.text('第 1 页'), findsNothing);
      final bytes = Uint8List.fromList(_png);
      first.complete(bytes);
      await _settle(tester);
      expect(tester.binding.imageCache.containsKey(MemoryImage(bytes)), isTrue);
      scroll.jumpTo(0);
      await _settle(tester);
      expect(calls.where((id) => id == 'p0'), hasLength(1));

      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      const dark = ExportOptions(paperTheme: PaperTheme.dark);
      await tester.pumpWidget(_host(pages, render, options: dark));
      expect(
        tester.binding.imageCache.containsKey(MemoryImage(bytes)),
        isFalse,
      );
      scroll.jumpTo(0);
      await _settle(tester);
      expect(calls.where((id) => id == 'p0'), hasLength(2));
      final changed = [...pages]
        ..first = (number: 1, page: pages.first.page.copyWith());
      await tester.pumpWidget(_host(changed, render, options: dark));
      await _settle(tester);
      expect(calls.where((id) => id == 'p0'), hasLength(3));
      final key = tester.widgetList<Image>(find.byType(Image)).first.image;
      expect(tester.binding.imageCache.containsKey(key), isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.imageCache.containsKey(key), isFalse);
    },
  );

  testWidgets('range changes reset scroll and discard obsolete queued pages', (
    tester,
  ) async {
    final pages = [
      for (var i = 0; i < 12; i++) (number: i + 1, page: NotePage(id: 'p$i')),
    ];
    final calls = <String>[];
    final flight = Completer<Uint8List>();
    Future<Uint8List> render(NotePage page, ExportOptions options) {
      calls.add(page.id);
      return calls.length == 1 ? flight.future : Future.value(_png);
    }

    await tester.pumpWidget(_host(pages, render));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpWidget(_host([pages[8], pages[2]], render));
    await tester.pump(const Duration(milliseconds: 160));
    flight.complete(_png);
    await _settle(tester);
    expect(calls, ['p0', 'p8', 'p2']);
    expect(find.text('第 9 页'), findsOneWidget);
    expect(find.text('第 3 页'), findsOneWidget);
    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('export-preview-pages')),
    );
    expect(list.controller!.offset, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'one failed page does not block neighbors and retries independently',
    (tester) async {
      final pages = [
        for (var i = 0; i < 2; i++) (number: i + 1, page: NotePage(id: 'p$i')),
      ];
      var fail = true;
      final calls = <String>[];
      Future<Uint8List> render(NotePage page, ExportOptions options) async {
        calls.add(page.id);
        if (page.id == 'p0' && fail) throw StateError('图片读取失败');
        return _png;
      }

      await tester.pumpWidget(_host(pages, render));
      await _settle(tester);
      expect(calls, ['p0', 'p1']);
      expect(find.byType(Image), findsOneWidget);
      fail = false;
      await tester.tap(find.byTooltip('重试预览'));
      await _settle(tester);
      expect(calls, ['p0', 'p1', 'p0']);
      expect(find.byType(Image), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'dialog preview follows ordered ranges, blank filtering and invalid input',
    (tester) async {
      final note = Notebook(
        id: 'ranges',
        title: 'Range preview',
        pages: [
          for (var i = 0; i < 7; i++)
            NotePage(
              id: 'p$i',
              objects: i == 1
                  ? []
                  : [
                      NoteObject(
                        id: 'text$i',
                        type: ObjectType.text,
                        text: 'Page $i',
                      ),
                    ],
            ),
        ],
      );
      ExportRequest? submitted;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showExportDialog(
                  context,
                  note,
                  2,
                  prepare: (request) async {
                    submitted = request;
                    return null;
                  },
                  preview: (page, options) async => _png,
                  preferences: const ExportPreferences(range: 'range'),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await _settle(tester);
      final input = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '页码范围',
      );
      await tester.ensureVisible(input);
      await tester.enterText(input, '7,3,1');
      await _settle(tester);
      ExportPreviewStrip strip() =>
          tester.widget<ExportPreviewStrip>(find.byType(ExportPreviewStrip));
      expect(strip().pages.map((p) => p.number), [7, 3, 1]);
      await tester.tap(find.text('保存文件'));
      await _settle(tester);
      expect(submitted!.options.pageIndices, [6, 2, 0]);
      await tester.enterText(input, '2');
      await _settle(tester);
      expect(strip().pages, isEmpty);
      expect(strip().emptyMessage, '所选页面没有可导出的内容');
      await tester.enterText(input, '99');
      await _settle(tester);
      expect(strip().pages, isEmpty);
      expect(strip().emptyMessage, '请输入有效页码');
      await tester.enterText(input, '3-5');
      await _settle(tester);
      expect(strip().pages.map((p) => p.number), [3, 4, 5]);
      await tester.tap(find.text('取消'));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final spec in [
    (width: 1024.0, height: 768.0, dark: false, text: 1.0),
    (width: 768.0, height: 1024.0, dark: true, text: 1.0),
    (width: 390.0, height: 844.0, dark: false, text: 1.6),
    (width: 390.0, height: 844.0, dark: true, text: 1.6),
  ]) {
    testWidgets(
      'real export dialog pages and options ${spec.width} ${spec.dark}',
      (tester) async {
        tester.useView(
          Size(spec.width, spec.height),
          safeArea: const FakeViewPadding(top: 24, bottom: 20),
          textScale: spec.text,
        );
        await tester.runAsync(() async {
          await loadTestFonts();
          await Directory('build/test_pdf_cache').create(recursive: true);
        });
        Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache')
            .absolute
            .path;
        useHostPdfium();
        final repo = await tester.runAsync(
          () => LibraryRepository.open(store: MemoryKeyValueStore()),
        );
        final media = MediaService(repo!);
        final pages = <NotePage>[];
        await tester.runAsync(() async {
          final doc = pdf.PdfDocument();
          final graphics = pdf.PdfPage(
            doc,
            pageFormat: const pdf.PdfPageFormat(400, 560),
          ).getGraphics();
          graphics.setFillColor(pdf.PdfColors.white);
          graphics.drawRect(0, 0, 400, 560);
          graphics.fillPath();
          graphics.setFillColor(pdf.PdfColors.blue);
          graphics.drawRect(35, 400, 330, 80);
          graphics.fillPath();
          pages.addAll(
            await media.importPdf(await doc.save(), 'reference.pdf'),
          );
          for (var i = 1; i < 6; i++) {
            pages.add(
              NotePage(
                id: 'paper-$i',
                width: i == 3 ? 560 : 400,
                height: i == 3 ? 400 : 560,
                background: PageBackground(
                  kind: BackgroundKind.grid,
                  color: i == 2 ? 0xff222837 : 0xfffffefa,
                ),
                objects: [
                  NoteObject(
                    id: 'text-$i',
                    type: ObjectType.text,
                    text: 'Chapter $i\nNotebook preview',
                    position: const ui.Offset(25, 30),
                    width: 330,
                    height: 90,
                    fontSize: 26,
                  ),
                  NoteObject(
                    id: 'shape-$i',
                    type: ObjectType.shape,
                    shape: ShapeKind.rectangle,
                    position: const ui.Offset(30, 150),
                    width: 290,
                    height: 120,
                    color: 0xff3b82f6,
                    fillColor: 0x303b82f6,
                  ),
                ],
              ),
            );
          }
          pages.insert(1, NotePage(id: 'blank'));
        });
        final note = Notebook(id: 'preview-book', title: '课堂笔记', pages: pages);
        if (spec.width == 1024) {
          await tester.runAsync(() async {
            final file = File(
              'artifacts/reports/verification/export-all-pages-20261201/fixture.dlnote',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(await repo.exportNotebookSnapshot(note));
          });
        }
        final calls = <String>[];
        ExportRequest? request;
        final capture = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: MaterialApp(
              theme: buildNoteTheme(Brightness.light),
              darkTheme: buildNoteTheme(Brightness.dark),
              themeMode: spec.dark ? ThemeMode.dark : ThemeMode.light,
              debugShowCheckedModeBanner: false,
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => showExportDialog(
                        context,
                        note,
                        2,
                        preferences: const ExportPreferences(),
                        prepare: (value) async {
                          request = value;
                          return null;
                        },
                        preview: (page, options) async {
                          calls.add(page.id);
                          return ExportService(media).renderImage(
                            page,
                            ExportOptions(
                              format: ExportFormat.png,
                              scale: 800 / math.max(page.width, page.height),
                              paperTheme: options.paperTheme,
                              includeBackground: options.includeBackground,
                              watermark: options.watermark,
                              watermarkText: options.watermarkText,
                              adaptInkLightness: options.adaptInkLightness,
                              adjustPdfBackground: options.adjustPdfBackground,
                            ),
                          );
                        },
                      ),
                      child: const Text('打开导出'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开导出'));
        await _settle(tester);
        expect(find.text('第 1 页'), findsOneWidget);
        expect(find.text('第 2 页'), findsNothing);
        expect(calls, isNot(contains('blank')));
        expect(find.byType(Image), findsWidgets);
        final list = find.byKey(const ValueKey('export-preview-pages'));
        final listRect = tester.getRect(list);
        expect(listRect.top, greaterThanOrEqualTo(24));
        expect(listRect.right, lessThanOrEqualTo(spec.width));
        expect(find.text('分享').hitTestable(), findsOneWidget);
        expect(find.text('保存文件').hitTestable(), findsOneWidget);
        await _capture(
          tester,
          capture,
          'start-${spec.width.toInt()}-${spec.dark}',
        );
        final scroll = tester.widget<ListView>(list).controller!;
        final firstPreview = find.descendant(
          of: find.byKey(ValueKey('export-preview-page-${pages.first.id}')),
          matching: find.byType(RawImage),
        );
        final firstFrame = tester.widget<RawImage>(firstPreview).image!.clone();
        addTearDown(firstFrame.dispose);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(find.text('第 7 页'), findsOneWidget);
        expect(find.text('第 1 页'), findsNothing);
        expect(calls, contains('paper-5'));
        await _capture(
          tester,
          capture,
          'end-${spec.width.toInt()}-${spec.dark}',
        );
        final callsBeforeReturn = calls.length;
        scroll.jumpTo(0);
        await tester.pump();
        expect(
          tester.widget<RawImage>(firstPreview).image!.isCloneOf(firstFrame),
          isTrue,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await _settle(tester);
        expect(calls, hasLength(callsBeforeReturn));
        await _capture(
          tester,
          capture,
          'back-${spec.width.toInt()}-${spec.dark}',
        );
        await tester.tap(find.text('保存文件'));
        await _settle(tester);
        expect(request!.options.pageIndices, isEmpty);
        expect(request!.options.format, ExportFormat.pdf);
        await tester.tap(find.text('取消'));
        await _settle(tester);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          media.dispose();
          await repo.close();
        });
      },
    );
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    await saveTestFrame(
      key,
      'artifacts/reports/verification/export-all-pages-20261201/$name.png',
    );
  });
}

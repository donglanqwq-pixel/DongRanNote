import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import '../test/support/test_frame.dart';

const _sourceTitle = '原生 PDF 两题演算';
const _targetTitle = '原生摘录复习纸';

// The questions are PDF source content, not editable text objects or a mock
// image. PDF coordinates run bottom-up; the gap is page y=180.
Future<Uint8List> _examPdf() async {
  final document = pdf.PdfDocument();
  final font = pdf.PdfFont.helvetica(document);
  final graphics = pdf.PdfPage(
    document,
    pageFormat: const pdf.PdfPageFormat(400, 600, marginAll: 0),
  ).getGraphics();
  graphics
    ..setFillColor(pdf.PdfColors.white)
    ..drawRect(0, 0, 400, 600)
    ..fillPath()
    ..setFillColor(pdf.PdfColors.black)
    ..drawString(
      font,
      16,
      '1. Find the limit of 1/n as n tends to infinity.',
      35,
      515,
    )
    ..drawString(font, 14, 'Explain each step of your solution.', 35, 487)
    ..drawString(font, 16, '2. Prove that f(x) = x*x is continuous.', 35, 290)
    ..drawString(font, 14, 'Use the definition of continuity.', 35, 262);
  return document.save();
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final policy = binding.framePolicy;
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    try {
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized.timeout(
        const Duration(seconds: 10),
      );
    } finally {
      binding.framePolicy = policy;
    }
  });

  testWidgets(
    'native PDF fold, parallel faces and excerpt survive disk reopen',
    (tester) async {
      expect(Platform.isWindows, isTrue);
      final data = Platform.environment['DONRANNOTE_DATA_DIR'];
      expect(
        data,
        isNotEmpty,
        reason: 'An isolated native-engine directory is required',
      );
      final root = Directory(data!).absolute;
      const marker = '/build/tool-temp/windows-native-engine/';
      final resolved = (await root.resolveSymbolicLinks()).replaceAll(
        '\\',
        '/',
      );
      expect(
        resolved,
        contains(marker),
        reason: 'Never open daily user storage',
      );
      final project = resolved.substring(0, resolved.indexOf(marker));
      expect(
        File('$project/tool/test_windows_engine.ps1').existsSync(),
        isTrue,
      );
      expect(
        await root
            .list()
            .where((f) => !f.path.endsWith('window-placement-v1.dat'))
            .toList(),
        isEmpty,
        reason: 'Use a fresh directory; never reuse an existing library',
      );
      const files = MethodChannel('lightweight_notes/files');
      expect(
        await files.invokeListMethod<Object?>('getPendingFiles'),
        isEmpty,
        reason: 'Do not import files queued by the daily application',
      );

      var repo = await LibraryRepository.open();
      var closed = false;
      final boundary = GlobalKey();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        if (!closed) await repo.close();
      });
      expect(repo.notebooks, isEmpty);
      await repo.saveSettings({
        'theme': 'light',
        'toolbarDock': 'bottom',
        'pencilTool': 'pen',
      });
      final bytes = await _examPdf();
      final media = MediaService(repo);
      late List<NotePage> imported;
      try {
        imported = await media.importPdf(bytes, 'synthetic-two-questions.pdf');
      } finally {
        media.dispose();
      }
      expect(imported, hasLength(1));
      expect(imported.single.background.kind, BackgroundKind.pdf);
      final source = (await repo.createNotebook(_sourceTitle))
          .copyWith(pages: imported);
      final target = (await repo.createNotebook(_targetTitle)).copyWith(
        pages: [NotePage(id: 'native-review-page', width: 400, height: 600)],
      );
      await repo.saveNotebook(source);
      await repo.saveNotebook(target);
      await repo.flushOrThrow();

      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 30));
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await tester.pumpAndSettle();
      }

      Future<void> tap(Finder finder) async {
        expect(finder, findsOneWidget);
        await tester.ensureVisible(finder);
        await settle();
        expect(finder.hitTestable(), findsOneWidget);
        await tester.tap(finder.hitTestable());
        await settle();
      }

      Finder pane(String id) => find.byWidgetPredicate(
        (widget) => widget is NoteCanvas && widget.editor.notebook.id == id,
      );
      NoteCanvas canvas(String id) => tester.widget<NoteCanvas>(pane(id));
      NotePage page(String id) => canvas(id).editor.page;
      Offset screen(String id, Offset point) {
        final state = tester.state<NoteCanvasState>(pane(id));
        final box = tester.renderObject<RenderBox>(pane(id));
        return box.localToGlobal(state.pageToScreen(point));
      }

      Future<void> capture(String stage) => saveTestFrame(
        boundary,
        '$project/artifacts/reports/paper-space/native/windows-$stage.jpg',
        jpegQuality: 88,
        rawRgba: true,
      );

      Future<void> mount() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(key: UniqueKey(), repository: repo),
          ),
        );
        await settle();
      }

      Finder visibleSidebar() =>
          find.byKey(const ValueKey('editor-utility-panel')).hitTestable();

      Future<void> sidebar() async {
        if (visibleSidebar().evaluate().isNotEmpty) {
          expect(visibleSidebar(), findsOneWidget);
          return;
        }
        if (find.byTooltip('笔记与页面').hitTestable().evaluate().isEmpty) {
          await tap(find.byTooltip('更多工具').hitTestable());
        }
        await tap(find.byTooltip('笔记与页面').hitTestable());
      }

      Future<void> closeSidebar() async {
        if (visibleSidebar().evaluate().isEmpty) return;
        expect(visibleSidebar(), findsOneWidget);
        // Lower commands can scroll the heading away without closing the panel.
        final close = find.descendant(
          of: visibleSidebar(),
          matching: find.byTooltip('关闭笔记与页面'),
        );
        await tap(close);
        expect(visibleSidebar(), findsNothing);
      }

      Future<void> stroke(String id, Offset start) async {
        expect(visibleSidebar(), findsNothing);
        final position = screen(id, start);
        final box = tester.renderObject<RenderBox>(pane(id));
        expect(tester.getRect(pane(id)).contains(position), isTrue);
        expect(
          tester
              .hitTestOnBinding(position)
              .path
              .any((hit) => hit.target == box),
          isTrue,
          reason:
              'The pen must reach this notebook canvas, not a covering panel.',
        );
        final gesture = await tester.startGesture(
          position,
          kind: PointerDeviceKind.stylus,
        );
        await gesture.moveTo(screen(id, start + const Offset(16, 8)));
        await tester.pump(const Duration(milliseconds: 20));
        await gesture.moveTo(screen(id, start + const Offset(40, -6)));
        await gesture.up();
        await settle();
      }

      Future<void> leave() async {
        await closeSidebar();
        // Escape first dismisses any toolbar and the newly selected excerpt.
        for (
          var i = 0;
          i < 4 && find.byType(EditorWorkspace).evaluate().isNotEmpty;
          i++
        ) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await settle();
        }
        expect(find.byType(EditorWorkspace), findsNothing);
        await repo.flushOrThrow();
      }

      Future<void> reopen(String title) async {
        await tester.pumpWidget(const SizedBox());
        await settle();
        await repo.close();
        closed = true;
        repo = await LibraryRepository.open();
        closed = false;
        await mount();
        await tap(find.text(title));
      }

      await mount();
      await tap(find.text(_sourceTitle));
      // Wait for an actual PDFium raster, rather than accepting a blank page.
      final ready = Stopwatch()..start();
      while (canvas(source.id).media
                  .background(page(source.id), fallback: true) ==
              null &&
          ready.elapsed < const Duration(seconds: 15)) {
        await settle();
      }
      expect(
        canvas(source.id).media.background(page(source.id), fallback: true),
        isNotNull,
      );
      final background = page(source.id).background.toJson();
      await capture('pdf-initial');
      await sidebar();
      // Keep both PDF questions in view so the captures show the lower
      // question moving while the first one remains fixed.
      await tap(find.byTooltip('适合页面'));
      await closeSidebar();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: screen(source.id, const Offset(200, 52)),
          scrollDelta: const Offset(0, 440),
        ),
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle();
      await capture('pdf-both-questions');
      await sidebar();
      await capture('fold-command');
      await tap(find.text('折叠纸张'));
      await closeSidebar();
      final pull = await tester.startGesture(
        screen(source.id, const Offset(200, 180)),
        kind: PointerDeviceKind.stylus,
      );
      await pull.moveBy(const Offset(0, 96));
      await tester.pump();
      await capture('fold-pull');
      await pull.up();
      await settle();
      final fold = page(source.id).folds.single;
      expect(fold.y, closeTo(180, 1));
      expect(fold.extent, greaterThan(40));
      expect(fold.collapsed, isFalse);
      expect(page(source.id).background.toJson(), background);
      await stroke(source.id, Offset(110, fold.y + fold.extent * .4));
      final answer = page(source.id).objects.single;
      expect(answer.type, ObjectType.ink);
      expect(answer.points.length, greaterThanOrEqualTo(2));
      final expanded = jsonEncode(page(source.id).toJson());
      await capture('fold-written');
      final edge = find.byKey(const ValueKey('paper-fold-edge-0'));
      await tap(edge);
      expect(page(source.id).folds.single.collapsed, isTrue);
      expect(page(source.id).objects, isEmpty);
      expect(page(source.id).background.toJson(), background);
      await capture('fold-closed');
      await tap(edge);
      expect(jsonEncode(page(source.id).toJson()), expanded);

      await sidebar();
      await tap(find.text('平行纸面'));
      await tap(find.text('新建纸面'));
      expect(page(source.id).faces.map((face) => face.name), ['纸面 1', '纸面 2']);
      expect(page(source.id).activeFace, 1);
      expect(page(source.id).objects, isEmpty);
      await closeSidebar();
      await stroke(source.id, const Offset(100, 110));
      final secondFaceInk = page(source.id).objects.single;
      await sidebar();
      final beforeTrace = jsonEncode(page(source.id).toJson());
      await tap(find.byTooltip('透写 纸面 1'));
      expect(find.byKey(const ValueKey('paper-trace')), findsOneWidget);
      expect(jsonEncode(page(source.id).toJson()), beforeTrace);
      await closeSidebar();
      await capture('parallel-trace');
      await sidebar();
      await tap(find.text('纸面 1'));
      expect(page(source.id).objects.single.id, answer.id);
      final savedSource = jsonEncode(page(source.id).toJson());

      await tap(find.text('摘录台'));
      await tap(find.text(_targetTitle));
      expect(find.byType(NoteCanvas), findsNWidgets(2));
      expect(find.byTooltip('取消摘录'), findsOneWidget);
      final crop = Rect.fromLTRB(25, 55, 375, fold.y + fold.extent + 15);
      final selection = await tester.startGesture(
        screen(source.id, crop.topLeft),
        kind: PointerDeviceKind.mouse,
      );
      await selection.moveTo(screen(source.id, crop.bottomRight));
      await selection.up();
      await settle();
      await capture('excerpt-selected');
      await tap(find.byTooltip('放到另一侧'));
      expect(find.byTooltip('取消摘录'), findsNothing);
      final excerpt = page(target.id).objects;
      expect(excerpt.where((o) => o.type == ObjectType.image), hasLength(1));
      expect(excerpt.where((o) => o.type == ObjectType.ink), hasLength(1));
      final label = excerpt.singleWhere((o) => o.link != null);
      expect(label.text, contains('纸面 1'));
      expect(label.link!.noteId, source.id);
      expect(label.link!.pageId, imported.single.id);
      expect(label.link!.region!.top, closeTo(crop.top, .01));
      expect(label.link!.region!.bottom, closeTo(crop.bottom, .01));
      expect(jsonEncode(page(source.id).toJson()), savedSource);
      final savedTarget = jsonEncode(page(target.id).toJson());
      await capture('excerpt-placed');
      final selectionBounds = canvas(target.id).editor.selectionBounds!;
      final placed = Rect.fromPoints(
        screen(target.id, selectionBounds.topLeft),
        screen(target.id, selectionBounds.bottomRight),
      );
      final toolbar = tester.getRect(
        find.byKey(const ValueKey('selection-toolbar-surface')),
      );
      expect(
        toolbar.overlaps(placed.inflate(7.99)),
        isFalse,
        reason: 'The selection bar must leave the first question readable.',
      );
      await leave();

      await reopen(_sourceTitle);
      expect(jsonEncode(page(source.id).toJson()), savedSource);
      expect(page(source.id).folds.single.collapsed, isFalse);
      expect(page(source.id).faces, hasLength(2));
      expect(
        await canvas(source.id).media
            .bytes(imported.single.background.assetId!),
        bytes,
      );
      await sidebar();
      await tap(find.text('平行纸面'));
      await tap(find.text('纸面 2'));
      expect(page(source.id).objects.single.toJson(), secondFaceInk.toJson());
      await tap(find.text('纸面 1'));
      await closeSidebar();
      await capture('source-reopened');
      await leave();
      await tap(find.text(_targetTitle));
      expect(jsonEncode(page(target.id).toJson()), savedTarget);
      final image = page(target.id).objects
          .singleWhere((o) => o.type == ObjectType.image);
      expect(
        image.position.dy,
        lessThan(25),
        reason: 'Start a fresh review sheet near the top.',
      );
      final codec = await ui.instantiateImageCodec(
        await canvas(target.id).media.bytes(image.assetId!),
      );
      try {
        final decoded = (await codec.getNextFrame()).image;
        expect(decoded.width, greaterThan(crop.width));
        expect(decoded.height, greaterThan(crop.height));
        decoded.dispose();
      } finally {
        codec.dispose();
      }
      await capture('excerpt-reopened');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle();
      await tap(find.byTooltip('查看出处'));
      expect(pane(source.id), findsOneWidget);
      expect(canvas(source.id).editor.page.id, imported.single.id);
      expect(jsonEncode(page(source.id).toJson()), savedSource);
      expect(jsonEncode(page(target.id).toJson()), savedTarget);
      await capture('source-link-opened');
      expect(tester.takeException(), isNull);
      await leave();
    },
  );
}
